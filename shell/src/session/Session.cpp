#include "Session.h"
#include "ServicesChoice.h"

#include "DBusSessionBackend.h"
#include "Library.h"
#include "MockSessionBackend.h"
#include "Profiles.h"

Session::Session(std::unique_ptr<SessionBackend> backend, QObject *parent)
    : SessionSignals(parent)
    , m_backend(std::move(backend))
{
    connect(m_backend.get(), &SessionBackend::runningListed, this, [this](const QList<RunningApp> &apps) {
        QVariantList list;
        for (const RunningApp &a : apps)
            list.append(a.toVariant());
        if (list == m_running)
            return;             // every press of Guide reads it: what shows the running apps is not built again for nothing
        m_running = list;
        emit runningChanged();
    });
    connect(m_backend.get(), &SessionBackend::listingChanged, this, &Session::syncKnown);
    connect(m_backend.get(), &SessionBackend::launchFinished, this,
            [this](const QString &appId, const QString &profile, const QString &status, const QString &instance) {
                if (status == QLatin1String("ok"))
                    catchUp();
                emit launchFinished(appId, profile, status, instance);
            });
    connect(m_backend.get(), &SessionBackend::launchItemFinished, this,
            [this](const QString &item, const QString &profile, const QString &status, const QString &instance) {
                if (status == QLatin1String("ok"))
                    catchUp();
                emit launchItemFinished(item, profile, status, instance);
            });
    // The pure forwards: the backend's signal is Session's own (SessionSignals).
    connect(m_backend.get(), &SessionSignals::stopFinished, this, &SessionSignals::stopFinished);
    connect(m_backend.get(), &SessionBackend::killFinished, this, [this](const QString &instance, const QString &status) {
        if (status == QLatin1String("ok"))
            refresh();       // the record is "stopping" now
        emit killFinished(instance, status);
    });
    connect(m_backend.get(), &SessionSignals::freezeFinished, this, &SessionSignals::freezeFinished);
    connect(m_backend.get(), &SessionSignals::launchFailed, this, &SessionSignals::launchFailed);
    connect(m_backend.get(), &SessionSignals::thawFinished, this, &SessionSignals::thawFinished);
    connect(m_backend.get(), &SessionSignals::instanceOfPidFinished, this, &SessionSignals::instanceOfPidFinished);
    // The record changes in place, so a binding on `running` sees the new `frozen` at once, and with its
    // `frozenBy` in the same change: HubPause must never see a record the sleep froze without its reason
    // (ADR-051, its sweep would thaw it).
    connect(m_backend.get(), &SessionBackend::frozenChanged, this,
            [this](const QString &instance, bool frozen, const QString &frozenBy) {
                setRecordValues(instance, {{QStringLiteral("frozen"), frozen}, {QStringLiteral("frozenBy"), frozenBy}});
                emit frozenChanged(instance, frozen, frozenBy);
            });
    // AppStopping (RUY-1235): the record is "stopping" at once, before the thaw of the same stop arrives,
    // whoever asked for the stop. The signal goes out first (RUY-1238), so a handler still sees what held
    // when the stop began (Shell.qml's stop hold: whether the route held the game's pads).
    connect(m_backend.get(), &SessionBackend::appStopping, this, [this](const QString &instance, const QString &appId) {
        emit appStopping(instance, appId);
        setRecordValues(instance, {{QStringLiteral("state"), QStringLiteral("stopping")}});
    });
    connect(m_backend.get(), &SessionBackend::appStarted, this, [this](const QString &instance, const QString &appId) {
        catchUp();
        emit appStarted(instance, appId);
    });
    connect(m_backend.get(), &SessionBackend::appExited, this,
            [this](const QString &instance, const QString &appId, int exitCode, const QString &reason) {
                catchUp();
                emit appExited(instance, appId, exitCode, reason);
            });
    m_backend->refresh();
}

Session::~Session() = default;

void Session::syncKnown()
{
    const bool known = m_backend->runningKnown();
    m_followUp = m_followUp && m_backend->runningAwaited();
    if (known == m_known && m_followUp == m_catchingUp)
        return;
    m_known = known;
    m_catchingUp = m_followUp;
    emit knownChanged();
}

