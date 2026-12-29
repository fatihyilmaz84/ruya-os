#pragma once

#include "ProfilesBackend.h"

#include <QDeadlineTimer>
#include <QHash>

#include <functional>

// In-memory stand-in for ruya-profiles. Mirrors the rules of services/ruya-profiles
// (service.rs, lockout.rs): PIN format, name and role validation, the admin check for
// CreateProfile, who may UpdateProfile and with what (its avatars: "robot" and "rocket"), PIN rules for SetPin, and one lockout counter shared by every PIN check
// (5 free attempts, then 30 s doubling up to an hour). It is not the security
// implementation. Seeded profiles: p1 "Player One" (admin, PIN 1234), p2 "Ada" (no PIN),
// p3 "Sam" (role guest, no PIN). Temporary guests (RUY-125) follow the service too: only while a profile is signed
// in, at most 3, numbered lowest free, never in the profile list, wiped on lock() and on a
// switch to another profile. There are no Unix users, so no uids.
class MockProfilesBackend final : public ProfilesBackend
{
    Q_OBJECT

public:
    explicit MockProfilesBackend(QObject *parent = nullptr);

    bool isMock() const override { return true; }
    void refresh() override;
    // Tests only: ask for the list, but deliver the reply (a snapshot of now) after ms.
    void refreshDelayed(int ms);
    int pendingReplies() const { return m_pending; }
    void switchTo(const QString &id, const QString &pin) override;
    void lock() override;
    void createProfile(int requestId, const QString &adminId, const QString &adminPin, const QVariantMap &profile,
                       const QString &pin) override;
    void setPin(int requestId, const QString &id, const QString &oldPin, const QString &newPin) override;
    void updateProfile(int requestId, const QString &id, const QVariantMap &changes) override;
    void deleteProfile(int requestId, const QString &adminId, const QString &adminPin, const QString &id) override;
    void verifyAdmin(int tryId, const QString &adminId, const QString &adminPin) override;
    void askAdminLockout(const QString &adminId) override;
    void verifyPin(int tryId, const QString &id, const QString &pin) override;
    void createGuest() override;
    void removeGuest(const QString &id) override;

    // Tests: back to the seeded profiles, or to an empty store (first boot); clears
    // lockouts and the active profile.
    void resetForTests(bool empty);
    // Tests: the profile has another role, and the list is told again.
    void setRole(const QString &id, const QString &role);
    // Tests: the profile has another name (no rule is asked), and the list is told again.
    void setName(const QString &id, const QString &name);
    void setAvatar(const QString &id, const QString &avatar); // unchecked: an id the catalogue lacks too
    // Tests: while held, the answers to PIN tries, CreateProfile and UpdateProfile wait; answerHeldTry gives one of them,
    // in any order.
    void setHoldTries(bool hold) { m_holdTries = hold; }
    void answerHeldTry(int tryId);
    // Tests: the next `times` calls of "createGuest", "removeGuest" or "createProfile" (RUY-1347)
    // answer `status` and change nothing;
    // "listGuests": the next `times` guest lists of a refresh fail (no guestsListed; RUY-468).
    void failGuestCalls(const QString &method, const QString &status, int times);

private:
    struct Entry
    {
        ProfileInfo info;
        QString pin;
        int failures = 0;
        QDeadlineTimer lockedUntil{QDeadlineTimer::Forever};
    };

    struct Outcome
    {
        QString status;
        int attemptsLeft = 0;
        int retryAfterSecs = 0;
    };

    void seed();
    // The answer to a call that has an id: in a later turn, or kept while the tries are held.
    void answerTry(int tryId, std::function<void()> answer);
    void refreshAfter(int ms);
    Entry *find(const QString &id);
    // What CreateProfile and UpdateProfile set (service.rs::Choices): `fields` over `info`, or false.
    static bool applyChoices(const QVariantMap &fields, ProfileInfo &info);
    // Another kept profile than `id` has this name, whatever the case.
    bool nameTaken(const QString &name, const QString &id) const;
    // The single place PINs are checked; every failure counts towards lockout.
    Outcome authenticate(const QString &id, const QString &pin);
    void publishList();
    // After the answer to a call, as over D-Bus: the shell lists again when it hears ProfilesChanged.
    void publishListLater();
    void publishGuests();
    bool isGuest(const QString &id) const;
    // Session end (lock, a switch to another profile): every temporary guest goes.
    void wipeGuests();
    void finish(const QString &id, const QString &status, int attemptsLeft = 0, int retryAfterSecs = 0);

    QList<Entry> m_entries;
    QList<GuestInfo> m_guests; // temporary guests, never in m_entries
    QString m_active;
    QString m_guestFailMethod;
    QString m_guestFailStatus;
    int m_guestFailTimes = 0;
    bool guestCallFails(const QString &method);
    int m_nextId = 1; // ids are never reused
    int m_pending = 0; // list replies not delivered yet
    bool m_holdTries = false;
    QHash<int, std::function<void()>> m_heldTries;
};
