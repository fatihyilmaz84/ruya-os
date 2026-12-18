#include "RomsManage.h"
#include "ServicesChoice.h"

#include "DBusDoorBackend.h"
#include "MockDoorConnection.h"
#include "MockRomsManageBackend.h"

using namespace ruya::platform1;

RomsManage::RomsManage(std::unique_ptr<DoorBackend> backend, QObject *parent)
    : QObject(parent)
    , m_door(std::move(backend), RomsManageInterface)
{
    connect(m_door.backend(), &DoorBackend::replied, this,
            [this](int call, const QString &member, const QString &status, const QVariantList &v) {
                if (member == QLatin1String("ListEntries"))
                    emit listEntriesFinished(call, status, v.value(0).toList());
                else if (member == QLatin1String("ListSystems"))
                    emit listSystemsFinished(call, status, v.value(0).toList());
                else if (member == QLatin1String("Candidates"))
                    emit candidatesFinished(call, status, v.value(0).toList());
                else if (member == QLatin1String("FixMatch"))
                    emit fixMatchFinished(call, status);
                else if (member == QLatin1String("Delete"))
                    emit deleteEntriesFinished(call, status, v.value(0).toString());
                else if (member == QLatin1String("StartImport"))
                    emit startImportFinished(call, status, v.value(0).toString());
                else if (member == QLatin1String("Play"))
                    emit playFinished(call, status, v.value(0).toString());
                else if (member == QLatin1String("ListLocations"))
                    emit listLocationsFinished(call, status, v.value(0).toList());
                else if (member == QLatin1String("GetSettings"))
                    emit getSettingsFinished(call, status, v.value(0).toMap());
                else if (member == QLatin1String("SetSetting"))
                    emit setSettingFinished(call, status);
                else if (member == QLatin1String("ListJobs"))
                    emit listJobsFinished(call, status, v.value(0).toList());
                else if (member == QLatin1String("CancelJob"))
                    emit cancelJobFinished(call, status);
                else if (member == QLatin1String("ImportAvailable"))
                    emit importAvailableFinished(call, status, v.value(0).toBool());
                else if (member == QLatin1String("DeleteArtwork"))
                    emit deleteArtworkFinished(call, status);
            });
    connect(m_door.backend(), &DoorBackend::signalled, this, [this](const QString &member, const QVariantList &a) {
        if (member == QLatin1String("ManageResponse"))
            emit manageResponse(a.value(0).toString(), a.value(1).toString(), a.value(2).toString());
        else if (member == QLatin1String("EntriesChanged"))
            emit entriesChanged(a.value(0).toStringList(), a.value(1).toStringList(), a.value(2).toStringList());
        else if (member == QLatin1String("JobChanged"))
            emit jobChanged(a.value(0).toMap());
        else if (member == QLatin1String("LocationsChanged"))
            emit locationsChanged();
        else if (member == QLatin1String("ImportAvailableChanged"))
            emit importAvailableChanged(a.value(0).toBool());
    });
}

RomsManage::~RomsManage() = default;

RomsManage *RomsManage::create(QQmlEngine *qmlEngine, QJSEngine *)
{
    std::unique_ptr<DoorBackend> backend;
    if (ruya::useMockServices())
        backend = std::make_unique<MockRomsManageBackend>(MockDoorConnection::of(qmlEngine));
    else
        backend = std::make_unique<DBusDoorBackend>(RomsManageInterface);
    return new RomsManage(std::move(backend));
}

int RomsManage::listEntries(const QVariantMap &filter, uint offset, uint limit)
{
    return m_door.send("ListEntries", {filter, offset, limit});
}

int RomsManage::listSystems()
{
    return m_door.send("ListSystems", {});
}

int RomsManage::candidates(const QString &id, const QString &query)
{
    return m_door.send("Candidates", {id, query});
}

int RomsManage::fixMatch(const QString &id, const QVariantMap &fix)
{
    return m_door.send("FixMatch", {id, fix});
}

int RomsManage::deleteEntries(const QStringList &ids)
{
    return m_door.send("Delete", {ids});
}

int RomsManage::startImport(const QVariantMap &args)
{
    return m_door.send("StartImport", {args});
}

int RomsManage::play(const QString &id)
{
    return m_door.send("Play", {id});
}

int RomsManage::listLocations()
{
    return m_door.send("ListLocations", {});
}

int RomsManage::getSettings()
{
    return m_door.send("GetSettings", {});
}

int RomsManage::setSetting(const QString &key, const QVariant &value)
{
    return m_door.send("SetSetting", {key, value});
}

int RomsManage::listJobs()
{
    return m_door.send("ListJobs", {});
}

int RomsManage::cancelJob(const QString &job)
{
    return m_door.send("CancelJob", {job});
}

int RomsManage::importAvailable()
{
    return m_door.send("ImportAvailable", {});
}

int RomsManage::deleteArtwork()
{
    return m_door.send("DeleteArtwork", {});
}

template<typename Mock>
Mock *RomsManage::mockBackend() const
{
    return qobject_cast<Mock *>(m_door.backend());
}

bool RomsManage::mockFire(const QString &event, const QVariant &value)
{
    auto *mock = mockBackend<MockRomsManageBackend>();
    return mock && mock->fire(event, value);
}

bool RomsManage::mockRole(const QString &role)
{
    auto *mock = mockBackend<MockRomsManageBackend>();
    return mock && mock->setRole(role);
}

void RomsManage::mockAdmit(bool admitted)
{
    if (auto *mock = mockBackend<MockRomsManageBackend>())
        mock->setAdmitted(admitted);
}

void RomsManage::mockFail(const QString &member, const QString &status)
{
    if (auto *mock = mockBackend<MockRomsManageBackend>())
        mock->setFailure(member, status);
}

void RomsManage::mockHold(const QString &member, bool hold)
{
    if (auto *mock = mockBackend<MockRomsManageBackend>())
        mock->setHeld(member, hold);
}

bool RomsManage::mockAnswer(const QString &status)
{
    auto *mock = mockBackend<MockRomsManageBackend>();
    return mock && mock->answer(status);
}

QString RomsManage::mockOpenRequest() const
{
    auto *mock = mockBackend<MockRomsManageBackend>();
    return mock ? mock->openRequest() : QString();
}

QVariantMap RomsManage::mockOpenAction() const
{
    auto *mock = mockBackend<MockRomsManageBackend>();
    return mock ? mock->openAction() : QVariantMap();
}

void RomsManage::mockReset()
{
    if (auto *mock = mockBackend<MockRomsManageBackend>())
        mock->reset();
}

void RomsManage::mockClear()
{
    if (auto *mock = mockBackend<MockRomsManageBackend>())
        mock->clear();
}

void RomsManage::mockPut(const QVariantList &records)
{
    if (auto *mock = mockBackend<MockRomsManageBackend>())
        mock->put(records);
}

void RomsManage::mockSetSystems(const QVariantList &records)
{
    if (auto *mock = mockBackend<MockRomsManageBackend>())
        mock->setSystems(records);
}

void RomsManage::mockRemove(const QStringList &ids)
{
    if (auto *mock = mockBackend<MockRomsManageBackend>())
        mock->remove(ids);
}