void Session::catchUp()
{
    m_followUp = m_followUp || m_known;
    m_backend->refresh();
}

void Session::refresh()
{
    m_followUp = false;
    m_backend->refresh();
}

void Session::setRecordValues(const QString &instance, const QVariantMap &values)
{
    for (QVariant &v : m_running) {
        QVariantMap m = v.toMap();
        if (m.value(QStringLiteral("instance")).toString() != instance)
            continue;
        bool changed = false;
        for (auto it = values.cbegin(); it != values.cend(); ++it) {
            if (m.value(it.key()) != it.value()) {
                m.insert(it.key(), it.value());
                changed = true;
            }
        }
        if (changed) {
            v = m;
            emit runningChanged();
        }
        return;
    }
}

Session *Session::create(QQmlEngine *qmlEngine, QJSEngine *)
{
    std::unique_ptr<SessionBackend> backend;
    const bool mock = ruya::useMockServices();
    if (mock) {
        // The mock knows the profiles of the mock Profiles service, and who is signed in (Freeze).
        backend = std::make_unique<MockSessionBackend>(
            [qmlEngine](const QString &id) {
                auto *profiles = qmlEngine ? qmlEngine->singletonInstance<Profiles *>("RuyaShell", "Profiles") : nullptr;
                if (!profiles)
                    return true;
                for (const QVariant &v : profiles->profiles()) {
                    if (v.toMap().value(QStringLiteral("id")).toString() == id)
                        return true;
                }
                return false;
            },
            [qmlEngine]() -> std::optional<QString> {
                auto *profiles = qmlEngine ? qmlEngine->singletonInstance<Profiles *>("RuyaShell", "Profiles") : nullptr;
                if (!profiles)
                    return std::nullopt;
                return profiles->activeProfile();
            },
            // LaunchItem of a ROM asks Library1 PlayWith, as ruya-session does (RUY-1683): the mock Library's answer.
            [qmlEngine](const QString &profile, const QString &item) -> std::optional<PlayWithAnswer> {
                auto *library = qmlEngine ? qmlEngine->singletonInstance<Library *>("RuyaShell", "Library") : nullptr;
                if (!library)
                    return std::nullopt;
                return library->mockPlayWith(profile, item);
            });
        // Like ruya-session (T-165): a profile that leaves has its apps frozen.
        auto *mock = static_cast<MockSessionBackend *>(backend.get());
        if (auto *profiles = qmlEngine ? qmlEngine->singletonInstance<Profiles *>("RuyaShell", "Profiles") : nullptr) {
            QObject::connect(profiles, &Profiles::activeProfileChanged, mock, &MockSessionBackend::activeProfileChanged);
            mock->activeProfileChanged();       // who is signed in now; nothing to freeze yet
        }
    } else {
        backend = std::make_unique<DBusSessionBackend>();
    }
    return new Session(std::move(backend));
}

void Session::launch(const QString &appId, const QString &profile)
{
    m_backend->launch(appId, profile);
}

void Session::launchItem(const QString &item, const QString &profile)
{
    m_backend->launchItem(item, profile);
}

void Session::stop(const QString &instance)
{
    m_backend->stop(instance);
}

void Session::kill(const QString &instance)
{
    m_backend->kill(instance);
}

void Session::freeze(const QString &instance)
{
    m_backend->freeze(instance);
}

void Session::thaw(const QString &instance)
{
    m_backend->thaw(instance);
}

void Session::instanceOfPid(int pid)
{
    m_backend->instanceOfPid(pid);
}

void Session::mockDelayPidAnswers(int ms)
{
    if (auto *mock = qobject_cast<MockSessionBackend *>(m_backend.get()))
        mock->setPidAnswerDelay(ms);
}

void Session::mockStopDelay(int ms)
{
    if (auto *mock = qobject_cast<MockSessionBackend *>(m_backend.get()))
        mock->setStopDelay(ms);
}

