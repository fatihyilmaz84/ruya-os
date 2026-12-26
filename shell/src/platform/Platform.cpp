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

// The words of AnswerAccess's `choice`.
bool isAccessChoice(const QString &choice)
{
    return choice == QLatin1String("always") || choice == QLatin1String("once") || choice == QLatin1String("deny")
        || choice == QLatin1String("cancel");
}

// The scopes the shell can show a card or picker for, and the argument each needs (A11.3 point 2).
bool isAccessScope(const AccessRequestInfo &info)
{
    const QString &scope = info.scope;
    const bool system = !info.args.value(QStringLiteral("system")).toString().isEmpty();
    if (scope == QLatin1String("pick") || scope == QLatin1String("system"))
        return system;
    if (scope == QLatin1String("hash"))
        return system && !info.args.value(QStringLiteral("sha1s")).toStringList().isEmpty();
    return scope == QLatin1String("all");
}

// The requests about the games on drives (ADR-048 A42.1): one card shows them.
bool isDriveAction(const QString &action)
{
    return action == QLatin1String("move") || action == QLatin1String("add-location") || action == QLatin1String("remove-location");
}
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
    connect(m_backend.get(), &PlatformBackend::accessRequested, this, &Platform::takeAccessRequest);
    connect(m_backend.get(), &PlatformBackend::accessClosed, this, &Platform::closeAccess);
    connect(m_backend.get(), &PlatformBackend::accessRequestsListed, this, &Platform::onRequestsListed);
    connect(m_backend.get(), &PlatformBackend::manageAnswered, this, &Platform::manageReplied);
    connect(m_backend.get(), &PlatformBackend::accessAnswered, this, &Platform::accessReplied);
    connect(m_backend.get(), &PlatformBackend::heldOpenListed, this,
            [this](const QString &status, const QList<HeldOpenInfo> &held) {
        QVariantList list;
        for (const HeldOpenInfo &h : held) {
            list.append(QVariantMap{{QStringLiteral("profile"), h.profile},
                                    {QStringLiteral("app"), h.app},
                                    {QStringLiteral("instance"), h.instance},
                                    {QStringLiteral("ids"), h.ids}});
        }
        emit heldOpenListed(status, list);
    });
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
        // The mock stands in for the service, which follows the active profile itself: after the
        // shell has seen the switch it closes the requests of the profile that left.
        if (auto *mock = qobject_cast<MockPlatformBackend *>(platform->m_backend.get())) {
            const auto follow = [mock, profiles] { mock->followActiveProfile(profiles->activeProfile()); };
            follow(); // who is active now: nothing is open yet, so nothing is closed
            connect(profiles, &Profiles::activeProfileChanged, mock, follow);
        }
        platform->refreshRequests();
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
    // A guest seat has the defaults only. A target that is a temporary guest has them too.
    if (profiles->activeIsGuest())
        return false;
    for (const QVariant &g : profiles->guests()) {
        if (g.toMap().value(QStringLiteral("id")).toString() == profileId)
            return false;
    }
    const bool admin = profiles->active().value(QStringLiteral("role")).toString() == QLatin1String("admin");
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

QVariantList Platform::manageRequests() const
{
    QVariantList list;
    list.reserve(m_manage.queue.size());
    for (const ManageEntry &entry : m_manage.queue) {
        list.append(QVariantMap{{QStringLiteral("request"), entry.info.request},
                                {QStringLiteral("profile"), entry.info.profile},
                                {QStringLiteral("app"), entry.info.app},
                                {QStringLiteral("action"), entry.info.action},
                                {QStringLiteral("args"), entry.info.args},
                                {QStringLiteral("ids"), entry.ids},
                                {QStringLiteral("count"), int(entry.ids.size())},
                                {QStringLiteral("seq"), entry.seq},
                                {QStringLiteral("answering"), m_manage.answered.contains(entry.info.request)}});
    }
    return list;
}

