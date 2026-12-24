#include "SavesManage.h"
#include "ServicesChoice.h"

#include "DBusDoorBackend.h"
#include "MockSavesManageBackend.h"

using namespace ruya::platform1;

SavesManage::SavesManage(std::unique_ptr<DoorBackend> backend, QObject *parent)
    : QObject(parent)
    , m_door(std::move(backend), SavesManageInterface)
{
    connect(m_door.backend(), &DoorBackend::replied, this,
            [this](int call, const QString &member, const QString &status, const QVariantList &v) {
                if (member == QLatin1String("ListGames"))
                    emit listGamesFinished(call, status, v.value(0).toUInt(), v.value(1).toList(), v.value(2).toList(), v.value(3).toMap());
                else if (member == QLatin1String("ListSlots"))
                    emit listSlotsFinished(call, status, v.value(0).toUInt(), v.value(1).toList());
                else if (member == QLatin1String("ListVersions"))
                    emit listVersionsFinished(call, status, v.value(0).toUInt(), v.value(1).toList());
                else if (member == QLatin1String("ListDamaged"))
                    emit listDamagedFinished(call, status, v.value(0).toUInt(), v.value(1).toList());
                else if (member == QLatin1String("ListJobs"))
                    emit listJobsFinished(call, status, v.value(0).toList());
                else if (member == QLatin1String("Keep"))
                    emit keepFinished(call, status, v.value(0).toString());
                else if (member == QLatin1String("SetKept"))
                    emit setKeptFinished(call, status, v.value(0).toString());
            });
    connect(m_door.backend(), &DoorBackend::signalled, this, [this](const QString &member, const QVariantList &a) {
        if (member == QLatin1String("GamesChanged"))
            emit gamesChanged(a.value(0).toStringList());
        else if (member == QLatin1String("JobChanged"))
            emit jobChanged(a.value(0).toMap());
    });
}

SavesManage *SavesManage::create(QQmlEngine *qmlEngine, QJSEngine *)
{
    std::unique_ptr<DoorBackend> backend;
    if (ruya::useMockServices())
        backend = std::make_unique<MockSavesManageBackend>(MockDoorConnection::of(qmlEngine));
    else
        backend = std::make_unique<DBusDoorBackend>(SavesManageInterface);
    return new SavesManage(std::move(backend));
}

int SavesManage::listGames(uint offset, uint limit)
{
    return m_door.send("ListGames", {offset, limit});
}

int SavesManage::listSlots(const QString &game, uint offset, uint limit)
{
    return m_door.send("ListSlots", {game, offset, limit});
}

int SavesManage::listVersions(const QString &game, uint offset, uint limit)
{
    return m_door.send("ListVersions", {game, offset, limit});
}

int SavesManage::listDamaged(const QString &app, uint offset, uint limit)
{
    return m_door.send("ListDamaged", {app, offset, limit});
}

int SavesManage::listJobs()
{
    return m_door.send("ListJobs", {});
}

int SavesManage::keep(const QString &game)
{
    return m_door.send("Keep", {game});
}

int SavesManage::setKept(const QString &version, bool kept)
{
    return m_door.send("SetKept", {version, kept});
}

MockSavesManageBackend *SavesManage::mockBackend() const
{
    return qobject_cast<MockSavesManageBackend *>(m_door.backend());
}

bool SavesManage::mockFire(const QString &event, const QVariant &value)
{
    auto *mock = mockBackend();
    return mock && mock->fire(event, value);
}

void SavesManage::mockAdmit(bool admitted)
{
    if (auto *mock = mockBackend())
        mock->setAdmitted(admitted);
}

void SavesManage::mockFail(const QString &member, const QString &status)
{
    if (auto *mock = mockBackend())
        mock->setFailure(member, status);
}

void SavesManage::mockHold(const QString &member, bool hold)
{
    if (auto *mock = mockBackend())
        mock->setHeld(member, hold);
}

bool SavesManage::mockState(const QString &state, bool on)
{
    auto *mock = mockBackend();
    return mock && mock->setState(state, on);
}

void SavesManage::mockClear()
{
    if (auto *mock = mockBackend())
        mock->clear();
}

void SavesManage::mockReset()
{
    if (auto *mock = mockBackend())
        mock->reset();
}
