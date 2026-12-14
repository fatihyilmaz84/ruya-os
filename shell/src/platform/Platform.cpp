#include "Platform.h"
#include "ServicesChoice.h"

#include "DBusPlatformBackend.h"
#include "GameData.h"
#include "MockPlatformBackend.h"
#include "Profiles.h"

#include <QTimer>

#include <algorithm>

namespace {
constexpr qsizetype MaxManageIds = 500;     // Platform1 Delete: 1 to 500 distinct ids
constexpr qsizetype MaxHandledRemembered = 256;
}

Platform::Platform(std::unique_ptr<PlatformBackend> backend, QObject *parent)
    : QObject(parent)
    , m_backend(std::move(backend))
{
    connect(m_backend.get(), &PlatformBackend::capabilitiesListed, this,
            [this](const QString &status, const QList<CapabilityInfo> &list) {
        if (status != QLatin1String("ok")) {
            emit capabilitiesFailed(status);
            return;
        }
        m_capabilities.clear();
        for (const CapabilityInfo &c : list) {
            m_capabilities.append(QVariantMap{{QStringLiteral("key"), c.key},
                                              {QStringLiteral("defaultState"), c.defaultState},
                                              {QStringLiteral("adminOnly"), c.adminOnly}});
        }
        emit capabilitiesChanged();
    });
    connect(m_backend.get(), &PlatformBackend::permissionsListed, this,
            [this](const QString &profileId, const QString &status, const QList<PermissionInfo> &list) {
        if (status != QLatin1String("ok")) {
            emit permissionsFailed(profileId, status);
            return;
        }
        m_permissions.clear();
        for (const PermissionInfo &p : list) {
            m_permissions.append(QVariantMap{{QStringLiteral("appId"), p.appId},
                                             {QStringLiteral("capability"), p.capability},
                                             {QStringLiteral("allowed"), p.allowed}});
        }
        m_permissionsProfile = profileId;
        emit permissionsChanged();
    });
    connect(m_backend.get(), &PlatformBackend::permissionSet, this, &Platform::setPermissionFinished);
    connect(m_backend.get(), &PlatformBackend::permissionCleared, this, &Platform::clearPermissionFinished);
    connect(m_backend.get(), &PlatformBackend::manageRequested, this, &Platform::takeManageRequest);
    connect(m_backend.get(), &PlatformBackend::manageClosed, this, &Platform::closeManage);
    connect(m_backend.get(), &PlatformBackend::accessRequestsListed, this,
            [this](const QString &status, const QList<QVariantMap> &records) {
        if (status != QLatin1String("ok"))
            return; // asked again at the next sign-in
        for (const QVariantMap &record : records) {
            if (const auto request = ManageRequestInfo::fromRecord(record))
                takeManageRequest(*request);
        }
    });
    connect(m_backend.get(), &PlatformBackend::manageAnswered, this, &Platform::manageReplied);
}

Platform::~Platform() = default;

Platform *Platform::create(QQmlEngine *qmlEngine, QJSEngine *)
{
    const bool mock = ruya::useMockServices();
    std::unique_ptr<PlatformBackend> backend;
    if (mock)
        backend = std::make_unique<MockPlatformBackend>();
    else
        backend = std::make_unique<DBusPlatformBackend>();
    auto *platform = new Platform(std::move(backend));
    platform->m_engine = qmlEngine;
    if (auto *gameData = platform->gameData())
        connect(gameData, &GameData::deleteFinished, platform, &Platform::deleteReplied);
    if (auto *profiles = qmlEngine ? qmlEngine->singletonInstance<Profiles *>("RuyaShell", "Profiles") : nullptr) {
        connect(profiles, &Profiles::activeProfileChanged, platform, &Platform::onActiveProfileChanged);
        platform->refreshManageRequests();
    }
    return platform;
}

GameData *Platform::gameData() const
{
    return m_engine ? m_engine->singletonInstance<GameData *>("RuyaShell", "GameData") : nullptr;
}

bool Platform::mayChange(const QString &profileId, const QString &key) const
{
    auto *profiles = m_engine ? m_engine->singletonInstance<Profiles *>("RuyaShell", "Profiles") : nullptr;
    // Fail closed: without the families (not loaded yet, or the service did not answer) the
    // admin-only flag is unknown, so nobody may change anything.
    if (!profiles || profileId.isEmpty() || m_capabilities.isEmpty())
        return false;
    // A temporary guest is the active profile (it is not in `profiles`, so `active` is empty) or a
    // guest-role profile is: it has the defaults only. A target that is a temporary guest has them
    // too.
    const QVariantMap active = profiles->active();
    const QString role = active.value(QStringLiteral("role")).toString();
    if (active.isEmpty() || role == QLatin1String("guest"))
        return false;
    for (const QVariant &g : profiles->guests()) {
        if (g.toMap().value(QStringLiteral("id")).toString() == profileId)
            return false;
    }
    const bool admin = role == QLatin1String("admin");
    if (!admin && profileId != profiles->activeProfile())
        return false;
    if (admin || key.isEmpty())
        return true;
    for (const QVariant &c : m_capabilities) {
        const QVariantMap cap = c.toMap();
        if (cap.value(QStringLiteral("key")).toString() == key)
            return !cap.value(QStringLiteral("adminOnly")).toBool();
    }
    return true;
}

