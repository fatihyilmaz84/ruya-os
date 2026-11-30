#include "MockPlatformBackend.h"

#include <QTimer>

#include <algorithm>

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
                      {QStringLiteral("roms.manage"), allow, true}};
    m_permissions.clear();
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

void MockPlatformBackend::setPermission(const QString &profileId, const QString &appId, const QString &capability,
                                        bool allowed)
{
    const QString status = check(profileId, appId, capability);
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
    const QString status = check(profileId, appId, capability);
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
