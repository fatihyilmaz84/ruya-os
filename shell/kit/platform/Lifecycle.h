#pragma once

#include "DoorBackend.h"

#include <QObject>
#include <QQmlEngine>

// QML face of org.ruyaos.Platform1.Lifecycle (RuyaPlatform, ADR-015 A3.1; experimental, API level 0):
// an app registers for the console's lifecycle events and answers Stopping with SaveDone. One-to-one with
// the XML (Platform1Members.h): each method returns its call number and answers with <name>Finished(call,
// status); a status is the XML's word, unchanged ("ok", "not-allowed", ...; "failed" also when the call
// never reached the service). Backend: RUYA_SERVICES (ServicesChoice.h): the mock off Linux and in an
// app's offscreen tests, else the system bus.
class Lifecycle : public QObject
{
    Q_OBJECT
    QML_ELEMENT
    QML_SINGLETON

    Q_PROPERTY(bool mock READ isMock CONSTANT)

public:
    explicit Lifecycle(std::unique_ptr<DoorBackend> backend, QObject *parent = nullptr);
    ~Lifecycle() override;

    static Lifecycle *create(QQmlEngine *qmlEngine, QJSEngine *jsEngine);

    bool isMock() const { return m_door.backend()->isMock(); }

    // Register: from now on this connection receives background, resume and stopping.
    Q_INVOKABLE int registerInstance();
    // SaveDone: the answer to stopping, once the app's data is on disk.
    Q_INVOKABLE int saveDone();

    // Tests only, and only with the mock (otherwise no-ops): the console's side, as ruya-platform-mock's
    // `fire` and `fault`. mockFire("background"), mockFire("resume", frozenMs), mockFire("stopping",
    // deadlineMs): sent only after a registerInstance(); false for an unknown event. mockFail(member,
    // status): "Register" or "SaveDone" answers `status` until mockFail(member, ""). mockReset(): no
    // failures, no Stopping, the connection unregistered.
    Q_INVOKABLE bool mockFire(const QString &event, const QVariant &value = QVariant());
    Q_INVOKABLE void mockFail(const QString &member, const QString &status);
    Q_INVOKABLE void mockReset();

signals:
    void registerInstanceFinished(int call, const QString &status);
    void saveDoneFinished(int call, const QString &status);
    // The console keeps the app running behind Home: it left the front and is not frozen.
    void background();
    // Runs as usual again; frozenMs: how long the freeze or the time in the background lasted.
    void resume(double frozenMs);
    // Save now and call saveDone() within deadlineMs.
    void stopping(uint deadlineMs);

private:
    DoorCalls m_door;
};
