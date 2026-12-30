#include "MockProfilesBackend.h"

#include "ProfileRecords.h"

#include "ProfileAvatars.h"
#include "ProfileColors.h"

#include <QChar>
#include <QTimer>

#include <algorithm>

namespace {
constexpr int FreeAttempts = 5;
constexpr int FirstLockoutSecs = 30;
constexpr int MaxLockoutSecs = 3600;
constexpr int MaxNameChars = 32;
constexpr int MaxPlayerNameChars = 16;
constexpr int MaxGuests = 3; // service.rs MAX_GUESTS

// 4-6 ASCII digits (pin.rs::is_valid).
bool isValidPin(const QString &pin)
{
    if (pin.size() < 4 || pin.size() > 6)
        return false;
    return std::all_of(pin.cbegin(), pin.cend(), [](QChar c) { return c >= QLatin1Char('0') && c <= QLatin1Char('9'); });
}

// The joiners and the variation selectors, which shape what stands next to them (service.rs::is_joiner).
bool isJoiner(uint c)
{
    return c == 0x200c || c == 0x200d || c == 0xfe0e || c == 0xfe0f;
}

// A character without a picture (ruya-ids chars.rs: INVISIBLE, the blanks that are no space, and the variation
// selectors but the two of an emoji).
bool showsNothing(uint c)
{
    static constexpr uint ranges[][2] = {
        {0x00ad, 0x00ad}, {0x034f, 0x034f}, {0x115f, 0x1160}, {0x17b4, 0x17b5}, {0x180b, 0x180f}, {0x200b, 0x200b},
        {0x2060, 0x2065}, {0x206a, 0x206f}, {0x2800, 0x2800}, {0x3164, 0x3164}, {0xfe00, 0xfe0d}, {0xfeff, 0xfeff},
        {0xffa0, 0xffa0}, {0xfff0, 0xfffc}, {0x13430, 0x1343f}, {0x13441, 0x13442}, {0x1bca0, 0x1bca3},
        {0x1d159, 0x1d159}, {0x1d173, 0x1d17a}, {0xe0000, 0xe0fff}};
    return std::any_of(std::begin(ranges), std::end(ranges), [c](const uint (&r)[2]) { return c >= r[0] && c <= r[1]; });
}

// A trimmed name of min to max characters: no control character, none that sets a direction or shows nothing, no
// line or paragraph separator, no private use one, and not only blanks, marks and joiners (service.rs::person_name).
bool isValidName(const QString &trimmed, int min, int max)
{
    const QList<uint> chars = trimmed.toUcs4();
    if (chars.size() < min || chars.size() > max)
        return false;
    if (!chars.isEmpty()
        && std::all_of(chars.cbegin(), chars.cend(),
                       [](uint c) { return QChar::isSpace(c) || QChar::isMark(c) || isJoiner(c); }))
        return false;
    return std::none_of(chars.cbegin(), chars.cend(), [](uint c) {
        return QChar::category(c) == QChar::Other_Control || QChar::category(c) == QChar::Other_PrivateUse
                || QChar::isNonCharacter(c) || (c >= 0x202a && c <= 0x202e) || (c >= 0x2066 && c <= 0x2069)
                || c == 0x2028 || c == 0x2029 || c == 0x200e || c == 0x200f || c == 0x061c || showsNothing(c);
    });
}

// What two names that differ in case only have in common; the dotted and the dotless i are one letter
// (service.rs::caseless).
QString caseless(const QString &name)
{
    QString seen = name;
    seen.removeIf([](QChar c) { return isJoiner(c.unicode()); });
    return seen.trimmed().toUpper().replace(QChar(0x0130), QLatin1Char('I')).toLower();
}

// The first of `all` nobody has, else the first: the service takes one at random, and a mock that did would
// change every picture of a test.
QString firstFree(const QStringList &all, const QStringList &used)
{
    const auto free = std::find_if(all.cbegin(), all.cend(), [&](const QString &id) { return !used.contains(id); });
    return free == all.cend() ? all.constFirst() : *free;
}

QStringList avatarIds()
{
    QStringList ids;
    for (const ruya::ProfileAvatar &a : ruya::ProfileAvatars)
        ids.append(QLatin1String(a.id));
    return ids;
}

QStringList colorIds()
{
    QStringList ids;
    for (const ruya::ProfileColor &c : ruya::ProfileColors)
        ids.append(QLatin1String(c.id));
    return ids;
}

// 5th failure -> 30 s, 6th -> 60 s, 7th -> 120 s ... capped at an hour (lockout.rs).
int lockoutSecsFor(int failures)
{
    const int doublings = std::min(failures - FreeAttempts, 16);
    return int(std::min<qint64>(qint64(FirstLockoutSecs) << doublings, MaxLockoutSecs));
}
} // namespace

