#pragma once

#include "RequestSequence.h"

#include <QList>
#include <QObject>
#include <QString>

struct ProfileInfo
{
    QString id;
    QString name;
    QString avatar; // "#rrggbb"
    QString role;   // "admin" | "standard" | "guest"
    bool hasPin = false;
};

// A temporary guest (ListGuests): no name, the shell writes "Guest" / "Guest %1" from number.
struct GuestInfo
{
    QString id;
    QString avatar; // "#rrggbb"
    int number = 0; // 1, 2 or 3
};

// Transport behind the Profiles QML singleton: the real org.ruyaos.Profiles1 service over
// D-Bus, or an in-memory mock for development hosts and tests. All results arrive
// asynchronously through signals, so QML code behaves the same with either.
class ProfilesBackend : public QObject
{
    Q_OBJECT

public:
    using QObject::QObject;

    virtual bool isMock() const = 0;
    virtual void refresh() = 0;
    virtual void switchTo(const QString &id, const QString &pin) = 0;
    virtual void lock() = 0;
    // Mirror CreateProfile / SetPin of the contract (status strings: see the XML).
    virtual void createProfile(const QString &adminId, const QString &adminPin, const QString &name,
                               const QString &role, const QString &pin) = 0;
    virtual void setPin(const QString &id, const QString &oldPin, const QString &newPin) = 0;
    // Mirror RenameProfile / DeleteProfile of the contract.
    virtual void renameProfile(const QString &actorId, const QString &actorPin, const QString &id,
                               const QString &name) = 0;
    virtual void deleteProfile(const QString &adminId, const QString &adminPin, const QString &id) = 0;
    // Mirrors VerifyAdmin: checks the admin's PIN and changes nothing.
    virtual void verifyAdmin(const QString &adminId, const QString &adminPin) = 0;
    // VerifyAdmin without a PIN: is this admin locked out? No try. The answer is adminLockout, never verifyAdminFinished,
    // so nobody can take it for the result of a PIN.
    virtual void askAdminLockout(const QString &adminId) = 0;
    // Mirror VerifyPin (a profile's PIN, no sign-in), CreateGuest and RemoveGuest (RUY-125).
    virtual void verifyPin(const QString &id, const QString &pin) = 0;
    virtual void createGuest() = 0;
    virtual void removeGuest(const QString &id) = 0;

signals:
    void listed(const QList<ProfileInfo> &profiles);
    void activeChanged(const QString &id);
    void switchFinished(const QString &id, const QString &status, int attemptsLeft, int retryAfterSecs);
    // `id` is the new profile's id on "ok". attemptsLeft / retryAfterSecs come from the reply
    // and matter for "wrong-pin" / "locked-out" (0 otherwise), like switchFinished.
    void createFinished(const QString &status, const QString &id, int attemptsLeft, int retryAfterSecs);
    void setPinFinished(const QString &id, const QString &status, int attemptsLeft, int retryAfterSecs);
    // `id` is the profile that was renamed / deleted; the rest is shaped like setPinFinished.
    void renameFinished(const QString &id, const QString &status, int attemptsLeft, int retryAfterSecs);
    void deleteFinished(const QString &id, const QString &status, int attemptsLeft, int retryAfterSecs);
    void verifyAdminFinished(const QString &adminId, const QString &status, int attemptsLeft, int retryAfterSecs);
    // retryAfterSecs 0: not locked out. A call that failed answers nothing.
    void adminLockout(const QString &adminId, int retryAfterSecs);
    void pinVerified(const QString &id, const QString &status, int attemptsLeft, int retryAfterSecs);
    // `id` and `number` are set on "ok" ("" and 0 otherwise).
    void guestCreated(const QString &status, const QString &id, int number);
    void guestRemoved(const QString &id, const QString &status);
    // The live temporary guests (ListGuests), by number.
    void guestsListed(const QList<GuestInfo> &guests);
    void availabilityChanged(bool available);

protected:
    // Replies can arrive out of order (and a ProfilesChanged can cross a reply): number each list
    // request when it is sent; only the newest outcome so far is reported (RequestSequence.h,
    // T-181, T-191). The availability follows the same outcome as the list.
    quint64 beginListRequest() { return m_listSeq.begin(); }
    // True when this outcome is the newest so far (a failure counts, so an older success that
    // arrives after a newer failure is dropped).
    bool acceptList(quint64 request) { return m_listSeq.accept(request); }
    void deliverList(quint64 request, const QList<ProfileInfo> &profiles)
    {
        if (acceptList(request))
            emit listed(profiles);
    }
    // The guest list is a model of its own: its own sequence.
    quint64 beginGuestsRequest() { return m_guestsSeq.begin(); }
    bool acceptGuests(quint64 request) { return m_guestsSeq.accept(request); }

private:
    RequestSequence m_listSeq;
    RequestSequence m_guestsSeq;
};
