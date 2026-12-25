#pragma once

#include "PowerBackend.h"

#include <QStringList>

// Records the requested action instead of powering anything off. Every action is allowed
// unless a test narrows it with setCapabilities().
class MockPowerBackend final : public PowerBackend
{
    Q_OBJECT

public:
    explicit MockPowerBackend(QObject *parent = nullptr);

    bool isMock() const override { return true; }
    void refresh() override;
    void perform(const QString &action) override;

    // Test hook (reached through Power.mockSetCapabilities).
    void setCapabilities(const QString &suspend, const QString &restart, const QString &poweroff);
    // A refresh() whose calls fail after `ms` (logind not there yet, or a timeout): "na" for all three, until the next one.
    void failOnce(int ms);
    // From now on an action it performs is under way until this is called with false, as with logind.
    void setGoesDown(bool on);
    // The next action is refused, or (false) not after all.
    void refuseNext(bool on) { m_refuseNext = on; }
    // The service loses its name, as DBusPowerBackend sees it: a call without an answer fails, and nothing is prepared.
    void loseService();

private:
    QString m_suspend = QStringLiteral("yes");
    QString m_restart = QStringLiteral("yes");
    QString m_poweroff = QStringLiteral("yes");
    bool m_goesDown = false;
    bool m_refuseNext = false;
    QStringList m_asked;    // actions without an answer yet
};
