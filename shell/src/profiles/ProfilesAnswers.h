#pragma once

#include <QObject>
#include <QString>

// The answers to what the shell asks of org.ruyaos.Profiles1, declared once for the backend that gives them
// (ProfilesBackend) and the singleton that hands them to QML (Profiles). `status`: see api/dbus/org.ruyaos.Profiles1.xml.
// attemptsLeft and retryAfterSecs go with "wrong-pin" and "locked-out" (0 otherwise).
class ProfilesAnswers : public QObject
{
    Q_OBJECT

public:
    using QObject::QObject;

signals:
    void switchFinished(const QString &id, const QString &status, int attemptsLeft, int retryAfterSecs);
    // `id` is the new profile on "ok".
    void createFinished(const QString &status, const QString &id, int attemptsLeft, int retryAfterSecs);
    void setPinFinished(const QString &id, const QString &status, int attemptsLeft, int retryAfterSecs);
    void renameFinished(const QString &id, const QString &status, int attemptsLeft, int retryAfterSecs);
    void deleteFinished(const QString &id, const QString &status, int attemptsLeft, int retryAfterSecs);
    void verifyAdminFinished(const QString &adminId, const QString &status, int attemptsLeft, int retryAfterSecs);
    // retryAfterSecs 0: not locked out. A call that failed answers nothing.
    void adminLockout(const QString &adminId, int retryAfterSecs);
    void pinVerified(const QString &id, const QString &status, int attemptsLeft, int retryAfterSecs);
    // status: "ok", "not-allowed", "full", "failed"; `id` and `number` are set on "ok" ("" and 0 otherwise).
    void guestCreated(const QString &status, const QString &id, int number);
    // status: "ok", "unknown-profile", "failed".
    void guestRemoved(const QString &id, const QString &status);
};