void Session::mockStubbornStop(bool stubborn)
{
    if (auto *mock = qobject_cast<MockSessionBackend *>(m_backend.get()))
        mock->setStubbornStop(stubborn);
}

void Session::mockIgnoreStop(bool ignore)
{
    if (auto *mock = qobject_cast<MockSessionBackend *>(m_backend.get()))
        mock->setIgnoreStop(ignore);
}

void Session::mockKillAnswer(const QString &status)
{
    if (auto *mock = qobject_cast<MockSessionBackend *>(m_backend.get()))
        mock->setKillAnswer(status);
}

void Session::mockStopAnswer(const QString &status)
{
    if (auto *mock = qobject_cast<MockSessionBackend *>(m_backend.get()))
        mock->setStopAnswer(status);
}

int Session::mockPidOf(const QString &instance) const
{
    if (auto *mock = qobject_cast<MockSessionBackend *>(m_backend.get()))
        return mock->pidOf(instance);
    return 0;
}

QVariantMap Session::instanceOf(const QString &appId, const QString &profile) const
{
    for (const QVariant &v : m_running) {
        const QVariantMap m = v.toMap();
        if (m.value(QStringLiteral("appId")).toString() == appId && m.value(QStringLiteral("profile")).toString() == profile)
            return m;
    }
    return {};
}

void Session::mockReset()
{
    if (auto *mock = qobject_cast<MockSessionBackend *>(m_backend.get()))
        mock->reset();
}

void Session::mockFailFreeze(bool fail)
{
    if (auto *mock = qobject_cast<MockSessionBackend *>(m_backend.get()))
        mock->setFailFreeze(fail);
}

void Session::mockFailThaw(bool fail)
{
    if (auto *mock = qobject_cast<MockSessionBackend *>(m_backend.get()))
        mock->setFailThaw(fail);
}

QString Session::mockStartChild(const QString &parentInstance, const QString &item)
{
    if (auto *mock = qobject_cast<MockSessionBackend *>(m_backend.get()))
        return mock->startChild(parentInstance, item);
    return {};
}

void Session::mockEndChild(const QString &instance)
{
    if (auto *mock = qobject_cast<MockSessionBackend *>(m_backend.get()))
        mock->endChild(instance);
}

void Session::mockEndFromOutside(const QString &instance)
{
    if (auto *mock = qobject_cast<MockSessionBackend *>(m_backend.get()))
        mock->endFromOutside(instance);
}

void Session::mockLaunchFailed(const QString &instance, const QString &code)
{
    if (auto *mock = qobject_cast<MockSessionBackend *>(m_backend.get()))
        mock->launchFailedWith(instance, code);
}

void Session::mockChildLaunchWait(int ms)
{
    if (auto *mock = qobject_cast<MockSessionBackend *>(m_backend.get()))
        mock->setChildLaunchWait(ms);
}

void Session::mockSleep()
{
    if (auto *mock = qobject_cast<MockSessionBackend *>(m_backend.get()))
        mock->sleep();
}

void Session::mockWake()
{
    if (auto *mock = qobject_cast<MockSessionBackend *>(m_backend.get()))
        mock->wake();
}

void Session::mockStopAll()
{
    if (auto *mock = qobject_cast<MockSessionBackend *>(m_backend.get()))
        mock->stopAll();
}

void Session::mockListRunningLate(int ms)
{
    if (auto *mock = qobject_cast<MockSessionBackend *>(m_backend.get()))
        mock->listRunningLate(ms);
}

void Session::mockListRunningTimesOut(int ms)
{
    if (auto *mock = qobject_cast<MockSessionBackend *>(m_backend.get()))
        mock->setListTimeout(ms);
}

void Session::mockServiceLost()
{
    if (auto *mock = qobject_cast<MockSessionBackend *>(m_backend.get()))
        mock->loseService();
}

void Session::mockServiceRegained()
{
    if (auto *mock = qobject_cast<MockSessionBackend *>(m_backend.get()))
        mock->regainService();
}

QStringList Session::mockCalls() const
{
    if (auto *mock = qobject_cast<MockSessionBackend *>(m_backend.get()))
        return mock->calls();
    return {};
}
