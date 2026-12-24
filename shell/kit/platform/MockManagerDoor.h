#pragma once

#include "DoorBackend.h"
#include "MockDoorConnection.h"

#include <QHash>
#include <QList>
#include <QPair>
#include <QPointer>
#include <QSet>
#include <QTimer>

#include <functional>
#include <utility>

// What the mocks of the manager doors (RomsManage, SavesManage) share, as their services share one gate
// (services/ruya-platform/src/manager.rs): who is let in, asked before any argument is read and again when a signal is
// sent; answers that come later, as over D-Bus; signals that reach only a connection that called Lifecycle.Register;
// and what a test scripts: a status in the service's place and an answer that waits.
class MockManagerDoor : public DoorBackend
{
    Q_OBJECT

public:
    MockManagerDoor(const char *interface, MockDoorConnection *connection, QObject *parent)
        : DoorBackend(parent)
        , m_interface(interface)
        , m_connection(connection)
    {
    }

    bool isMock() const override { return true; }

    // Tests only.
    // Whether the gate lets the caller in (its profile is the active one, its app is the listed manager app of this door
    // in the image's installation, the door's permission is allowed). True by default.
    void setAdmitted(bool admitted) { m_admitted = admitted; }
    // `member` answers `status` until it is set to "": "not-an-app" and "rate-limited" before the gate (the caller's
    // identity and rate come first), any other word after the door's own checks.
    void setFailure(const QString &member, const QString &status)
    {
        if (status.isEmpty())
            m_failures.remove(member);
        else
            m_failures.insert(member, status);
    }
    // A held member's replies wait (in the order of the calls) until it is released: the call is made and its effect
    // happens, only the answer is late: the state before a first answer.
    void setHeld(const QString &member, bool held)
    {
        if (held) {
            m_held.insert(member);
            return;
        }
        m_held.remove(member);
        auto waiting = std::exchange(m_heldReplies, {});
        for (auto &[name, send] : waiting) {
            if (name == member)
                QTimer::singleShot(0, this, send);
            else
                m_heldReplies.append({name, send});
        }
    }

protected:
    // Whether the caller passes the gate for what every member needs (admits() of manager.rs).
    virtual bool admitted() const { return m_admitted; }

    QString scripted(const QString &member) const { return m_failures.value(member); }

    // The answer that comes before the gate: the caller's identity and rate; "" for none.
    QString beforeGate(const QString &member) const
    {
        const QString status = scripted(member);
        return status == QLatin1String("not-an-app") || status == QLatin1String("rate-limited") ? status : QString();
    }

    // Runs `send`, which replies to a call of `member`: later, and not while the member is held.
    void answerLater(const QString &member, std::function<void()> send)
    {
        if (m_held.contains(member))
            m_heldReplies.append({member, std::move(send)});
        else
            QTimer::singleShot(0, this, std::move(send));
    }

    // A signal of the interface to this connection, if it registered and passes the gate now.
    void send(const char *name, const QVariantList &values)
    {
        if (!m_connection || !m_connection->registered || !admitted())
            return;
        const ruya::platform1::Member *m = ruya::platform1::member(m_interface, name);
        QTimer::singleShot(0, this, [this, m, values] { notify(*m, values); });
    }

    // Everything a test set, back to the start.
    void resetDoor()
    {
        m_admitted = true;
        m_failures.clear();
        m_held.clear();
        m_heldReplies.clear();
    }

private:
    const char *m_interface;
    QPointer<MockDoorConnection> m_connection;
    bool m_admitted = true;
    QHash<QString, QString> m_failures;
    QSet<QString> m_held;
    QList<QPair<QString, std::function<void()>>> m_heldReplies;   // (member, the reply to send)
};
