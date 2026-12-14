#include "GameData.h"
#include "ServicesChoice.h"

#include "DBusGameDataBackend.h"
#include "MockGameDataBackend.h"

GameData::GameData(std::unique_ptr<GameDataBackend> backend, QObject *parent)
    : QObject(parent)
    , m_backend(std::move(backend))
{
    connect(m_backend.get(), &GameDataBackend::deleteFinished, this, &GameData::deleteFinished);
    connect(m_backend.get(), &GameDataBackend::countFinished, this, &GameData::countFinished);
}

GameData::~GameData() = default;

GameData *GameData::create(QQmlEngine *, QJSEngine *)
{
    std::unique_ptr<GameDataBackend> backend;
    if (ruya::useMockServices())
        backend = std::make_unique<MockGameDataBackend>();
    else
        backend = std::make_unique<DBusGameDataBackend>();
    return new GameData(std::move(backend));
}

quint64 GameData::deleteEntries(const QStringList &ids)
{
    const quint64 call = ++m_calls;
    m_backend->deleteEntries(call, ids);
    return call;
}

quint64 GameData::countEntries(const QVariantMap &filter)
{
    const quint64 call = ++m_calls;
    m_backend->countEntries(call, filter);
    return call;
}

void GameData::mockReset()
{
    if (auto *mock = qobject_cast<MockGameDataBackend *>(m_backend.get()))
        mock->reset();
}

void GameData::mockFault(const QString &status)
{
    if (auto *mock = qobject_cast<MockGameDataBackend *>(m_backend.get()))
        mock->setFault(status);
}

void GameData::mockReplyDelay(int ms)
{
    if (auto *mock = qobject_cast<MockGameDataBackend *>(m_backend.get()))
        mock->setReplyDelay(ms);
}

int GameData::mockPendingReplies() const
{
    auto *mock = qobject_cast<MockGameDataBackend *>(m_backend.get());
    return mock ? mock->pendingReplies() : 0;
}

void GameData::mockSetEntries(const QVariantMap &entries)
{
    auto *mock = qobject_cast<MockGameDataBackend *>(m_backend.get());
    if (!mock)
        return;
    QMap<QString, quint64> list;
    for (auto it = entries.cbegin(); it != entries.cend(); ++it)
        list.insert(it.key(), it.value().toULongLong());
    mock->setEntries(list);
}

QVariantMap GameData::mockEntries() const
{
    QVariantMap out;
    if (auto *mock = qobject_cast<MockGameDataBackend *>(m_backend.get())) {
        const auto entries = mock->entries();
        for (auto it = entries.cbegin(); it != entries.cend(); ++it)
            out.insert(it.key(), it.value());
    }
    return out;
}

QVariantList GameData::mockCalls() const
{
    auto *mock = qobject_cast<MockGameDataBackend *>(m_backend.get());
    return mock ? mock->calls() : QVariantList();
}
