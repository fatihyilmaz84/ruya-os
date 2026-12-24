#include "MockPlatformBackend.h"

#include <QTimer>

#include <algorithm>
#include <utility>

MockPlatformBackend::MockPlatformBackend(QObject *parent)
    : PlatformBackend(parent)
{
    reset();
}

void MockPlatformBackend::reset()
{
    // The service's families, in its order (services/ruya-platform/src/capabilities.rs).
    const QString allow = QStringLiteral("allow");
    const QString ask = QStringLiteral("ask");
    m_capabilities = {{QStringLiteral("lifecycle"), allow, false},
                      {QStringLiteral("rom.<sha1>"), ask, false},
                      {QStringLiteral("roms.<system>"), ask, false},
                      {QStringLiteral("roms.all"), ask, false},
                      {QStringLiteral("roms.manage"), allow, true},
                      {QStringLiteral("saves.manage"), allow, false}};
    m_permissions.clear();
    m_openRequests.clear();
    m_answers.clear();
    m_accessAnswers.clear();
    m_accessFault.clear();
    m_permissionFault.clear();
    m_requestCount = 0;
}

template<typename F> void MockPlatformBackend::later(F &&reply)
{
    ++m_pending;
    QTimer::singleShot(qMax(0, m_delay), this, [this, reply = std::forward<F>(reply)] {
        --m_pending;
        reply();
    });
}

void MockPlatformBackend::listCapabilities()
{
    const quint64 request = beginCapabilitiesRequest();
    later([this, request, snapshot = m_capabilities] {
        deliverCapabilities(request, QStringLiteral("ok"), snapshot);
    });
}

void MockPlatformBackend::listPermissions(const QString &profileId)
{
    const quint64 request = beginPermissionsRequest();
    if (profileId.isEmpty()) {
        later([this, request, profileId] { deliverPermissions(request, profileId, QStringLiteral("invalid-argument"), {}); });
        return;
    }
    later([this, request, profileId, snapshot = m_permissions.value(profileId)] {
        deliverPermissions(request, profileId, QStringLiteral("ok"), snapshot);
    });
}

