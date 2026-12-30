#include "Profiles.h"
#include "ServicesChoice.h"

#include "DBusProfilesBackend.h"
#include "DeviceSettings.h"
#include "Input.h"
#include "MockProfilesBackend.h"
#include "ProfileAvatars.h"
#include "ProfileColors.h"

#include <QRandomGenerator>

#include <algorithm>

Profiles::Profiles(std::unique_ptr<ProfilesBackend> backend, QObject *parent)
    : ProfilesAnswers(parent)
    , m_backend(std::move(backend))
{
    connect(m_backend.get(), &ProfilesBackend::listed, this, [this](const QList<ProfileInfo> &list) {
        QVariantList out;
        for (const ProfileInfo &p : list) {
            out.append(QVariantMap{
                {QStringLiteral("id"), p.id},
                {QStringLiteral("name"), p.name},
                {QStringLiteral("playerName"), p.playerName},
                {QStringLiteral("avatar"), p.avatar},
                {QStringLiteral("color"), p.color},
                {QStringLiteral("tint"), ruya::profileColorValue(p.color)},
                {QStringLiteral("picture"), ruya::profileAvatarPicture(p.avatar)},
                {QStringLiteral("role"), p.role},
                {QStringLiteral("hasPin"), p.hasPin},
            });
        }
        m_profiles = out;
        m_profilesListed = true;
        if (m_sweep == Sweep::Asked)
            m_sweepKeep.unite(listedIds()); // a profile made while the sweep asks is never swept
        emit profilesChanged();
        announceActive(); // `active` resolves against the new list
        sweepWhenListed();
    });
    connect(m_backend.get(), &ProfilesBackend::guestsListed, this, [this](const QList<GuestInfo> &list) {
        QVariantList out;
        for (const GuestInfo &g : list) {
            out.append(QVariantMap{
                {QStringLiteral("id"), g.id},
                {QStringLiteral("number"), g.number},
            });
        }
        // A guest that leaves the list (RemoveGuest, the wipe at Lock, Switch or a service start)
        // takes its controller profiles with it (RUY-468).
        QStringList gone;
        for (const QVariant &v : std::as_const(m_guests)) {
            const QString id = v.toMap().value(QStringLiteral("id")).toString();
            const bool stays = std::any_of(out.cbegin(), out.cend(), [&](const QVariant &n) {
                return n.toMap().value(QStringLiteral("id")).toString() == id;
            });
            if (!stays)
                gone.append(id);
        }
        m_guestsListed = true;
        if (out != m_guests) {
            m_guests = out;
            emit guestsChanged();
        }
        if (m_sweep == Sweep::Asked)
            m_sweepKeep.unite(listedIds());
        const QSet<QString> kept = listedIds();
        for (const QString &id : std::as_const(gone)) {
            if (!kept.contains(id))
                forget(id);
        }
        sweepWhenListed();
    });
    connect(m_backend.get(), &ProfilesBackend::activeChanged, this, [this](const QString &id) {
        if (id != m_active) {
            m_active = id;
            announceActive();
        }
    });
    connect(m_backend.get(), &ProfilesBackend::availabilityChanged, this, [this](bool available) {
        if (available != m_available) {
            m_available = available;
            emit availableChanged();
        }
    });
    connect(m_backend.get(), &ProfilesBackend::switchFinished, this, &Profiles::switchFinished);
    connect(m_backend.get(), &ProfilesBackend::createFinished, this, &Profiles::createFinished);
    connect(m_backend.get(), &ProfilesBackend::setPinFinished, this, &Profiles::setPinFinished);
    connect(m_backend.get(), &ProfilesBackend::updateFinished, this, &Profiles::updateFinished);
    connect(m_backend.get(), &ProfilesBackend::deleteFinished, this, [this](const QString &id, const QString &status) {
        if (status == QLatin1String("ok"))
            forget(id); // its controller profiles go with it (RUY-468)
    });
    connect(m_backend.get(), &ProfilesBackend::deleteFinished, this, &Profiles::deleteFinished);
    connect(m_backend.get(), &ProfilesBackend::verifyAdminFinished, this, &Profiles::verifyAdminFinished);
    connect(m_backend.get(), &ProfilesBackend::adminLockout, this, &Profiles::adminLockout);
    connect(m_backend.get(), &ProfilesBackend::pinVerified, this, &Profiles::pinVerified);
    connect(m_backend.get(), &ProfilesBackend::guestCreated, this, &Profiles::guestCreated);
    connect(m_backend.get(), &ProfilesBackend::guestRemoved, this, &Profiles::guestRemoved);
    m_backend->refresh();
}

Profiles::~Profiles() = default;