MockProfilesBackend::MockProfilesBackend(QObject *parent)
    : ProfilesBackend(parent)
{
    // RUYA_MOCK_PROFILES=empty starts in the first-boot state (shows the setup wizard).
    if (qEnvironmentVariable("RUYA_MOCK_PROFILES") == QLatin1String("empty"))
        m_nextId = 1;
    else
        seed();
}

void MockProfilesBackend::seed()
{
    const auto person = [](const char *id, const char *name, const char *color, const char *role, const char *pin) {
        Entry e;
        e.info.id = QLatin1String(id);
        e.info.name = QLatin1String(name);
        e.info.color = QLatin1String(color);
        e.info.role = QLatin1String(role);
        e.pin = QLatin1String(pin);
        e.info.hasPin = !e.pin.isEmpty();
        return e;
    };
    m_entries = {
        person("p1", "Player One", "blue", "admin", "1234"),
        person("p2", "Ada", "red", "standard", ""),
        person("p3", "Sam", "teal", "guest", ""),
    };
    m_nextId = 4;
}

MockProfilesBackend::Entry *MockProfilesBackend::find(const QString &id)
{
    auto it = std::find_if(m_entries.begin(), m_entries.end(), [&](const Entry &e) { return e.info.id == id; });
    return it == m_entries.end() ? nullptr : &*it;
}

bool MockProfilesBackend::applyChoices(const QVariantMap &fields, ProfileInfo &info)
{
    for (auto it = fields.cbegin(); it != fields.cend(); ++it) {
        const QString &key = it.key();
        const QString value = it.value().toString();
        if (it.value().typeId() != QMetaType::QString)
            return false;
        if (key == QLatin1String("name") && isValidName(value.trimmed(), 1, MaxNameChars))
            info.name = value.trimmed();
        else if (key == QLatin1String("player_name") && isValidName(value.trimmed(), 0, MaxPlayerNameChars))
            info.playerName = value.trimmed();
        else if (key == QLatin1String("avatar") && (value.isEmpty() || avatarIds().contains(value)))
            info.avatar = value;
        else if (key == QLatin1String("color") && ruya::isProfileColor(value))
            info.color = value;
        else
            return false;
    }
    return true;
}

bool MockProfilesBackend::nameTaken(const QString &name, const QString &id) const
{
    const QString wanted = caseless(name);
    return std::any_of(m_entries.cbegin(), m_entries.cend(),
                       [&](const Entry &e) { return e.info.id != id && caseless(e.info.name) == wanted; });
}

void MockProfilesBackend::refresh()
{
    refreshAfter(0);
}

void MockProfilesBackend::refreshDelayed(int ms)
{
    refreshAfter(ms);
}

void MockProfilesBackend::refreshAfter(int ms)
{
    const quint64 request = beginListRequest();
    QList<ProfileInfo> list;
    for (const Entry &e : std::as_const(m_entries))
        list.append(e.info);
    ++m_pending;
    QTimer::singleShot(ms, this, [this, request, list] {
        --m_pending;
        if (!acceptList(request))
            return;
        emit availabilityChanged(true);
        emit listed(list);
        emit activeChanged(m_active);
        if (guestCallFails(QStringLiteral("listGuests")))
            acceptGuests(beginGuestsRequest()); // a failed ListGuests: an outcome, no list (as over D-Bus)
        else
            publishGuests();
    });
}