bool Platform::mayManage(const QString &profileId) const
{
    auto *profiles = m_engine ? m_engine->singletonInstance<Profiles *>("RuyaShell", "Profiles") : nullptr;
    // Fails closed: an unknown profile list has no role, a temporary guest has no admin role.
    if (!profiles || profileId.isEmpty() || profiles->activeProfile() != profileId)
        return false;
    return profiles->active().value(QStringLiteral("role")).toString() == QLatin1String("admin");
}

bool Platform::mayImport(const QString &profileId) const
{
    auto *profiles = m_engine ? m_engine->singletonInstance<Profiles *>("RuyaShell", "Profiles") : nullptr;
    // Fails closed: an unknown profile list has no role, so the seat counts as a guest's.
    return profiles && !profileId.isEmpty() && profiles->activeProfile() == profileId && !profiles->activeIsGuest();
}

QString Platform::activeProfile() const
{
    auto *profiles = m_engine ? m_engine->singletonInstance<Profiles *>("RuyaShell", "Profiles") : nullptr;
    return profiles ? profiles->activeProfile() : QString();
}

void Platform::refreshRequests()
{
    // Nobody signed in, nobody to show a request to: the next sign-in asks (the service keeps it
    // for its 600 s).
    if (!activeProfile().isEmpty())
        m_backend->listAccessRequests();
}

void Platform::onRequestsListed(const QString &status, const QList<QVariantMap> &records)
{
    if (status != QLatin1String("ok"))
        return; // asked again at the next sign-in
    // One list holds both doors' requests; each kind's fromRecord takes its own.
    for (const QVariantMap &record : records) {
        if (const auto manage = ManageRequestInfo::fromRecord(record))
            takeManageRequest(*manage);
        else if (const auto access = AccessRequestInfo::fromRecord(record))
            takeAccessRequest(*access);
    }
}

bool Platform::isOfActiveProfile(const QString &profile) const
{
    // The service takes requests of the active profile only and closes a profile's requests when it
    // leaves the active seat (ManageClosed / AccessClosed "profile"), so it lists none of another
    // profile. One can still reach the shell in a race: the service and the shell hear a switch or a
    // sign-in at different moments. The filter stays as defence: such a request is not shown (a
    // security filter is not the card's job) and not answered (the service ends it; a shell answer
    // would race that close). Nobody signed in: nobody's request is the active profile's.
    return !profile.isEmpty() && profile == activeProfile();
}

template<typename Entry, typename Keep>
bool Platform::dropForeign(RequestBook<Entry> &book, Keep keep)
{
    // Not marked handled: the service closes each one, and a read-back lists one again only while
    // it is open for the active profile (a sign-in the shell heard after the request), and then it
    // is the player's to answer.
    const qsizetype before = book.queue.size();
    book.queue.removeIf([&](const Entry &entry) { return !isOfActiveProfile(entry.info.profile) && !keep(entry); });
    return book.queue.size() != before;
}

void Platform::onActiveProfileChanged()
{
    // A switch or a lock ends the requests of the profile that left the active seat, and the
    // service owns that end (RUY-1720): it closes them (the app hears cancelled, no refusal is
    // counted) and says so (ManageClosed / AccessClosed "profile"). The shell answers none of them,
    // or its answer would race the service's close (and a cancel or not-allowed is not the
    // player's); it only takes them out of its queues, so neither card shows them. The one whose
    // delete runs stays until the delete returns (its answer is a quiet no-op once the service
    // closed it), and so does one whose answer is on its way (accessReplied judges it again).
    const bool manageDropped = dropForeign(m_manage, [this](const ManageEntry &entry) {
        return entry.info.request == m_busyRequest;
    });
    const bool accessDropped = dropForeign(m_access, [this](const AccessEntry &entry) {
        return m_access.handled(entry.info.request);
    });
    // A play of the profile that left is no longer the shell's to start or answer.
    m_plays.removeIf([this](const QHash<QString, QString>::iterator it) { return !isOfActiveProfile(it.value()); });
    if (manageDropped)
        emit manageRequestChanged();
    if (accessDropped)
        emit accessRequestChanged();
    refreshRequests();
}

