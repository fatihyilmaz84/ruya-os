#pragma once

#include "ProfilesBackend.h"

#include <QObject>
#include <QPointer>
#include <QQmlEngine>
#include <QSet>
#include <QVariantList>

#include <memory>

class DeviceSettings;
class Input;

// QML face of org.ruyaos.Profiles1. Backend: RUYA_SERVICES picks it (ServicesChoice.h).
class Profiles : public ProfilesAnswers
{
    Q_OBJECT
    QML_ELEMENT
    QML_SINGLETON

    // The kept profiles: {id, name, playerName, avatar, color, tint, picture, role, hasPin}. avatar and color
    // are the ids of the image's catalogue (avatar "" is the letter), tint is the colour to draw, "#rrggbb",
    // picture the avatar's picture as a URL, "" where the letter is drawn.
    Q_PROPERTY(QVariantList profiles READ profiles NOTIFY profilesChanged)
    // The live temporary guests (RUY-125), by number: {id, number}. Never in `profiles`; every one is drawn as
    // the grey person (04 section 5.19).
    Q_PROPERTY(QVariantList guests READ guests NOTIFY guestsChanged)
    // What a person can choose (04 section 5.19), in the order of the image's catalogue: the colours
    // {id, value, name} and the avatars {id, name, picture}. A name is spoken, in the UI language.
    Q_PROPERTY(QVariantList colors READ colors NOTIFY looksChanged)
    Q_PROPERTY(QVariantList avatars READ avatars NOTIFY looksChanged)
    Q_PROPERTY(QString activeProfile READ activeProfile NOTIFY activeProfileChanged)
    Q_PROPERTY(QVariantMap active READ active NOTIFY activeProfileChanged)
    // Who is signed in, as what: another text when the person changes or gets another role, never when only the list is told
    // again (activeProfileChanged comes with every list). What a person has begun with a PIN ends with it.
    Q_PROPERTY(QString person READ person NOTIFY personChanged)
    // The active seat keeps nothing and may change nothing: a temporary guest (not in `profiles`, so
    // `active` is empty), a guest-role profile, or nobody signed in.
    Q_PROPERTY(bool activeIsGuest READ activeIsGuest NOTIFY activeProfileChanged)
    Q_PROPERTY(bool available READ isAvailable NOTIFY availableChanged)
    Q_PROPERTY(bool mock READ isMock CONSTANT)

public:
    explicit Profiles(std::unique_ptr<ProfilesBackend> backend, QObject *parent = nullptr);
    ~Profiles() override;

    static Profiles *create(QQmlEngine *qmlEngine, QJSEngine *jsEngine);

    QVariantList profiles() const { return m_profiles; }
    QVariantList guests() const { return m_guests; }
    static QVariantList colors();
    static QVariantList avatars();
    QString activeProfile() const { return m_active; }
    QVariantMap active() const;
    QString person() const { return m_person; }
    bool activeIsGuest() const;
    bool isAvailable() const { return m_available; }
    bool isMock() const { return m_backend->isMock(); }