bool MockProfilesBackend::isGuest(const QString &id) const
{
    return std::any_of(m_guests.cbegin(), m_guests.cend(), [&](const GuestInfo &g) { return g.id == id; });
}

void MockProfilesBackend::publishGuests()
{
    QList<GuestInfo> list = m_guests;
    std::sort(list.begin(), list.end(), [](const GuestInfo &a, const GuestInfo &b) { return a.number < b.number; });
    // ProfilesChanged, then the shell's ListGuests: the newest list so far.
    if (acceptGuests(beginGuestsRequest()))
        emit guestsListed(list);
}

void MockProfilesBackend::wipeGuests()
{
    if (m_guests.isEmpty())
        return;
    m_guests.clear();
    publishGuests();
}

void MockProfilesBackend::publishList()
{
    QList<ProfileInfo> list;
    for (const Entry &e : std::as_const(m_entries))
        list.append(e.info);
    // The service says ProfilesChanged and the shell lists again: the newest list so far.
    deliverList(beginListRequest(), list);
}

void MockProfilesBackend::publishListLater()
{
    QTimer::singleShot(0, this, &MockProfilesBackend::publishList);
}

void MockProfilesBackend::resetForTests(bool empty)
{
    m_guestFailTimes = 0;
    m_holdTries = false;
    m_heldTries.clear();
    if (empty) {
        m_entries.clear();
        m_nextId = 1;
    } else {
        seed();
    }
    m_active.clear();
    m_guests.clear();
    QTimer::singleShot(0, this, [this] {
        emit activeChanged(m_active);
        publishList();
        publishGuests();
    });
}

MockProfilesBackend::Outcome MockProfilesBackend::authenticate(const QString &id, const QString &pin)
{
    Entry *e = find(id);
    if (!e)
        return {QStringLiteral("unknown-profile")};
    if (e->pin.isEmpty())
        return {QStringLiteral("ok")};
    if (!e->lockedUntil.isForever() && !e->lockedUntil.hasExpired()) {
        const int secs = int((e->lockedUntil.remainingTime() + 999) / 1000);
        return {QStringLiteral("locked-out"), 0, secs};
    }
    if (pin.isEmpty())
        return {QStringLiteral("pin-required"), std::max(0, FreeAttempts - e->failures), 0};
    if (pin == e->pin) {
        e->failures = 0;
        e->lockedUntil = QDeadlineTimer(QDeadlineTimer::Forever);
        return {QStringLiteral("ok")};
    }
    if (++e->failures >= FreeAttempts) {
        const int secs = lockoutSecsFor(e->failures);
        e->lockedUntil = QDeadlineTimer(qint64(secs) * 1000);
        return {QStringLiteral("locked-out"), 0, secs};
    }
    return {QStringLiteral("wrong-pin"), FreeAttempts - e->failures, 0};
}

void MockProfilesBackend::finish(const QString &id, const QString &status, int attemptsLeft, int retryAfterSecs)
{
    QTimer::singleShot(0, this, [this, id, status, attemptsLeft, retryAfterSecs] {
        if (status == QLatin1String("ok") && m_active != id) {
            wipeGuests(); // a switch to another profile ends the session
            m_active = id;
            emit activeChanged(m_active);
        }
        emit switchFinished(id, status, attemptsLeft, retryAfterSecs);
    });
}

void MockProfilesBackend::switchTo(const QString &id, const QString &pin)
{
    if (isGuest(id))
        return finish(id, QStringLiteral("not-allowed")); // a guest only joins
    const Outcome o = authenticate(id, pin);
    finish(id, o.status, o.attemptsLeft, o.retryAfterSecs);
}

void MockProfilesBackend::lock()
{
    QTimer::singleShot(0, this, [this] {
        if (!m_active.isEmpty()) {
            m_active.clear();
            emit activeChanged(m_active);
        }
        wipeGuests();
    });
}

