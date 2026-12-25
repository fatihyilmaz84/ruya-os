#include "RomsManage.h"
#include "ServicesChoice.h"

#include "BoxArtProvider.h"
#include "DBusDoorBackend.h"
#include "MockDoorConnection.h"
#include "MockRomsManageBackend.h"

using namespace ruya::platform1;

RomsManage::RomsManage(std::unique_ptr<DoorBackend> backend, QObject *parent)
    : QObject(parent)
    , m_door(std::move(backend), RomsManageInterface)
    , m_art(new ruya::boxart::Loader(std::make_shared<ruya::boxart::Cache>(),
                                     [this](const QStringList &ids) { m_door.send("OpenArt", {ids}); }, {}, this))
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
                else if (member == QLatin1String("SetSystem"))
                    emit setSystemFinished(call, status, v.value(0).toList());
                else if (member == QLatin1String("Delete"))
                    emit deleteEntriesFinished(call, status, v.value(0).toString());
                else if (member == QLatin1String("Move"))
                    emit moveFinished(call, status, v.value(0).toString());
                else if (member == QLatin1String("AddLocation"))
                    emit addLocationFinished(call, status, v.value(0).toString());
                else if (member == QLatin1String("RemoveLocation"))
                    emit removeLocationFinished(call, status, v.value(0).toString());
                else if (member == QLatin1String("StartImport"))
                    emit startImportFinished(call, status, v.value(0).toString());
                else if (member == QLatin1String("Play"))
                    emit playFinished(call, status, v.value(0).toString());
                else if (member == QLatin1String("HasApp"))
                    emit hasAppFinished(call, status, v.value(0).toBool());
                else if (member == QLatin1String("DefaultApp"))
                    emit defaultAppFinished(call, status, v.value(0).toString(), v.value(1).toBool(), v.value(2).toBool());
                else if (member == QLatin1String("ChooseDefaultApp"))
                    emit chooseDefaultAppFinished(call, status, v.value(0).toString());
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
                else if (member == QLatin1String("OpenArt"))
                    m_art->answered(status, v.value(0).toList());
                else if (member == QLatin1String("DeleteArtwork")) {
                    if (status == QLatin1String("ok"))
                        m_art->entriesChanged({});   // an app that is not registered hears no EntriesChanged
                    emit deleteArtworkFinished(call, status);
                }
            });
    connect(m_door.backend(), &DoorBackend::signalled, this, [this](const QString &member, const QVariantList &a) {
        if (member == QLatin1String("ManageResponse"))
            emit manageResponse(a.value(0).toString(), a.value(1).toString(), a.value(2).toString());
        else if (member == QLatin1String("EntriesChanged")) {
            // Before the app hears it: the cards it changes then ask anew.
            m_art->entriesChanged(a.value(0).toStringList() + a.value(1).toStringList() + a.value(2).toStringList());
            emit entriesChanged(a.value(0).toStringList(), a.value(1).toStringList(), a.value(2).toStringList());
        } else if (member == QLatin1String("JobChanged"))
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
    auto *self = new RomsManage(std::move(backend));
    if (qmlEngine)
        qmlEngine->addImageProvider(QLatin1String(ruya::boxart::ProviderName), new ruya::boxart::Provider(self->m_art));
    return self;
}

int RomsManage::send(const char *name, const QVariantList &args)
{
    m_art->spent();
    return m_door.send(name, args);
}

int RomsManage::listEntries(const QVariantMap &filter, uint offset, uint limit)
{
    // A page that opens lists its entries: a cover that could not be had before may be asked for again.
    m_art->listed(contractValue(filter.value(QStringLiteral("ids"))).toStringList());
    return send("ListEntries", {filter, offset, limit});
}

int RomsManage::listSystems()
{
    return send("ListSystems", {});
}

int RomsManage::candidates(const QString &id, const QString &query)
{
    return send("Candidates", {id, query});
}

int RomsManage::fixMatch(const QString &id, const QVariantMap &fix)
{
    return send("FixMatch", {id, fix});
}

int RomsManage::setSystem(const QStringList &ids, const QString &system)
{
    return send("SetSystem", {ids, system});
}

int RomsManage::deleteEntries(const QStringList &ids)
{
    return send("Delete", {ids});
}

int RomsManage::move(const QVariantMap &filter, const QString &location, const QVariantMap &args)
{
    return send("Move", {filter, location, args});
}

int RomsManage::addLocation(const QVariantMap &args)
{
    return send("AddLocation", {args});
}

int RomsManage::removeLocation(const QString &location, const QVariantMap &args)
{
    return send("RemoveLocation", {location, args});
}

int RomsManage::startImport(const QVariantMap &args)
{
    return send("StartImport", {args});
}

int RomsManage::play(const QString &id)
{
    return send("Play", {id});
}

int RomsManage::hasApp(const QString &id)
{
    return send("HasApp", {id});
}

int RomsManage::defaultApp(const QString &system)
{
    return send("DefaultApp", {system});
}

int RomsManage::chooseDefaultApp(const QString &system)
{
    return send("ChooseDefaultApp", {system});
}

int RomsManage::listLocations()
{
    return send("ListLocations", {});
}

int RomsManage::getSettings()
{
    return send("GetSettings", {});
}

int RomsManage::setSetting(const QString &key, const QVariant &value)
{
    return send("SetSetting", {key, value});
}

int RomsManage::listJobs()
{
    return send("ListJobs", {});
}

int RomsManage::cancelJob(const QString &job)
{
    return send("CancelJob", {job});
}

int RomsManage::importAvailable()
{
    return send("ImportAvailable", {});
}

int RomsManage::deleteArtwork()
{
    return send("DeleteArtwork", {});
}

QString RomsManage::artUrl(const QString &id, const QString &token) const
{
    return ruya::boxart::urlOf(id, token, m_art->turn(id, token));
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

void RomsManage::mockKeep(const QStringList &ids)
{
    if (auto *mock = mockBackend<MockRomsManageBackend>())
        mock->setKept(ids);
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

bool RomsManage::mockSetApps(const QString &item, const QStringList &names, const QString &chosen)
{
    auto *mock = mockBackend<MockRomsManageBackend>();
    return mock && mock->setApps(item, names, chosen);
}

void RomsManage::mockArt(const QString &id, const QString &kind)
{
    if (auto *mock = mockBackend<MockRomsManageBackend>())
        mock->setArt(id, kind);
}

QVariantMap RomsManage::mockArtState() const
{
    auto *mock = mockBackend<MockRomsManageBackend>();
    if (!mock)
        return {};
    QVariantMap state = mock->artState();
    state.insert(QStringLiteral("waiting"), m_art->waiting());
    return state;
}
