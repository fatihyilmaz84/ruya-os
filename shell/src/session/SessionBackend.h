#pragma once

#include "ListLog.h"
#include "SessionSignals.h"

#include <QList>
#include <QString>
#include <QVariantMap>

#include <functional>
#include <utility>

// One running-app record of org.ruyaos.Session1 (api/dbus/org.ruyaos.Session1.xml, "Running record").
struct RunningApp
{
    QString instance; // opaque, chosen by the service
    QString appId; // the Flatpak app id (a Steam child: Steam's)
    QString item; // the Library1 item id (ADR-041): "flatpak:<appId>", or "steam:<appid>" for a Steam child
    QString parent; // the parent's instance for a child instance, else ""
    QString profile;
    qint64 started = 0; // unix seconds
    QString state = QStringLiteral("starting"); // "starting" | "running" | "stopping"
    bool frozen = false; // frozen by Freeze (T-457), a profile that left or the sleep
    QString frozenBy; // why (ADR-051): "pause" | "profile" | "sleep", "" while not frozen
    int pid = 0; // the mock only: the process id its window's client has (T-459)

    // The record as QML sees it (camelCase keys).
    QVariantMap toVariant() const
    {
        return {
            {QStringLiteral("instance"), instance},
            {QStringLiteral("appId"), appId},
            {QStringLiteral("item"), item},
            {QStringLiteral("parent"), parent},
            {QStringLiteral("profile"), profile},
            {QStringLiteral("started"), started},
            {QStringLiteral("state"), state},
            {QStringLiteral("frozen"), frozen},
            {QStringLiteral("frozenBy"), frozenBy},
        };
    }
};

// Transport behind the Session QML singleton: org.ruyaos.Session1 over D-Bus, or an in-memory mock.
// Results arrive asynchronously through signals.
class SessionBackend : public SessionSignals
{
    Q_OBJECT

public:
    // Connected before anyone else can be: a change is noted before its handlers run.
    explicit SessionBackend(QObject *parent = nullptr)
        : SessionSignals(parent)
    {
        connect(this, &SessionSignals::frozenChanged, this, [this](const QString &instance, bool frozen, const QString &frozenBy) {
            m_list.signalled({instance, [frozen, frozenBy](RunningApp &app) {
                app.frozen = frozen;
                app.frozenBy = frozenBy;
            }});
        });
        connect(this, &SessionSignals::appStopping, this, [this](const QString &instance) {
            m_list.signalled({instance, [](RunningApp &app) { app.state = QStringLiteral("stopping"); }});
        });
    }

    virtual bool isMock() const = 0;
    virtual void refresh() = 0; // reports the running list
    virtual void launch(const QString &appId, const QString &profile) = 0;
    // A Library1 item (ADR-041, RUY-1051): "flatpak:<id>" is launch(id); a Steam game answers "failed"
    // until RUY-1052. The answer comes with launchItemFinished.
    virtual void launchItem(const QString &item, const QString &profile) = 0;
    virtual void stop(const QString &instance) = 0;
    // Force quit (RUY-736): SIGKILL to the whole run; AppExited "killed" follows.
    virtual void kill(const QString &instance) = 0;
    // The Ruya Hub pauses the game (T-457): the cgroup freezer of the app's units.
    virtual void freeze(const QString &instance) = 0;
    virtual void thaw(const QString &instance) = 0;
    // The running instance a process (a window's client) belongs to (T-459).
    virtual void instanceOfPid(int pid) = 0;

    // Whether the newest refresh() was answered and the service is still there.
    bool runningKnown() const { return m_list.known(); }
    // Whether a refresh() has no answer yet, with none failed since the last answer.
    bool runningAwaited() const { return m_list.awaited(); }

signals:
    // The list of running apps (the Session1 signals are SessionSignals').
    void runningListed(const QList<RunningApp> &apps);
    // A ListRunning was sent, answered or failed, or the service was lost: runningKnown() and runningAwaited() may differ
    // (after runningListed).
    void listingChanged();

protected:
    // ListRunning's replies can arrive out of order, and cross the signals: each request is numbered when it is sent, only
    // the newest outcome so far counts, and what FrozenChanged and AppStopping said since it was sent is newer than the
    // reply (ListLog.h).
    quint64 beginListing()
    {
        const quint64 request = m_list.listSent();
        emit listingChanged();
        return request;
    }
    void deliverListing(quint64 request, const QList<RunningApp> &apps)
    {
        QList<Change> newer;
        if (m_list.listAnswered(request, &newer)) {
            QList<RunningApp> now = apps;
            for (const Change &change : std::as_const(newer)) {
                for (RunningApp &app : now) {
                    if (app.instance == change.instance)
                        change.apply(app);
                }
            }
            emit runningListed(now);
        }
        emit listingChanged();
    }
    void failListing(quint64 request)
    {
        m_list.listFailed(request);
        emit listingChanged();
    }
    // The service's bus name lost its owner: what it said is no longer known. The apps may well run on.
    void loseListing()
    {
        m_list.lose();
        emit listingChanged();
    }

private:
    // What a signal said about one running app.
    struct Change
    {
        QString instance;
        std::function<void(RunningApp &)> apply;
    };
    ListLog<Change> m_list;
};
