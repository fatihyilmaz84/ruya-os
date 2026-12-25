#include "Power.h"
#include "ServicesChoice.h"

#include "DBusPowerBackend.h"
#include "MockPowerBackend.h"

#include <QFile>

Power::Power(std::unique_ptr<PowerBackend> backend, QObject *parent)
    : QObject(parent)
    , m_backend(std::move(backend))
{
    connect(m_backend.get(), &PowerBackend::capabilities, this,
            [this](const QString &suspend, const QString &restart, const QString &poweroff) {
                const QLatin1String yes("yes");
                const bool s = suspend == yes;
                const bool r = restart == yes;
                const bool p = poweroff == yes;
                if (s != m_suspend || r != m_restart || p != m_poweroff) {
                    // In the journal: the image checks read what logind allowed this user.
                    qInfo("ruya-shell: power: suspend=%s restart=%s poweroff=%s", qPrintable(suspend),
                          qPrintable(restart), qPrintable(poweroff));
                    m_suspend = s;
                    m_restart = r;
                    m_poweroff = p;
                    emit capabilitiesChanged();
                }
            });
    connect(m_backend.get(), &PowerBackend::finished, this, [this](const QString &action, bool ok, const QString &error) {
        setUnderWay(m_unanswered - 1, m_preparing);
        emit done(action, ok, error);
    });
    connect(m_backend.get(), &PowerBackend::preparing, this, [this](bool under) { setUnderWay(m_unanswered, under); });
    m_backend->refresh();
}

Power::~Power() = default;

Power *Power::create(QQmlEngine *, QJSEngine *)
{
    const bool mock = ruya::useMockServices();
    std::unique_ptr<PowerBackend> backend;
    if (mock)
        backend = std::make_unique<MockPowerBackend>();
    else
        backend = std::make_unique<DBusPowerBackend>();
    return new Power(std::move(backend));
}

void Power::suspend()
{
    perform(QStringLiteral("suspend"));
}

void Power::restart()
{
    perform(QStringLiteral("restart"));
}

void Power::powerOff()
{
    perform(QStringLiteral("poweroff"));
}

void Power::refresh()
{
    m_backend->refresh();
}

void Power::perform(const QString &action)
{
    m_lastAction = action;
    ++m_actionCount;
    emit lastActionChanged();
    setUnderWay(m_unanswered + 1, m_preparing);
    m_backend->perform(action);
}

void Power::setUnderWay(int unanswered, bool preparing)
{
    const bool was = busy();
    m_unanswered = unanswered;
    m_preparing = preparing;
    if (busy() != was)
        emit busyChanged();
}

void Power::mockSetCapabilities(const QString &suspend, const QString &restart, const QString &poweroff)
{
    if (auto *mock = qobject_cast<MockPowerBackend *>(m_backend.get()))
        mock->setCapabilities(suspend, restart, poweroff);
}

void Power::mockFailOnce(int ms)
{
    if (auto *mock = qobject_cast<MockPowerBackend *>(m_backend.get()))
        mock->failOnce(ms);
}

void Power::mockGoesDown(bool on)
{
    if (auto *mock = qobject_cast<MockPowerBackend *>(m_backend.get()))
        mock->setGoesDown(on);
}

void Power::mockRefuseNext()
{
    if (auto *mock = qobject_cast<MockPowerBackend *>(m_backend.get()))
        mock->refuseNext(true);
}

void Power::mockLoseService()
{
    if (auto *mock = qobject_cast<MockPowerBackend *>(m_backend.get()))
        mock->loseService();
}

void Power::mockReset()
{
    if (auto *mock = qobject_cast<MockPowerBackend *>(m_backend.get())) {
        mock->setCapabilities(QStringLiteral("yes"), QStringLiteral("yes"), QStringLiteral("yes"));
        mock->setGoesDown(false);
        mock->refuseNext(false);
    }
    if (!m_mockVerified) {
        m_mockVerified = true;
        emit capabilitiesChanged();
    }
    m_lastAction.clear();
    m_actionCount = 0;
    emit lastActionChanged();
}

void Power::mockSetSuspendVerified(bool verified)
{
    if (!m_backend->isMock() || m_mockVerified == verified)
        return;
    m_mockVerified = verified;
    emit capabilitiesChanged();
}

bool Power::sleepAllowed() const
{
    return m_suspend && suspendVerified();
}

bool Power::suspendVerified() const
{
    if (m_backend->isMock())
        return m_mockVerified;
    return qEnvironmentVariable("RUYA_SUSPEND_VERIFIED") == QLatin1String("1")
        || QFile::exists(QStringLiteral("/usr/share/ruyaos/suspend-verified"));
}
