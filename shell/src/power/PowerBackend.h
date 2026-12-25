#pragma once

#include "RequestSequence.h"

#include <QObject>
#include <QString>

// Transport behind the Power QML singleton. The real one talks to systemd-logind, which is an
// upstream API (org.freedesktop.login1.Manager), so there is no RuyaOS contract file. Results
// arrive asynchronously through the signals.
class PowerBackend : public QObject
{
    Q_OBJECT

public:
    using QObject::QObject;

    virtual bool isMock() const = 0;
    // Asks the service what is allowed; answers through capabilities().
    virtual void refresh() = 0;
    // Action names: "suspend", "restart", "poweroff". Answers through finished().
    virtual void perform(const QString &action) = 0;

signals:
    // logind's Can* answers: "yes", "no", "challenge" or "na".
    void capabilities(const QString &suspend, const QString &restart, const QString &poweroff);
    void finished(const QString &action, bool ok, const QString &error);
    // logind prepares a sleep or a shutdown, whoever asked for it (true, before it answers the call), and is back from the
    // sleep or gave it up (false). It refuses another action in between.
    void preparing(bool under);

protected:
    // Every press of Guide asks, and an older refresh() can end after a newer one (a call that timed out: "na"): each is
    // numbered when it is sent, and only the newest one's answer counts.
    quint64 beginRefresh() { return m_refreshSeq.begin(); }
    void deliverCapabilities(quint64 request, const QString &suspend, const QString &restart, const QString &poweroff)
    {
        if (m_refreshSeq.acceptLatest(request))
            emit capabilities(suspend, restart, poweroff);
    }

private:
    RequestSequence m_refreshSeq;
};
