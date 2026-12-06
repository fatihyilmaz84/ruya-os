#include "Lifecycle.h"
#include "ServicesChoice.h"

#include "DBusDoorBackend.h"
#include "MockDoorConnection.h"
#include "MockLifecycleBackend.h"

using namespace ruya::platform1;

Lifecycle::Lifecycle(std::unique_ptr<DoorBackend> backend, QObject *parent)
    : QObject(parent)
    , m_door(std::move(backend), LifecycleInterface)
{
    connect(m_door.backend(), &DoorBackend::replied, this,
            [this](int call, const QString &member, const QString &status, const QVariantList &) {
                if (member == QLatin1String("Register"))
                    emit registerInstanceFinished(call, status);
                else if (member == QLatin1String("SaveDone"))
                    emit saveDoneFinished(call, status);
            });
    connect(m_door.backend(), &DoorBackend::signalled, this, [this](const QString &member, const QVariantList &args) {
        if (member == QLatin1String("Background"))
            emit background();
        else if (member == QLatin1String("Resume"))
            emit resume(args.value(0).toDouble());
        else if (member == QLatin1String("Stopping"))
            emit stopping(args.value(0).toUInt());
    });
}

Lifecycle::~Lifecycle() = default;

Lifecycle *Lifecycle::create(QQmlEngine *qmlEngine, QJSEngine *)
{
    std::unique_ptr<DoorBackend> backend;
    if (ruya::useMockServices())
        backend = std::make_unique<MockLifecycleBackend>(MockDoorConnection::of(qmlEngine));
    else
        backend = std::make_unique<DBusDoorBackend>(LifecycleInterface);
    return new Lifecycle(std::move(backend));
}

int Lifecycle::registerInstance()
{
    return m_door.send("Register", {});
}

int Lifecycle::saveDone()
{
    return m_door.send("SaveDone", {});
}

bool Lifecycle::mockFire(const QString &event, const QVariant &value)
{
    auto *mock = qobject_cast<MockLifecycleBackend *>(m_door.backend());
    return mock && mock->fire(event, value);
}

void Lifecycle::mockFail(const QString &member, const QString &status)
{
    if (auto *mock = qobject_cast<MockLifecycleBackend *>(m_door.backend()))
        mock->setFailure(member, status);
}

void Lifecycle::mockReset()
{
    if (auto *mock = qobject_cast<MockLifecycleBackend *>(m_door.backend()))
        mock->reset();
}