void Platform::takeManageRequest(const ManageRequestInfo &info)
{
    // Each request is dealt with once: a read-back lists what a signal announced before.
    if (m_manage.known(info.request) || m_plays.contains(info.request))
        return;
    // Another profile's request is never shown and never answered (isOfActiveProfile).
    if (!isOfActiveProfile(info.profile))
        return;
    if (info.action == QLatin1String("play")) {
        takePlay(info);
        return;
    }
    if (info.action == QLatin1String("start-import")) {
        takeImport(info);
        return;
    }
    if (info.action == QLatin1String("choose-default-app")) {
        takeDefaultApp(info);
        return;
    }
    if (isDriveAction(info.action)) {
        takeDrive(info);
        return;
    }
    // What the shell cannot execute is not left to wait its 600 s.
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
    m_manage.queue.append({++m_seq, info, ids});
    emit manageRequestChanged();
}

void Platform::takeImport(const ManageRequestInfo &info)
{
    // A12.3: anyone admitted but a guest; the sheet is never shown to one.
    if (!mayImport(info.profile)) {
        answerManage(info.request, QStringLiteral("not-allowed"));
        return;
    }
    // v1 copies to "internal" only (in-place locations are RUY-1420's): another location is no
    // place the sheet can import to.
    if (info.args.value(QStringLiteral("location")).toString() != QLatin1String("internal")) {
        answerManage(info.request, QStringLiteral("not-found"));
        return;
    }
    m_manage.queue.append({++m_seq, info, {}});
    emit manageRequestChanged();
}

void Platform::takeDefaultApp(const ManageRequestInfo &info)
{
    // A17.5: anyone admitted but a guest, as an import. The door checked the system with Library1;
    // the picker's own read says whether it still stands.
    const QVariant system = info.args.value(QStringLiteral("system"));
    if (system.metaType().id() != QMetaType::QString || system.toString().isEmpty()) {
        answerManage(info.request, QStringLiteral("invalid-argument"));
        return;
    }
    if (!mayImport(info.profile)) {
        answerManage(info.request, QStringLiteral("not-allowed"));
        return;
    }
    m_manage.queue.append({++m_seq, info, {}});
    emit manageRequestChanged();
}

void Platform::takeDrive(const ManageRequestInfo &info)
{
    const auto isText = [&info](const QString &key) {
        const QVariant value = info.args.value(key);
        return value.metaType().id() == QMetaType::QString && !value.toString().isEmpty();
    };
    // The door checked the forms; which location there is, GameData1 says.
    const bool move = info.action == QLatin1String("move");
    const bool formed = (info.action == QLatin1String("add-location") || isText(QStringLiteral("location")))
        && (!move || info.args.value(QStringLiteral("filter")).metaType().id() == QMetaType::QVariantMap);
    if (!formed) {
        answerManage(info.request, QStringLiteral("invalid-argument"));
        return;
    }
    if (!mayManage(info.profile)) {
        answerManage(info.request, QStringLiteral("not-allowed"));
        return;
    }
    m_manage.queue.append({++m_seq, info, {}});
    emit manageRequestChanged();
}

void Platform::takePlay(const ManageRequestInfo &info)
{
    const QVariant id = info.args.value(QStringLiteral("id"));
    if (id.metaType().id() != QMetaType::QString || id.toString().isEmpty()) {
        answerManage(info.request, QStringLiteral("invalid-argument"));
        return;
    }
    // No card and no admin rule (A12.1 point 2): the Shell's launch path decides.
    m_plays.insert(info.request, info.profile);
    emit playRequested(info.request, info.app, id.toString());
}

bool Platform::playOpen(const QString &request) const
{
    const auto it = m_plays.constFind(request);
    return it != m_plays.constEnd() && !m_manage.handled(request) && isOfActiveProfile(it.value());
}

bool Platform::answerPlay(const QString &request, const QString &status)
{
    static const QStringList words = {QStringLiteral("ok"), QStringLiteral("not-found"), QStringLiteral("no-app"),
                                      QStringLiteral("unavailable"), QStringLiteral("failed")};
    if (!words.contains(status)) {
        qWarning("ruya-shell: a play answered '%s' refused", qUtf8Printable(status));
        return false;
    }
    if (!playOpen(request))
        return false;
    m_plays.remove(request);
    answerManage(request, status);
    return true;
}

