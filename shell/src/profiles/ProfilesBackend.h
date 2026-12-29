#pragma once

#include "ProfilesAnswers.h"
#include "RequestSequence.h"

#include <QList>
#include <QObject>
#include <QString>
#include <QVariantMap>

struct ProfileInfo
{
    QString id;
    QString name;       // on this console
    QString playerName; // what games may see, "" for none
    QString avatar;     // an avatar's id, "" for the letter
    QString color;      // a colour's id (ProfileColors.h)
    QString role;       // "admin" | "standard" | "guest"
    bool hasPin = false;
};

// A temporary guest (ListGuests): no name, the shell writes "Guest" / "Guest %1" from number.
struct GuestInfo
{
    QString id;
    QString avatar; // its colour, "#rrggbb"
    int number = 0; // 1, 2 or 3
};

// Transport behind the Profiles QML singleton: the real org.ruyaos.Profiles1 service over
// D-Bus, or an in-memory mock for development hosts and tests. All results arrive
// asynchronously through signals, so QML code behaves the same with either.
class ProfilesBackend : public ProfilesAnswers
{
    Q_OBJECT

public:
    using ProfilesAnswers::ProfilesAnswers;

    virtual bool isMock() const = 0;
    virtual void refresh() = 0;
    virtual void switchTo(const QString &id, const QString &pin) = 0;
    virtual void lock() = 0;
    // Mirror CreateProfile / SetPin of the contract (status strings: see the XML). `profile` has the
    // contract's keys: name, role, player_name, avatar, color. The answers of these four calls, createProfile to
    // deleteProfile, carry
    // `requestId` and never come inside the call (the caller does not have the id yet).
    virtual void createProfile(int requestId, const QString &adminId, const QString &adminPin, const QVariantMap &profile,
                               const QString &pin) = 0;
    virtual void setPin(int requestId, const QString &id, const QString &oldPin, const QString &newPin) = 0;
    // Mirror UpdateProfile / DeleteProfile of the contract. `changes` has the contract's keys: name,
    // player_name, avatar, color.
    virtual void updateProfile(int requestId, const QString &id, const QVariantMap &changes) = 0;
    virtual void deleteProfile(int requestId, const QString &adminId, const QString &adminPin, const QString &id) = 0;
    // Mirrors VerifyAdmin: checks the admin's PIN and changes nothing. The answer carries `tryId` and never comes
    // inside this call (the caller does not have the id yet). The same for verifyPin.
    virtual void verifyAdmin(int tryId, const QString &adminId, const QString &adminPin) = 0;
    // VerifyAdmin without a PIN: is this admin locked out? No try. The answer is adminLockout, never verifyAdminFinished,
    // so nobody can take it for the result of a PIN.
    virtual void askAdminLockout(const QString &adminId) = 0;
    // Mirror VerifyPin (a profile's PIN, no sign-in), CreateGuest and RemoveGuest (RUY-125).
    virtual void verifyPin(int tryId, const QString &id, const QString &pin) = 0;
    virtual void createGuest() = 0;
    virtual void removeGuest(const QString &id) = 0;

signals:
    void listed(const QList<ProfileInfo> &profiles);
    void activeChanged(const QString &id);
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