void MockProfilesBackend::createProfile(int requestId, const QString &adminId, const QString &adminPin,
                                        const QVariantMap &profile, const QString &pin)
{
    auto reply = [this, requestId](const QString &status, const QString &id = {}, int attemptsLeft = 0,
                                   int retryAfterSecs = 0) {
        answerTry(requestId, [this, requestId, status, id, attemptsLeft, retryAfterSecs] {
            emit createFinished(status, id, attemptsLeft, retryAfterSecs, requestId);
            if (status == QLatin1String("ok"))
                publishListLater();
        });
    };

    // Tests: a service that could not make the Unix user (RUY-1347); nothing changes.
    if (guestCallFails(QStringLiteral("createProfile")))
        return reply(m_guestFailStatus);
    const bool firstBoot = m_entries.isEmpty();
    QVariantMap fields = profile;
    const QString role = fields.take(QStringLiteral("role")).toString();
    if (!isValidRole(role))
        return reply(QStringLiteral("invalid"));
    // RUY-716: no new kept guests (temporary guests come from "Who's playing?"). Before the name
    // check, in the service's order (RUY-728): a blank name with role guest is not-allowed.
    if (role == QLatin1String("guest"))
        return reply(QStringLiteral("not-allowed"));
    Entry created;
    created.info.role = role;
    if (!applyChoices(fields, created.info) || created.info.name.isEmpty())
        return reply(QStringLiteral("invalid"));
    // Admins must have a PIN; others may.
    bool pinOk = false;
    if (role == QLatin1String("admin"))
        pinOk = isValidPin(pin);
    else
        pinOk = pin.isEmpty() || isValidPin(pin);
    if (!pinOk)
        return reply(QStringLiteral("invalid"));

    if (firstBoot) {
        if (role != QLatin1String("admin"))
            return reply(QStringLiteral("not-allowed"));
    } else {
        const Entry *admin = find(adminId);
        if (!admin || admin->info.role != QLatin1String("admin"))
            return reply(QStringLiteral("not-allowed"));
        const Outcome auth = authenticate(adminId, adminPin);
        if (auth.status != QLatin1String("ok"))
            return reply(auth.status, {}, auth.attemptsLeft, auth.retryAfterSecs);
    }

    if (nameTaken(created.info.name, QString()))
        return reply(QStringLiteral("name-taken"));

    QStringList avatars;
    QStringList colors;
    for (const Entry &e : std::as_const(m_entries)) {
        avatars.append(e.info.avatar);
        colors.append(e.info.color);
    }
    if (!fields.contains(QStringLiteral("avatar")))
        created.info.avatar = firstFree(avatarIds(), avatars);
    if (!fields.contains(QStringLiteral("color")))
        created.info.color = firstFree(colorIds(), colors);
    created.info.id = QStringLiteral("p%1").arg(m_nextId++);
    created.info.hasPin = !pin.isEmpty();
    created.pin = pin;
    m_entries.append(created);
    reply(QStringLiteral("ok"), created.info.id);
}

void MockProfilesBackend::setPin(int requestId, const QString &id, const QString &oldPin, const QString &newPin)
{
    auto reply = [this, requestId, id](const QString &status, int attemptsLeft = 0, int retryAfterSecs = 0) {
        answerTry(requestId, [this, requestId, id, status, attemptsLeft, retryAfterSecs] {
            if (status == QLatin1String("ok"))
                publishList();
            emit setPinFinished(id, status, attemptsLeft, retryAfterSecs, requestId);
        });
    };

    if (isGuest(id))
        return reply(QStringLiteral("not-allowed"));
    Entry *e = find(id);
    if (!e)
        return reply(QStringLiteral("unknown-profile"));
    bool allowed = false;
    if (e->info.role == QLatin1String("admin"))
        allowed = isValidPin(newPin);
    else if (e->info.role == QLatin1String("guest"))
        allowed = false;
    else
        allowed = newPin.isEmpty() || isValidPin(newPin);
    if (!allowed)
        return reply(QStringLiteral("invalid"));
    const Outcome auth = authenticate(id, oldPin);
    if (auth.status != QLatin1String("ok"))
        return reply(auth.status, auth.attemptsLeft, auth.retryAfterSecs);
    e->pin = newPin;
    e->info.hasPin = !newPin.isEmpty();
    reply(QStringLiteral("ok"));
}