Profiles *Profiles::create(QQmlEngine *qmlEngine, QJSEngine *)
{
    const bool mock = ruya::useMockServices();
    std::unique_ptr<ProfilesBackend> backend;
    if (mock)
        backend = std::make_unique<MockProfilesBackend>();
    else
        backend = std::make_unique<DBusProfilesBackend>();
    auto *profiles = new Profiles(std::move(backend));
    profiles->m_engine = qmlEngine; // Input is looked up when it is needed (RUY-468)
    if (DeviceSettings *device = profiles->settings())
        connect(device, &DeviceSettings::languageChanged, profiles, &Profiles::looksChanged);
    return profiles;
}

Input *Profiles::input() const
{
    return m_engine ? m_engine->singletonInstance<Input *>("RuyaShell", "Input") : nullptr;
}

QSet<QString> Profiles::listedIds() const
{
    QSet<QString> ids;
    for (const QVariant &v : m_profiles)
        ids.insert(v.toMap().value(QStringLiteral("id")).toString());
    for (const QVariant &v : m_guests)
        ids.insert(v.toMap().value(QStringLiteral("id")).toString());
    return ids;
}

DeviceSettings *Profiles::settings() const
{
    return m_engine ? m_engine->singletonInstance<DeviceSettings *>("RuyaShell", "DeviceSettings") : nullptr;
}

void Profiles::forget(const QString &id)
{
    if (Input *in = input())
        in->forgetConsoleProfile(id);
    if (DeviceSettings *device = settings())
        device->setPerformanceOverlay(id, false);
}

void Profiles::sweepOverlays()
{
    DeviceSettings *device = settings();
    if (!device)
        return;
    const QSet<QString> kept = listedIds();
    const QStringList stored = device->performanceOverlayProfiles().keys();
    for (const QString &id : stored) {
        if (!kept.contains(id))
            device->setPerformanceOverlay(id, false);
    }
}

void Profiles::sweepWhenListed()
{
    if (m_sweep != Sweep::Waiting || !m_profilesListed || !m_guestsListed)
        return;
    Input *in = input();
    if (!in)
        return;
    sweepOverlays();
    m_sweep = Sweep::Asked;
    m_sweepKeep = listedIds();
    connect(in, &Input::storedConsoleProfilesListed, this, &Profiles::finishSweep, Qt::SingleShotConnection);
    in->storedConsoleProfiles();
}

void Profiles::finishSweep(const QString &status, const QStringList &stored)
{
    m_sweep = Sweep::Done;
    if (status != QLatin1String("ok"))
        return; // logged by Input; the next start tries again
    // The lists as they are now, and every id listed since the sweep asked.
    const QSet<QString> keep = m_sweepKeep + listedIds();
    m_sweepKeep.clear();
    for (const QString &id : stored) {
        if (!keep.contains(id)) {
            qInfo("ruya-shell: the controller profiles of %s are left from a profile that is gone: removed", qPrintable(id));
            forget(id);
        }
    }
}

void Profiles::announceActive()
{
    emit activeProfileChanged();
    const QString now = m_active + QLatin1Char(' ') + active().value(QStringLiteral("role")).toString();
    if (now == m_person)
        return;
    m_person = now;
    emit personChanged();
}

QVariantMap Profiles::active() const
{
    for (const QVariant &v : m_profiles) {
        const QVariantMap p = v.toMap();
        if (p.value(QStringLiteral("id")).toString() == m_active)
            return p;
    }
    return {};
}

bool Profiles::activeIsGuest() const
{
    const QVariantMap seat = active();
    return seat.isEmpty() || seat.value(QStringLiteral("role")).toString() == QLatin1String("guest");
}

QString Profiles::nameOf(const QString &id) const
{
    for (const QVariant &v : m_profiles) {
        const QVariantMap p = v.toMap();
        if (p.value(QStringLiteral("id")).toString() == id)
            return p.value(QStringLiteral("name")).toString();
    }
    // A temporary guest (RUY-631): "Guest" for number 1, "Guest n" for the others.
    for (const QVariant &v : m_guests) {
        const QVariantMap g = v.toMap();
        if (g.value(QStringLiteral("id")).toString() == id) {
            const int number = g.value(QStringLiteral("number")).toInt();
            return number <= 1 ? tr("Guest") : tr("Guest %1").arg(number);
        }
    }
    return {};
}

QVariantList Profiles::colors()
{
    QVariantList out;
    for (const ruya::ProfileColor &c : ruya::ProfileColors) {
        out.append(QVariantMap{{QStringLiteral("id"), QString::fromLatin1(c.id)},
                               {QStringLiteral("value"), QString::fromLatin1(c.value)},
                               {QStringLiteral("name"), QCoreApplication::translate("ProfileColors", c.name)}});
    }
    return out;
}

QVariantList Profiles::avatars()
{
    QVariantList out;
    for (const ruya::ProfileAvatar &a : ruya::ProfileAvatars) {
        const QString id = QString::fromLatin1(a.id);
        out.append(QVariantMap{{QStringLiteral("id"), id},
                               {QStringLiteral("name"), QCoreApplication::translate("Avatars", a.name)},
                               {QStringLiteral("picture"), ruya::profileAvatarPicture(id)}});
    }
    return out;
}

