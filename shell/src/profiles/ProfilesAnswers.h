#pragma once

#include <QObject>
#include <QString>

// The answers to what the shell asks of org.ruyaos.Profiles1, declared once for the backend that gives them
// (ProfilesBackend) and the singleton that hands them to QML (Profiles). `status`: see api/dbus/org.ruyaos.Profiles1.xml.
// attemptsLeft and retryAfterSecs go with "wrong-pin" and "locked-out" (0 otherwise).
// `tryId` (verifyAdminFinished, pinVerified) is what Profiles.verifyAdmin / verifyPin returned for the PIN this answers
// (RUY-2376): a caller takes only its own. It is never 0 and never beside a PIN in a log.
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
    // No PIN is asked, so nothing about tries.
    void updateFinished(const QString &id, const QString &status);
    void deleteFinished(const QString &id, const QString &status, int attemptsLeft, int retryAfterSecs);
    void verifyAdminFinished(const QString &adminId, const QString &status, int attemptsLeft, int retryAfterSecs,
                             int tryId);
    // retryAfterSecs 0: not locked out. A call that failed answers nothing.
    void adminLockout(const QString &adminId, int retryAfterSecs);
    void pinVerified(const QString &id, const QString &status, int attemptsLeft, int retryAfterSecs, int tryId);
    // status: "ok", "not-allowed", "full", "failed"; `id` and `number` are set on "ok" ("" and 0 otherwise).
    void guestCreated(const QString &status, const QString &id, int number);
    // status: "ok", "unknown-profile", "failed".
    void guestRemoved(const QString &id, const QString &status);
};