void Platform::closeManage(const QString &request)
{
    m_plays.remove(request);
    // The service ended it: no answer is owed, and a later read-back must not bring it back.
    if (!m_manage.handled(request))
        m_manage.rememberHandled(request);
    const int index = m_manage.indexOf(request);
    // If its delete runs, the delete finishes but the answer is not sent (it is handled).
    if (index >= 0) {
        m_manage.queue.removeAt(index);
        emit manageRequestChanged();
    }
}

void Platform::answerManage(const QString &request, const QString &status, const QString &job)
{
    // At most one answer per request, and none for one the service closed.
    if (m_manage.handled(request))
        return;
    m_manage.rememberHandled(request);
    m_backend->answerManage(request, status, job);
    // The status is kept for manageReplied. A queued request stays listed until the service replies,
    // `answering` now (the card hides).
    m_manage.answered.insert(request, status);
    if (m_manage.indexOf(request) >= 0)
        emit manageRequestChanged();
}

void Platform::manageReplied(const QString &request, const QString &result)
{
    const QString status = m_manage.answered.take(request);
    const int index = m_manage.indexOf(request);
    if (index >= 0) {
        m_manage.queue.removeAt(index);
        emit manageRequestChanged();
    }
    emit manageAnswered(request, status, result);
}

void Platform::confirmManage(const QString &request)
{
    const int index = m_manage.indexOf(request);
    if (index < 0 || !m_busyRequest.isEmpty())
        return;
    const ManageEntry entry = m_manage.queue.at(index);
    if (entry.info.action != QLatin1String("delete") || m_manage.handled(entry.info.request))
        return; // the import sheet's (answerImport), or its answer is on its way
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
        || status == QLatin1String("invalid-argument") || status == QLatin1String("unavailable")
        || status == QLatin1String("failed");
    answerManage(request, same ? status : QStringLiteral("failed"));
}

void Platform::cancelManage(const QString &request)
{
    if (m_manage.indexOf(request) < 0 || !m_busyRequest.isEmpty())
        return;
    answerManage(request, QStringLiteral("cancelled"));
}

bool Platform::answerImport(const QString &request, const QString &status, const QString &job)
{
    static const QStringList words{QStringLiteral("ok"),       QStringLiteral("cancelled"),   QStringLiteral("busy"),
                                   QStringLiteral("not-found"), QStringLiteral("not-allowed"), QStringLiteral("failed")};
    if (!words.contains(status)) {
        qWarning("ruya-shell: a start-import answered '%s' refused", qUtf8Printable(status));
        return false;
    }
    // One that does not fit would leave the request open.
    if (!manageAnswerFits(QStringLiteral("start-import"), status, job)) {
        qWarning("ruya-shell: a start-import answered '%s' with a job that does not fit refused", qUtf8Printable(status));
        return false;
    }
    return answerQueued(request, QStringLiteral("start-import"), status, job);
}

bool Platform::answerDefaultApp(const QString &request, const QString &status)
{
    static const QStringList words{QStringLiteral("ok"), QStringLiteral("cancelled"), QStringLiteral("failed")};
    if (!words.contains(status)) {
        qWarning("ruya-shell: a choose-default-app answered '%s' refused", qUtf8Printable(status));
        return false;
    }
    return answerQueued(request, QStringLiteral("choose-default-app"), status);
}

bool Platform::answerDrive(const QString &request, const QString &status, const QString &job)
{
    const int index = m_manage.indexOf(request);
    const QString action = index < 0 ? QString() : m_manage.queue.at(index).info.action;
    if (!isDriveAction(action))
        return false;
    if (!manageAnswerFits(action, status, job)) {
        qWarning("ruya-shell: a %s answered '%s' with a word or a job that does not fit refused", qUtf8Printable(action), qUtf8Printable(status));
        return false;
    }
    return answerQueued(request, action, status, job);
}

void Platform::readHeldOpen()
{
    m_backend->heldOpen();
}