    // A profile's name by id; for a temporary guest "Guest" (number 1) or "Guest n", translated
    // (RUY-631; a binding on the name itself, like PlayerChip's, uses qsTr to follow a language
    // change); empty for an unknown id.
    Q_INVOKABLE QString nameOf(const QString &id) const;
    Q_INVOKABLE void refresh();
    Q_INVOKABLE void switchTo(const QString &id, const QString &pin = {});
    Q_INVOKABLE void lock();
    // Admin-gated create (contract: CreateProfile) and PIN change/removal (SetPin; newPin ""
    // removes). `profile` has the contract's keys: name and role, and as wanted player_name, avatar and
    // color (a colour and an avatar nobody has without them). Results arrive as createFinished (with the id returned
    // here, RUY-2128) / setPinFinished (with the id setPin returned).
    Q_INVOKABLE int createProfile(const QString &adminId, const QString &adminPin, const QVariantMap &profile,
                                  const QString &pin);
    Q_INVOKABLE int setPin(const QString &id, const QString &oldPin, const QString &newPin);
    // {avatar, color} for a new profile: at random, of those no kept profile has, else of all (CreateProfile's own
    // rule, so that the person sees it before the profile is made). With the mock the first ones, as its CreateProfile.
    Q_INVOKABLE QVariantMap freshLook() const;
    // Contract: UpdateProfile (the active profile for itself, an active admin for every kept profile; no
    // PIN; `changes` has the contract's keys: name, player_name, avatar, color) and DeleteProfile (admin
    // only). Results arrive as updateFinished / deleteFinished, each with the id its call returned.
    Q_INVOKABLE int updateProfile(const QString &id, const QVariantMap &changes);
    Q_INVOKABLE int deleteProfile(const QString &adminId, const QString &adminPin, const QString &id);
    // Contract: VerifyAdmin. For actions of other services behind an admin PIN (a system
    // rollback). The result arrives as verifyAdminFinished, with the id returned here (RUY-2376).
    Q_INVOKABLE int verifyAdmin(const QString &adminId, const QString &adminPin);
    // VerifyAdmin without a PIN: is this admin locked out? No try; the answer is adminLockout, never verifyAdminFinished.
    Q_INVOKABLE void askAdminLockout(const QString &adminId);
    // Contract: VerifyPin. Checks a profile's PIN for a player who joins; the active profile
    // stays. The result arrives as pinVerified, with the id returned here (RUY-2376).
    Q_INVOKABLE int verifyPin(const QString &id, const QString &pin = {});
    // Contract: CreateGuest / RemoveGuest. A temporary guest for the signed-in session; the
    // results arrive as guestCreated / guestRemoved, the list as `guests`.
    Q_INVOKABLE void createGuest();
    Q_INVOKABLE void removeGuest(const QString &id);
    // Tests only, and only with the mock backend (otherwise a no-op that returns false):
    // "seeded" (the three default profiles) or "empty" (first boot).
    Q_INVOKABLE bool resetMockForTests(const QString &state);
    // A list request whose reply (a snapshot of now) arrives after ms, and how many replies are
    // still due. No-ops with the D-Bus backend.
    Q_INVOKABLE void mockRefreshDelayed(int ms);
    Q_INVOKABLE int mockPendingReplies() const;
    // The service is (not) there, as availableChanged says it (the "Who's playing?" waiting text,
    // RUY-122). A no-op with the D-Bus backend.
    Q_INVOKABLE void mockSetAvailable(bool available);
    // Tests only (mock): the profile has another role now, as an admin elsewhere could make it.
    Q_INVOKABLE void mockSetRole(const QString &id, const QString &role);
    // Tests only (mock): the profile has another name now, whoever is signed in.
    Q_INVOKABLE void mockSetName(const QString &id, const QString &name);
    // Tests only (mock): the profile's record holds this avatar id, one the shell does not know too.
    Q_INVOKABLE void mockSetAvatar(const QString &id, const QString &avatar);
    // Tests only (mock): while held, the answers to verifyAdmin, verifyPin, createProfile, setPin, updateProfile and
    // deleteProfile wait;
    // mockAnswerTry(id) gives one.
    Q_INVOKABLE void mockHoldTries(bool hold);
    Q_INVOKABLE void mockAnswerTry(int tryId);
    // Tests only (mock): the next `times` CreateGuest, RemoveGuest, CreateProfile or UpdateProfile calls (`method`
    // "createGuest" / "removeGuest" / "createProfile", RUY-1347; "updateProfile", RUY-2360) answer `status` and change nothing; "listGuests": the next `times` ListGuests
    // fail (no guestsListed, as over D-Bus).
    Q_INVOKABLE void mockFailGuests(const QString &method, const QString &status, int times);

signals:
    void profilesChanged();
    void guestsChanged();
    void looksChanged();             // the UI language changed their names
    void activeProfileChanged();
    void personChanged();            // after activeProfileChanged
    void availableChanged();

private:
    void announceActive();
    // RUY-468 (06 §7 "Storage"): a console profile that goes takes its controller profiles in
    // ruya-inputd with it: after DeleteProfile answers "ok", for every guest that leaves `guests`,
    // and at start for every id Input1 still stores that is neither a profile nor a live guest, once
    // both lists have answered "ok" (never on a partial view). Its performance overlay switch, the one
    // setting DeviceSettings keeps per profile, goes at the same moments (ADR-062).
    Input *input() const;
    DeviceSettings *settings() const;
    void forget(const QString &id);
    void sweepOverlays();
    void sweepWhenListed();
    void finishSweep(const QString &status, const QStringList &stored);
    QSet<QString> listedIds() const;
    enum class Sweep { Waiting, Asked, Done };

    std::unique_ptr<ProfilesBackend> m_backend;
    QVariantList m_profiles;
    QVariantList m_guests;
    QString m_active;
    QString m_person;
    bool m_available = false;
    int m_lastRequest = 0;           // the id of the latest call that has one (the PIN checks and the four profile changes)
    QPointer<QQmlEngine> m_engine;   // where Input and DeviceSettings are found (set by create())
    bool m_profilesListed = false;   // ListProfiles answered "ok" once
    bool m_guestsListed = false;     // ListGuests answered "ok" once
    Sweep m_sweep = Sweep::Waiting;
    QSet<QString> m_sweepKeep;       // every id listed since the sweep asked Input1
};