void MockProfilesBackend::setRole(const QString &id, const QString &role)
{
    if (Entry *entry = find(id)) {
        entry->info.role = role;
        publishList();
    }
}

void MockProfilesBackend::setName(const QString &id, const QString &name)
{
    if (Entry *entry = find(id)) {
        entry->info.name = name;
        publishList();
    }
}

void MockProfilesBackend::setAvatar(const QString &id, const QString &avatar)
{
    if (Entry *entry = find(id)) {
        entry->info.avatar = avatar;
        publishList();
    }
}

void MockProfilesBackend::updateProfile(int requestId, const QString &id, const QVariantMap &changes)
{
    auto reply = [this, requestId, id](const QString &status) {
        answerTry(requestId, [this, requestId, id, status] {
            emit updateFinished(id, status, requestId);
            if (status == QLatin1String("ok"))
                publishListLater();
        });
    };

    // Tests: a service that could not write the change; nothing changes.
    if (guestCallFails(QStringLiteral("updateProfile")))
        return reply(m_guestFailStatus);
    // The active profile asks, whoever calls (service.rs::update_profile).
    const Entry *actor = find(m_active);
    const bool admin = actor && actor->info.role == QLatin1String("admin");
    const bool itself = actor && actor->info.role == QLatin1String("standard") && m_active == id;
    if (isGuest(id) || !(admin || itself))
        return reply(QStringLiteral("not-allowed"));
    Entry *target = find(id);
    if (!target)
        return reply(QStringLiteral("unknown-profile"));
    ProfileInfo changed = target->info;
    if (changes.isEmpty() || !applyChoices(changes, changed))
        return reply(QStringLiteral("invalid"));
    if (changes.contains(QStringLiteral("name")) && nameTaken(changed.name, id))
        return reply(QStringLiteral("name-taken"));
    target->info = changed;
    reply(QStringLiteral("ok"));
}

void MockProfilesBackend::deleteProfile(int requestId, const QString &adminId, const QString &adminPin, const QString &id)
{
    auto reply = [this, requestId, id](const QString &status, int attemptsLeft = 0, int retryAfterSecs = 0) {
        answerTry(requestId, [this, requestId, id, status, attemptsLeft, retryAfterSecs] {
            if (status == QLatin1String("ok"))
                publishList();
            emit deleteFinished(id, status, attemptsLeft, retryAfterSecs, requestId);
        });
    };

    if (isGuest(id))
        return reply(QStringLiteral("not-allowed"));
    const Entry *target = find(id);
    if (!target)
        return reply(QStringLiteral("unknown-profile"));
    const Entry *admin = find(adminId);
    if (!admin || admin->info.role != QLatin1String("admin"))
        return reply(QStringLiteral("not-allowed"));
    const Outcome auth = authenticate(adminId, adminPin);
    if (auth.status != QLatin1String("ok"))
        return reply(auth.status, auth.attemptsLeft, auth.retryAfterSecs);
    const auto admins = std::count_if(m_entries.cbegin(), m_entries.cend(),
                                      [](const Entry &e) { return e.info.role == QLatin1String("admin"); });
    if (m_active == id || (target->info.role == QLatin1String("admin") && admins <= 1))
        return reply(QStringLiteral("not-allowed"));
    m_entries.removeIf([&](const Entry &e) { return e.info.id == id; });
    reply(QStringLiteral("ok"));
}

void MockProfilesBackend::verifyAdmin(int tryId, const QString &adminId, const QString &adminPin)
{
    auto reply = [this, tryId, adminId](const QString &status, int attemptsLeft = 0, int retryAfterSecs = 0) {
        answerTry(tryId, [this, tryId, adminId, status, attemptsLeft, retryAfterSecs] {
            emit verifyAdminFinished(adminId, status, attemptsLeft, retryAfterSecs, tryId);
        });
    };
    // An admin without a PIN approves nothing for another profile (service.rs::verify_admin).
    const Entry *admin = find(adminId);
    if (!admin || admin->info.role != QLatin1String("admin") || admin->pin.isEmpty())
        return reply(QStringLiteral("not-allowed"));
    const Outcome auth = authenticate(adminId, adminPin);
    reply(auth.status, auth.attemptsLeft, auth.retryAfterSecs);
}