namespace {

// The most keys an app has in one profile (services/ruya-platform/src/store.rs): of `rom.<sha1>`, and of every family.
constexpr qsizetype MaxRomKeys = 256;
constexpr qsizetype MaxAppKeys = 512;

// The service's parameter rules (services/ruya-ids: valid_sha1, valid_system_id), by the
// placeholder a family's key names (services/ruya-platform/src/capabilities.rs). A placeholder the
// mock does not know matches nothing (closed).
bool validParameter(const QString &placeholder, const QString &param)
{
    const auto all = [&](auto accepts) {
        return std::all_of(param.cbegin(), param.cend(), [&](QChar ch) { return ch.unicode() < 128 && accepts(char(ch.unicode())); });
    };
    if (placeholder == QLatin1String("<sha1>"))
        return param.size() == 40 && all([](char c) { return (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f'); });
    if (placeholder == QLatin1String("<system>")) {
        return !param.isEmpty() && param.size() <= 32
            && all([](char c) { return (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '_'; })
            && param != QLatin1String("all") && param != QLatin1String("manage");
    }
    return false;
}

// Is `capability` a key of the family `familyKey` (its exact key, or its form with one placeholder
// at the end)?
bool inFamily(const QString &familyKey, const QString &capability)
{
    const qsizetype open = familyKey.indexOf(QLatin1Char('<'));
    if (open < 0)
        return familyKey == capability;
    return capability.startsWith(familyKey.left(open))
        && validParameter(familyKey.mid(open), capability.mid(open));
}

} // namespace

QString MockPlatformBackend::check(const QString &profileId, const QString &appId, const QString &capability) const
{
    const bool known = std::any_of(m_capabilities.cbegin(), m_capabilities.cend(),
                                   [&](const CapabilityInfo &c) { return inFamily(c.key, capability); });
    if (profileId.isEmpty() || appId.isEmpty() || !known)
        return QStringLiteral("invalid-argument");
    return QStringLiteral("ok");
}

QString MockPlatformBackend::checkSet(const QString &profileId, const QString &appId, const QString &capability) const
{
    const QString status = check(profileId, appId, capability);
    if (status != QLatin1String("ok"))
        return status;
    // The service's store (services/ruya-platform/src/store.rs): a key that is set may change; a new
    // one is refused once the app holds MAX_ROM_KEYS `rom.<sha1>` keys or MAX_APP_KEYS keys in all.
    // An app's other profiles and other apps count for nothing.
    const QList<PermissionInfo> list = m_permissions.value(profileId);
    qsizetype romKeys = 0;
    qsizetype appKeys = 0;
    for (const PermissionInfo &p : list) {
        if (p.appId != appId)
            continue;
        if (p.capability == capability)
            return QStringLiteral("ok");
        ++appKeys;
        if (p.capability.startsWith(QLatin1String("rom.")))
            ++romKeys;
    }
    if (appKeys >= MaxAppKeys || (capability.startsWith(QLatin1String("rom.")) && romKeys >= MaxRomKeys))
        return QStringLiteral("limit-reached");
    return QStringLiteral("ok");
}

void MockPlatformBackend::setPermission(const QString &profileId, const QString &appId, const QString &capability,
                                        bool allowed)
{
    const QString status = m_permissionFault.isEmpty() ? checkSet(profileId, appId, capability) : m_permissionFault;
    if (status == QLatin1String("ok")) {
        QList<PermissionInfo> &list = m_permissions[profileId];
        auto it = std::find_if(list.begin(), list.end(), [&](const PermissionInfo &p) {
            return p.appId == appId && p.capability == capability;
        });
        if (it != list.end())
            it->allowed = allowed;
        else
            list.append({appId, capability, allowed});
    }
    // A change is answered at once (next turn); only the lists can be held back.
    QTimer::singleShot(0, this, [this, profileId, appId, capability, status] {
        emit permissionSet(profileId, appId, capability, status);
    });
}

void MockPlatformBackend::clearPermission(const QString &profileId, const QString &appId, const QString &capability)
{
    const QString status = m_permissionFault.isEmpty() ? check(profileId, appId, capability) : m_permissionFault;
    if (status == QLatin1String("ok")) {
        QList<PermissionInfo> &list = m_permissions[profileId];
        list.erase(std::remove_if(list.begin(), list.end(),
                                  [&](const PermissionInfo &p) {
                                      return p.appId == appId && p.capability == capability;
                                  }),
                   list.end());
    }
    QTimer::singleShot(0, this, [this, profileId, appId, capability, status] {
        emit permissionCleared(profileId, appId, capability, status);
    });
}

void MockPlatformBackend::listAccessRequests()
{
    later([this, snapshot = m_openRequests] { emit accessRequestsListed(QStringLiteral("ok"), snapshot); });
}

QString MockPlatformBackend::openManageRequest(const QString &profile, const QString &app, const QString &action,
                                               const QVariantMap &args, bool announce)
{
    const QString request = QStringLiteral("mock-request-%1").arg(++m_requestCount);
    m_openRequests.append({{QStringLiteral("request"), request},
                           {QStringLiteral("profile"), profile},
                           {QStringLiteral("app"), app},
                           {QStringLiteral("action"), action},
                           {QStringLiteral("args"), args}});
    if (announce) {
        QTimer::singleShot(0, this, [this, request, profile, app, action, args] {
            emit manageRequested({request, profile, app, action, args});
        });
    }
    return request;
}

QString MockPlatformBackend::openAccessRequest(const QString &profile, const QString &app, const QString &scope,
                                               const QVariantMap &args, bool announce)
{
    const QString request = QStringLiteral("mock-request-%1").arg(++m_requestCount);
    m_openRequests.append({{QStringLiteral("request"), request},
                           {QStringLiteral("profile"), profile},
                           {QStringLiteral("app"), app},
                           {QStringLiteral("scope"), scope},
                           {QStringLiteral("args"), args}});
    if (announce) {
        QTimer::singleShot(0, this, [this, request, profile, app, scope, args] {
            emit accessRequested({request, profile, app, scope, args});
        });
    }
    return request;
}

int MockPlatformBackend::indexOfRequest(const QString &request) const
{
    for (qsizetype i = 0; i < m_openRequests.size(); ++i) {
        if (m_openRequests.at(i).value(QStringLiteral("request")).toString() == request)
            return int(i);
    }
    return -1;
}

void MockPlatformBackend::closeRequest(const QString &request, bool announce, const QString &reason)
{
    const int index = indexOfRequest(request);
    if (index < 0)
        return;
    // The signal that tells the shell is the kind's own: the record's `action` or `scope`.
    const bool manage = m_openRequests.at(index).contains(QStringLiteral("action"));
    m_openRequests.removeAt(index);
    if (announce) {
        QTimer::singleShot(0, this, [this, request, manage, reason] {
            if (manage)
                emit manageClosed(request, reason);
            else
                emit accessClosed(request, reason);
        });
    }
}

void MockPlatformBackend::followActiveProfile(const QString &active)
{
    // As the service at a switch or a lock (door.rs, follow_profiles): only a change of the active
    // profile counts, and the requests of the profile that left are closed.
    if (active == m_active)
        return;
    const QString left = std::exchange(m_active, active);
    if (left.isEmpty())
        return;
    QStringList gone;
    for (const QVariantMap &record : std::as_const(m_openRequests)) {
        if (record.value(QStringLiteral("profile")).toString() == left)
            gone.append(record.value(QStringLiteral("request")).toString());
    }
    for (const QString &request : std::as_const(gone))
        closeRequest(request, true, QStringLiteral("profile"));
}

namespace {
// The statuses of ManageResponse that an answer may carry (Platform1.xml: never the door's own
// not-an-app or rate-limited).
bool isAnswerStatus(const QString &status)
{
    static const QStringList all{QStringLiteral("ok"),          QStringLiteral("not-found"),
                                 QStringLiteral("not-allowed"), QStringLiteral("invalid-argument"),
                                 QStringLiteral("busy"),        QStringLiteral("unavailable"),
                                 QStringLiteral("failed"),      QStringLiteral("cancelled")};
    return all.contains(status);
}
} // namespace

void MockPlatformBackend::answerManage(const QString &request, const QString &status, const QString &job)
{
    // As the service: an unknown request, another status or a job that does not fit (an "ok"
    // start-import carries its job's id, at most 64 bytes; every other answer none) is
    // "invalid-argument" and changes nothing.
    const int index = indexOfRequest(request);
    QString result = QStringLiteral("invalid-argument");
    const bool carriesJob = index >= 0 && status == QLatin1String("ok")
        && m_openRequests.at(index).value(QStringLiteral("action")).toString() == QLatin1String("start-import");
    const bool fits = carriesJob ? !job.isEmpty() && job.toUtf8().size() <= 64 : job.isEmpty();
    if (index >= 0 && isAnswerStatus(status) && fits) {
        m_openRequests.removeAt(index);
        result = QStringLiteral("ok");
    }
    m_answers.append(QVariantMap{{QStringLiteral("request"), request},
                                 {QStringLiteral("status"), status},
                                 {QStringLiteral("job"), job},
                                 {QStringLiteral("result"), result}});
    QTimer::singleShot(0, this, [this, request, result] { emit manageAnswered(request, result); });
}

void MockPlatformBackend::answerAccess(const QString &request, const QString &choice, const QStringList &ids)
{
    // As the service: an unknown request or another choice is "invalid-argument" and changes
    // nothing. A fault answers the way the service does when it cannot do what the player chose:
    // "limit-reached" (an "always" counted once) and "too-many-held" (nothing granted) ended the
    // request, "failed" left it open.
    static const QStringList choices{QStringLiteral("always"), QStringLiteral("once"), QStringLiteral("deny"),
                                     QStringLiteral("cancel")};
    const int index = indexOfRequest(request);
    QString result = QStringLiteral("invalid-argument");
    if (index >= 0 && choices.contains(choice)) {
        result = m_accessFault.isEmpty() ? QStringLiteral("ok") : m_accessFault;
        if (result == QLatin1String("ok") || result == QLatin1String("limit-reached")
            || result == QLatin1String("too-many-held"))
            m_openRequests.removeAt(index);
    }
    m_accessAnswers.append(QVariantMap{{QStringLiteral("request"), request},
                                       {QStringLiteral("choice"), choice},
                                       {QStringLiteral("ids"), ids},
                                       {QStringLiteral("result"), result}});
    QTimer::singleShot(0, this, [this, request, result] { emit accessAnswered(request, result); });
}
