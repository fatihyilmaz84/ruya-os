#include "MockLifecycleBackend.h"
#include "MockDoorConnection.h"

#include <QTimer>

using namespace ruya::platform1;

MockLifecycleBackend::MockLifecycleBackend(MockDoorConnection *connection, QObject *parent)
    : DoorBackend(parent)
    , m_connection(connection)
{
}

void MockLifecycleBackend::call(int call, const Member &member, const QVariantList &)
{
    const QString name = QString::fromLatin1(member.name);
    QString status = m_failures.value(name);
    if (status.isEmpty() && m_connection) {
        if (name == QLatin1String("Register")) {
            m_connection->registered = true;
            status = QStringLiteral("ok");
        } else if (name == QLatin1String("SaveDone")) {
            if (!m_connection->registered) {
                status = QStringLiteral("not-registered");
            } else if (!m_stopping) {
                status = QStringLiteral("not-allowed");
            } else {
                m_stopping = false;
                status = QStringLiteral("ok");
            }
        }
    }
    if (status.isEmpty())
        status = QStringLiteral("failed");
    // Asynchronous, as over D-Bus.
    const Member *m = &member;
    QTimer::singleShot(0, this, [this, call, m, status] { reply(call, *m, status); });
}

bool MockLifecycleBackend::fire(const QString &event, const QVariant &value)
{
    const char *name = nullptr;
    QVariantList values;
    if (event == QLatin1String("background")) {
        name = "Background";
    } else if (event == QLatin1String("resume")) {
        name = "Resume";
        values = {value.toDouble()};
    } else if (event == QLatin1String("stopping")) {
        name = "Stopping";
        values = {value.toUInt()};
    } else {
        qWarning("ruya-platform-binding: mockFire: no Lifecycle event \"%s\"", qPrintable(event));
        return false;
    }
    if (!m_connection || !m_connection->registered)
        return true;   // sent to registered connections only: this one hears nothing
    if (event == QLatin1String("stopping"))
        m_stopping = true;
    const Member *m = member(LifecycleInterface, name);
    QTimer::singleShot(0, this, [this, m, values] { notify(*m, values); });
    return true;
}

void MockLifecycleBackend::setFailure(const QString &member, const QString &status)
{
    if (status.isEmpty())
        m_failures.remove(member);
    else
        m_failures.insert(member, status);
}

void MockLifecycleBackend::reset()
{
    m_failures.clear();
    m_stopping = false;
    if (m_connection)
        m_connection->registered = false;
}