void Platform::refreshCapabilities()
{
    m_backend->listCapabilities();
}

void Platform::refreshPermissions(const QString &profileId)
{
    m_backend->listPermissions(profileId);
}

void Platform::setPermission(const QString &profileId, const QString &appId, const QString &capability, bool allowed)
{
    if (!mayChange(profileId, capability)) {
        QTimer::singleShot(0, this, [this, profileId, appId, capability] {
            emit setPermissionFinished(profileId, appId, capability, QStringLiteral("not-allowed"));
        });
        return;
    }
    m_backend->setPermission(profileId, appId, capability, allowed);
}

void Platform::clearPermission(const QString &profileId, const QString &appId, const QString &capability)
{
    if (!mayChange(profileId, capability)) {
        QTimer::singleShot(0, this, [this, profileId, appId, capability] {
            emit clearPermissionFinished(profileId, appId, capability, QStringLiteral("not-allowed"));
        });
        return;
    }
    m_backend->clearPermission(profileId, appId, capability);
}

QVariantMap Platform::manageRequest() const
{
    if (m_manageQueue.isEmpty())
        return {};
    const ManageEntry &entry = m_manageQueue.first();
    return {{QStringLiteral("request"), entry.info.request},
            {QStringLiteral("profile"), entry.info.profile},
            {QStringLiteral("app"), entry.info.app},
            {QStringLiteral("action"), entry.info.action},
            {QStringLiteral("args"), entry.info.args},
            {QStringLiteral("ids"), entry.ids},
            {QStringLiteral("count"), int(entry.ids.size())},
            {QStringLiteral("seq"), entry.seq}};
}

bool Platform::mayManage(const QString &profileId) const
{
    auto *profiles = m_engine ? m_engine->singletonInstance<Profiles *>("RuyaShell", "Profiles") : nullptr;
    // Fails closed: an unknown profile list has no role, a temporary guest has no admin role.
    if (!profiles || profileId.isEmpty() || profiles->activeProfile() != profileId)
        return false;
    return profiles->active().value(QStringLiteral("role")).toString() == QLatin1String("admin");
}

int Platform::indexOfManage(const QString &request) const
{
    for (qsizetype i = 0; i < m_manageQueue.size(); ++i) {
        if (m_manageQueue.at(i).info.request == request)
            return int(i);
    }
    return -1;
}

void Platform::rememberHandled(const QString &request)
{
    m_handled.append(request);
    if (m_handled.size() > MaxHandledRemembered)
        m_handled.removeFirst();
}

void Platform::refreshManageRequests()
{
    // Nobody signed in, nobody to show a request to: the next sign-in asks (the service keeps it
    // for its 600 s).
    auto *profiles = m_engine ? m_engine->singletonInstance<Profiles *>("RuyaShell", "Profiles") : nullptr;
    if (profiles && !profiles->activeProfile().isEmpty())
        m_backend->listAccessRequests();
}

void Platform::onActiveProfileChanged()
{
    // A profile switch freezes the old profile's apps, it does not end them, so their requests stay
    // open at the service: answer the ones nobody may confirm now (the profile that asked is not the
    // active admin), or they would hold the card, and the requests behind them, for their 600 s. The
    // one whose delete runs is answered when the delete returns. The queue is copied: answering
    // changes it.
    const QList<ManageEntry> queue = m_manageQueue;
    for (const ManageEntry &entry : queue) {
        if (entry.info.request != m_busyRequest && !mayManage(entry.info.profile))
            answerManage(entry.info.request, QStringLiteral("not-allowed"));
    }
    refreshManageRequests();
}

void Platform::takeManageRequest(const ManageRequestInfo &info)
{
    // Each request is dealt with once: a read-back lists what a signal announced before.
    if (m_handled.contains(info.request) || indexOfManage(info.request) >= 0)
        return;
    // What the shell cannot execute yet is not left to wait its 600 s.
    if (info.action != QLatin1String("delete")) {
        answerManage(info.request, QStringLiteral("failed"));
        return;
    }
    QStringList ids = info.args.value(QStringLiteral("ids")).toStringList();
    ids.removeDuplicates();
    if (ids.isEmpty() || ids.size() > MaxManageIds || ids.contains(QString())) {
        answerManage(info.request, QStringLiteral("invalid-argument"));
        return;
    }
    if (!mayManage(info.profile)) {
        answerManage(info.request, QStringLiteral("not-allowed"));
        return;
    }
    m_manageQueue.append({++m_manageSeq, info, ids});
    emit manageRequestChanged();
}

