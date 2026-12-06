#pragma once

#include "DoorBackend.h"

#include <QHash>
#include <QPointer>

class MockDoorConnection;

// org.ruyaos.Platform1.Lifecycle as ruya-platform answers it (services/ruya-platform/src/lifecycle.rs),
// in memory: Register is "ok" (also again) and makes the connection receive Background, Resume and
// Stopping; SaveDone is "not-registered" before a Register, "not-allowed" without a Stopping before it
// (once per Stopping), else "ok". The console's side is the test's: fire() sends an event, as
// `ruya-platform-mock fire` does, and fail() makes a member answer another status word, as its `fault`.
class MockLifecycleBackend final : public DoorBackend
{
    Q_OBJECT

public:
    explicit MockLifecycleBackend(MockDoorConnection *connection, QObject *parent = nullptr);

    bool isMock() const override { return true; }
    void call(int call, const ruya::platform1::Member &member, const QVariantList &args) override;

    // Tests only. `event`: "background", "resume" (value: frozen_ms) or "stopping" (value: deadline_ms);
    // a connection that did not register hears nothing. False for an unknown event.
    bool fire(const QString &event, const QVariant &value);
    // `member` ("Register", "SaveDone") answers `status` from now on, changing nothing; "" ends it.
    void setFailure(const QString &member, const QString &status);
    void reset();

private:
    QPointer<MockDoorConnection> m_connection;
    bool m_stopping = false;
    QHash<QString, QString> m_failures;
};