void MockProfilesBackend::askAdminLockout(const QString &adminId)
{
    // authenticate() without a PIN is no try.
    const Entry *admin = find(adminId);
    const bool approves = admin && admin->info.role == QLatin1String("admin") && !admin->pin.isEmpty();
    const int secs = approves ? authenticate(adminId, {}).retryAfterSecs : 0;
    QTimer::singleShot(0, this, [this, adminId, secs] { emit adminLockout(adminId, secs); });
}

void MockProfilesBackend::verifyPin(int tryId, const QString &id, const QString &pin)
{
    auto reply = [this, tryId, id](const QString &status, int attemptsLeft = 0, int retryAfterSecs = 0) {
        answerTry(tryId, [this, tryId, id, status, attemptsLeft, retryAfterSecs] {
            emit pinVerified(id, status, attemptsLeft, retryAfterSecs, tryId);
        });
    };
    if (isGuest(id))
        return reply(QStringLiteral("not-allowed"));
    // The same check and lockout as switchTo; the active profile stays.
    const Outcome auth = authenticate(id, pin);
    reply(auth.status, auth.attemptsLeft, auth.retryAfterSecs);
}

void MockProfilesBackend::answerTry(int tryId, std::function<void()> answer)
{
    if (m_holdTries)
        m_heldTries.insert(tryId, std::move(answer));
    else
        QTimer::singleShot(0, this, std::move(answer));
}

void MockProfilesBackend::answerHeldTry(int tryId)
{
    if (auto answer = m_heldTries.take(tryId))
        QTimer::singleShot(0, this, std::move(answer));
}

void MockProfilesBackend::failGuestCalls(const QString &method, const QString &status, int times)
{
    m_guestFailMethod = method;
    m_guestFailStatus = status;
    m_guestFailTimes = times;
}

bool MockProfilesBackend::guestCallFails(const QString &method)
{
    if (m_guestFailTimes <= 0 || m_guestFailMethod != method)
        return false;
    --m_guestFailTimes;
    return true;
}

void MockProfilesBackend::createGuest()
{
    auto reply = [this](const QString &status, const QString &id = {}, int number = 0) {
        QTimer::singleShot(0, this, [this, status, id, number] {
            if (status == QLatin1String("ok"))
                publishGuests(); // the list first, so the caller sees the guest on "ok"
            emit guestCreated(status, id, number);
        });
    };
    if (guestCallFails(QStringLiteral("createGuest")))
        return reply(m_guestFailStatus);
    if (m_active.isEmpty() || m_guests.size() >= MaxGuests)
        return reply(QStringLiteral("not-allowed"));
    int number = 1;
    while (std::any_of(m_guests.cbegin(), m_guests.cend(), [&](const GuestInfo &g) { return g.number == number; }))
        ++number;
    GuestInfo guest;
    guest.id = QStringLiteral("p%1").arg(m_nextId++);
    guest.number = number;
    m_guests.append(guest);
    reply(QStringLiteral("ok"), guest.id, number);
}

void MockProfilesBackend::removeGuest(const QString &id)
{
    auto reply = [this, id](const QString &status) {
        QTimer::singleShot(0, this, [this, id, status] {
            if (status == QLatin1String("ok"))
                publishGuests();
            emit guestRemoved(id, status);
        });
    };
    if (guestCallFails(QStringLiteral("removeGuest")))
        return reply(m_guestFailStatus);
    if (!isGuest(id))
        return reply(QStringLiteral("unknown-profile")); // a kept profile is never removed here
    m_guests.removeIf([&](const GuestInfo &g) { return g.id == id; });
    reply(QStringLiteral("ok"));
}