QVariantMap Profiles::freshLook() const
{
    const auto pick = [this](const QVariantList &all, const QString &key) {
        QStringList ids;
        QStringList free;
        for (const QVariant &v : all) {
            const QString id = v.toMap().value(QStringLiteral("id")).toString();
            ids.append(id);
            if (std::none_of(m_profiles.cbegin(), m_profiles.cend(),
                             [&](const QVariant &p) { return p.toMap().value(key).toString() == id; }))
                free.append(id);
        }
        const QStringList &from = free.isEmpty() ? ids : free;
        return from.at(isMock() ? 0 : QRandomGenerator::global()->bounded(int(from.size())));
    };
    return {{QStringLiteral("avatar"), pick(avatars(), QStringLiteral("avatar"))},
            {QStringLiteral("color"), pick(colors(), QStringLiteral("color"))}};
}

void Profiles::refresh()
{
    m_backend->refresh();
}

void Profiles::switchTo(const QString &id, const QString &pin)
{
    m_backend->switchTo(id, pin);
}

void Profiles::lock()
{
    m_backend->lock();
}

int Profiles::createProfile(const QString &adminId, const QString &adminPin, const QVariantMap &profile,
                            const QString &pin)
{
    const int requestId = ++m_lastRequest;
    m_backend->createProfile(requestId, adminId, adminPin, profile, pin);
    return requestId;
}

int Profiles::setPin(const QString &id, const QString &oldPin, const QString &newPin)
{
    const int requestId = ++m_lastRequest;
    m_backend->setPin(requestId, id, oldPin, newPin);
    return requestId;
}

int Profiles::updateProfile(const QString &id, const QVariantMap &changes)
{
    const int requestId = ++m_lastRequest;
    m_backend->updateProfile(requestId, id, changes);
    return requestId;
}

int Profiles::deleteProfile(const QString &adminId, const QString &adminPin, const QString &id)
{
    const int requestId = ++m_lastRequest;
    m_backend->deleteProfile(requestId, adminId, adminPin, id);
    return requestId;
}

int Profiles::verifyAdmin(const QString &adminId, const QString &adminPin)
{
    const int tryId = ++m_lastRequest;
    m_backend->verifyAdmin(tryId, adminId, adminPin);
    return tryId;
}

void Profiles::askAdminLockout(const QString &adminId)
{
    m_backend->askAdminLockout(adminId);
}

int Profiles::verifyPin(const QString &id, const QString &pin)
{
    const int tryId = ++m_lastRequest;
    m_backend->verifyPin(tryId, id, pin);
    return tryId;
}

void Profiles::createGuest()
{
    m_backend->createGuest();
}

void Profiles::removeGuest(const QString &id)
{
    m_backend->removeGuest(id);
}

bool Profiles::resetMockForTests(const QString &state)
{
    auto *mock = qobject_cast<MockProfilesBackend *>(m_backend.get());
    if (!mock)
        return false;
    mock->resetForTests(state == QLatin1String("empty"));
    return true;
}

void Profiles::mockRefreshDelayed(int ms)
{
    if (auto *mock = qobject_cast<MockProfilesBackend *>(m_backend.get()))
        mock->refreshDelayed(ms);
}

void Profiles::mockSetAvailable(bool available)
{
    if (!qobject_cast<MockProfilesBackend *>(m_backend.get()) || available == m_available)
        return;
    m_available = available;
    emit availableChanged();
}

void Profiles::mockSetRole(const QString &id, const QString &role)
{
    if (auto *mock = qobject_cast<MockProfilesBackend *>(m_backend.get()))
        mock->setRole(id, role);
}

void Profiles::mockSetName(const QString &id, const QString &name)
{
    if (auto *mock = qobject_cast<MockProfilesBackend *>(m_backend.get()))
        mock->setName(id, name);
}

void Profiles::mockSetAvatar(const QString &id, const QString &avatar)
{
    if (auto *mock = qobject_cast<MockProfilesBackend *>(m_backend.get()))
        mock->setAvatar(id, avatar);
}

void Profiles::mockHoldTries(bool hold)
{
    if (auto *mock = qobject_cast<MockProfilesBackend *>(m_backend.get()))
        mock->setHoldTries(hold);
}

void Profiles::mockAnswerTry(int tryId)
{
    if (auto *mock = qobject_cast<MockProfilesBackend *>(m_backend.get()))
        mock->answerHeldTry(tryId);
}

void Profiles::mockFailGuests(const QString &method, const QString &status, int times)
{
    if (auto *mock = qobject_cast<MockProfilesBackend *>(m_backend.get()))
        mock->failGuestCalls(method, status, times);
}

int Profiles::mockPendingReplies() const
{
    auto *mock = qobject_cast<MockProfilesBackend *>(m_backend.get());
    return mock ? mock->pendingReplies() : 0;
}