void Platform::closeManage(const QString &request)
{
    // The service ended it: no answer is owed, and a later read-back must not bring it back.
    if (!m_handled.contains(request))
        rememberHandled(request);
    const int index = indexOfManage(request);
    // If its delete runs, the delete finishes but the answer is not sent (it is handled).
    if (index >= 0) {
        m_manageQueue.removeAt(index);
        emit manageRequestChanged();
    }
}

void Platform::answerManage(const QString &request, const QString &status)
{
    // At most one answer per request, and none for one the service closed.
    if (m_handled.contains(request))
        return;
    rememberHandled(request);
    // It stays in the queue until the service replies, so the card shows it until then.
    m_backend->answerManage(request, status, QString());
    // The status is kept for manageReplied.
    m_answered.insert(request, status);
}

void Platform::manageReplied(const QString &request, const QString &result)
{
    const QString status = m_answered.take(request);
    const int index = indexOfManage(request);
    if (index >= 0) {
        m_manageQueue.removeAt(index);
        emit manageRequestChanged();
    }
    emit manageAnswered(request, status, result);
}

void Platform::confirmManage()
{
    if (m_manageQueue.isEmpty() || !m_busyRequest.isEmpty())
        return;
    const ManageEntry entry = m_manageQueue.first();
    if (m_handled.contains(entry.info.request))
        return; // its answer is on its way
    auto *data = gameData();
    if (!mayManage(entry.info.profile)) {
        answerManage(entry.info.request, QStringLiteral("not-allowed"));
        return;
    }
    if (!data) {
        answerManage(entry.info.request, QStringLiteral("failed"));
        return;
    }
    m_busyRequest = entry.info.request;
    emit manageBusyChanged();
    m_deleteCall = data->deleteEntries(entry.ids);
}

void Platform::deleteReplied(quint64 call, const QString &status)
{
    if (call != m_deleteCall || m_busyRequest.isEmpty())
        return; // another caller's delete
    const QString request = m_busyRequest;
    m_busyRequest.clear();
    m_deleteCall = 0;
    emit manageBusyChanged();
    // The service's words for a refused delete are the app's answer words too; anything else is
    // "failed".
    const bool same = status == QLatin1String("ok") || status == QLatin1String("busy")
        || status == QLatin1String("invalid-argument") || status == QLatin1String("failed");
    answerManage(request, same ? status : QStringLiteral("failed"));
}

void Platform::cancelManage()
{
    if (m_manageQueue.isEmpty() || !m_busyRequest.isEmpty())
        return;
    answerManage(m_manageQueue.first().info.request, QStringLiteral("cancelled"));
}

QString Platform::mockManageRequest(const QString &profile, const QString &app, const QString &action,
                                    const QVariantMap &args, bool announce)
{
    auto *mock = qobject_cast<MockPlatformBackend *>(m_backend.get());
    return mock ? mock->openManageRequest(profile, app, action, args, announce) : QString();
}

void Platform::mockRefreshManageDelayed(int ms)
{
    if (auto *mock = qobject_cast<MockPlatformBackend *>(m_backend.get())) {
        mock->setReplyDelay(ms);
        mock->listAccessRequests();
        mock->setReplyDelay(0);
    }
}

QString Platform::mockRomRequest(const QString &profile, const QString &app)
{
    auto *mock = qobject_cast<MockPlatformBackend *>(m_backend.get());
    return mock ? mock->openRomRequest(profile, app) : QString();
}

void Platform::mockCloseManage(const QString &request, bool announce)
{
    if (auto *mock = qobject_cast<MockPlatformBackend *>(m_backend.get()))
        mock->closeManageRequest(request, announce);
}

QVariantList Platform::mockManageAnswers() const
{
    auto *mock = qobject_cast<MockPlatformBackend *>(m_backend.get());
    return mock ? mock->answers() : QVariantList();
}

void Platform::mockReset()
{
    if (auto *mock = qobject_cast<MockPlatformBackend *>(m_backend.get())) {
        mock->reset();
        const bool hadRequests = !m_manageQueue.isEmpty();
        const bool wasBusy = !m_busyRequest.isEmpty();
        m_manageQueue.clear();
        m_handled.clear();
        m_answered.clear();
        m_busyRequest.clear();
        m_deleteCall = 0;
        if (hadRequests)
            emit manageRequestChanged();
        if (wasBusy)
            emit manageBusyChanged();
        // Back to the unloaded state: no families listed yet (mayChange fails closed on it).
        if (!m_capabilities.isEmpty()) {
            m_capabilities.clear();
            emit capabilitiesChanged();
        }
    }
}

void Platform::mockRefreshDelayed(int ms, const QString &profileId)
{
    if (auto *mock = qobject_cast<MockPlatformBackend *>(m_backend.get())) {
        mock->setReplyDelay(ms);
        mock->listPermissions(profileId);
        mock->setReplyDelay(0);
    }
}

int Platform::mockPendingReplies() const
{
    auto *mock = qobject_cast<MockPlatformBackend *>(m_backend.get());
    return mock ? mock->pendingReplies() : 0;
}