bool Platform::answerQueued(const QString &request, const QString &action, const QString &status, const QString &job)
{
    const int index = m_manage.indexOf(request);
    if (index < 0)
        return false;
    const ManageEntry &entry = m_manage.queue.at(index);
    if (entry.info.action != action || m_manage.handled(request) || !isOfActiveProfile(entry.info.profile))
        return false;
    answerManage(request, status, job);
    return true;
}

QVariantList Platform::accessRequests() const
{
    QVariantList list;
    list.reserve(m_access.queue.size());
    for (const AccessEntry &entry : m_access.queue) {
        const QVariantMap &args = entry.info.args;
        list.append(QVariantMap{{QStringLiteral("request"), entry.info.request},
                                {QStringLiteral("profile"), entry.info.profile},
                                {QStringLiteral("app"), entry.info.app},
                                {QStringLiteral("scope"), entry.info.scope},
                                {QStringLiteral("args"), args},
                                {QStringLiteral("system"), args.value(QStringLiteral("system")).toString()},
                                {QStringLiteral("several"), args.value(QStringLiteral("several")).toBool()},
                                {QStringLiteral("sha1s"), args.value(QStringLiteral("sha1s")).toStringList()},
                                {QStringLiteral("seq"), entry.seq},
                                {QStringLiteral("answering"), m_access.answered.contains(entry.info.request)}});
    }
    return list;
}

void Platform::takeAccessRequest(const AccessRequestInfo &info)
{
    // Each request is dealt with once: a read-back lists what a signal announced before.
    if (m_access.known(info.request))
        return;
    // Only the active profile's app is asked of the player; another profile's request is neither
    // shown nor answered (isOfActiveProfile).
    if (!isOfActiveProfile(info.profile))
        return;
    // A request the card cannot show is cancelled at once: the app hears cancelled, nothing is
    // stored, and nobody waits for the 600 s.
    if (!isAccessScope(info)) {
        sendAccessAnswer(info.request, QStringLiteral("cancel"), {});
        return;
    }
    m_access.queue.append({++m_seq, info});
    emit accessRequestChanged();
}

void Platform::closeAccess(const QString &request)
{
    // The service ended it: no answer is owed, and a later read-back must not bring it back.
    if (!m_access.handled(request))
        m_access.rememberHandled(request);
    const int index = m_access.indexOf(request);
    if (index >= 0) {
        m_access.queue.removeAt(index);
        emit accessRequestChanged();
    }
}

void Platform::answerAccess(const QString &request, const QString &choice, const QStringList &ids)
{
    if (!isAccessChoice(choice)) {
        qWarning("ruya-shell: AnswerAccess of an unknown choice '%s' refused", qUtf8Printable(choice));
        return;
    }
    // Only a request the player was asked: never another by its place in the queue.
    if (m_access.indexOf(request) < 0)
        return;
    // Each id once, in the order given (the service refuses a repeated one).
    QStringList distinct = ids;
    distinct.removeDuplicates();
    sendAccessAnswer(request, choice, distinct);
}

void Platform::sendAccessAnswer(const QString &request, const QString &choice, const QStringList &ids)
{
    // At most one answer per request, and none for one the service closed. A queued request stays
    // listed until the service replies, `answering` now (the card hides).
    if (m_access.handled(request))
        return;
    m_access.rememberHandled(request);
    m_access.answered.insert(request, choice);
    m_backend->answerAccess(request, choice, ids);
    if (m_access.indexOf(request) >= 0)
        emit accessRequestChanged();
}

