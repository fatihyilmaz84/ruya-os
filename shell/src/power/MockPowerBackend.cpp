#include "MockPowerBackend.h"

#include <QTimer>

#include <utility>

MockPowerBackend::MockPowerBackend(QObject *parent)
    : PowerBackend(parent)
{
}

void MockPowerBackend::refresh()
{
    const QString s = m_suspend;
    const QString r = m_restart;
    const QString p = m_poweroff;
    const quint64 request = beginRefresh();
    QTimer::singleShot(0, this, [this, request, s, r, p] { deliverCapabilities(request, s, r, p); });
}

void MockPowerBackend::failOnce(int ms)
{
    const QString na = QStringLiteral("na");
    const quint64 request = beginRefresh();
    QTimer::singleShot(ms, this, [this, request, na] { deliverCapabilities(request, na, na, na); });
}

// Asynchronous like the real service, so QML behaves the same with either backend.
void MockPowerBackend::perform(const QString &action)
{
    m_asked.append(action);
    QTimer::singleShot(0, this, [this, action] {
        if (!m_asked.removeOne(action))
            return;                         // the service went away and took the answer with it
        if (std::exchange(m_refuseNext, false)) {
            emit finished(action, false, QStringLiteral("refused"));
            return;
        }
        if (m_goesDown)
            emit preparing(true);
        emit finished(action, true, QString());
    });
}

void MockPowerBackend::loseService()
{
    for (const QString &action : std::exchange(m_asked, {}))
        emit finished(action, false, QStringLiteral("no reply"));
    emit preparing(false);
}

void MockPowerBackend::setGoesDown(bool on)
{
    m_goesDown = on;
    if (!on)
        emit preparing(false);
}

void MockPowerBackend::setCapabilities(const QString &suspend, const QString &restart, const QString &poweroff)
{
    m_suspend = suspend;
    m_restart = restart;
    m_poweroff = poweroff;
    refresh();
}