void Platform::accessReplied(const QString &request, const QString &result)
{
    const QString choice = m_access.answered.take(request);
    const int index = m_access.indexOf(request);
    const QString app = index >= 0 ? m_access.queue.at(index).info.app : QString();
    if (result == QLatin1String("failed")) {
        // The service did not take it and keeps the request open: the player may answer again (or a
        // later read-back asks again for one the shell cancelled on its own). The reply can come
        // after a profile switch, which skipped this request because its answer was on its way: it is
        // judged again, and one that is no longer the active profile's leaves the queue unanswered,
        // as the switch would have done (the service closes it).
        // Either way it is no longer `answering`.
        m_access.forget(request);
        if (index >= 0) {
            if (!isOfActiveProfile(m_access.queue.at(index).info.profile))
                m_access.queue.removeAt(index);
            emit accessRequestChanged();
        }
    } else if (index >= 0) {
        // "invalid-argument" is the service no longer knowing the request (or not waiting for the
        // player), "too-many-held" an instance at its cap of ROMs (the app hears "failed" and words
        // it): dropped quietly like the others.
        m_access.queue.removeAt(index);
        emit accessRequestChanged();
    }
    emit accessAnswered(request, choice, result);
    // "limit-reached" is the store's cap (Platform1.xml, AnswerAccess). An "always" it could not keep
    // was granted only this time: the player is told. A "deny" at the cap is not worded.
    if (result == QLatin1String("limit-reached") && choice == QLatin1String("always"))
        emit limitReached(request, app);
}

QString Platform::mockManageRequest(const QString &profile, const QString &app, const QString &action,
                                    const QVariantMap &args, bool announce)
{
    auto *mock = qobject_cast<MockPlatformBackend *>(m_backend.get());
    return mock ? mock->openManageRequest(profile, app, action, args, announce) : QString();
}

void Platform::mockRefreshRequestsDelayed(int ms)
{
    if (auto *mock = qobject_cast<MockPlatformBackend *>(m_backend.get())) {
        mock->setReplyDelay(ms);
        mock->listAccessRequests();
        mock->setReplyDelay(0);
    }
}

QString Platform::mockAccessRequest(const QString &profile, const QString &app, const QString &scope,
                                    const QVariantMap &args, bool announce)
{
    auto *mock = qobject_cast<MockPlatformBackend *>(m_backend.get());
    return mock ? mock->openAccessRequest(profile, app, scope, args, announce) : QString();
}

void Platform::mockCloseRequest(const QString &request, bool announce, const QString &reason)
{
    if (auto *mock = qobject_cast<MockPlatformBackend *>(m_backend.get()))
        mock->closeRequest(request, announce, reason);
}

QVariantList Platform::mockManageAnswers() const
{
    auto *mock = qobject_cast<MockPlatformBackend *>(m_backend.get());
    return mock ? mock->answers() : QVariantList();
}

QVariantList Platform::mockAccessAnswers() const
{
    auto *mock = qobject_cast<MockPlatformBackend *>(m_backend.get());
    return mock ? mock->accessAnswers() : QVariantList();
}

void Platform::mockSetHeldOpen(const QVariantList &held, const QString &status)
{
    auto *mock = qobject_cast<MockPlatformBackend *>(m_backend.get());
    if (!mock)
        return;
    QList<HeldOpenInfo> list;
    for (const QVariant &value : held) {
        const QVariantMap h = value.toMap();
        list.append({h.value(QStringLiteral("profile")).toString(), h.value(QStringLiteral("app")).toString(),
                     h.value(QStringLiteral("instance")).toString(), h.value(QStringLiteral("ids")).toStringList()});
    }
    mock->setHeldOpen(list, status);
}

void Platform::mockAccessFault(const QString &status)
{
    if (auto *mock = qobject_cast<MockPlatformBackend *>(m_backend.get()))
        mock->setAccessFault(status);
}

void Platform::mockPermissionFault(const QString &status)
{
    if (auto *mock = qobject_cast<MockPlatformBackend *>(m_backend.get()))
        mock->setPermissionFault(status);
}

void Platform::mockReset()
{
    if (auto *mock = qobject_cast<MockPlatformBackend *>(m_backend.get())) {
        mock->reset();
        const bool hadRequests = !m_manage.queue.isEmpty();
        const bool hadAccess = !m_access.queue.isEmpty();
        const bool wasBusy = !m_busyRequest.isEmpty();
        m_manage.clear();
        m_access.clear();
        m_plays.clear();
        m_busyRequest.clear();
        m_deleteCall = 0;
        if (hadRequests)
            emit manageRequestChanged();
        if (hadAccess)
            emit accessRequestChanged();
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

int Platform::mockOpenRequests() const
{
    auto *mock = qobject_cast<MockPlatformBackend *>(m_backend.get());
    return mock ? mock->openRequestCount() : 0;
}
