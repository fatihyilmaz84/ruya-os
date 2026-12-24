#pragma once

#include "SoundQueue.h"
#include "SoundServer.h"

#include <QList>
#include <QString>

#include <chrono>
#include <memory>

// A sound server for the tests (RUY-2201): tst_kitcues for the connection (shell/kit/cues) and the shell's test of
// its QML type (PlayerSound, shell/tests/tst_main.cpp). The test holds this world; the server itself is the connection's.
struct FakeSoundWorld
{
    enum { Refuses, Hangs, Up } mode = Up;
    int attempts = 0;
    int opened = 0;
    int disconnects = 0;
    QList<SoundQueue *> live;           // of the streams that are open now, the oldest first
    QStringList names;                  // with them
    SoundServer *server = nullptr;

    void die() { mode = Refuses; emit server->failed(QStringLiteral("gone")); }

    // What the first stream plays now, `frames` of it.
    QList<float> hear(qint64 frames) const
    {
        QList<float> out(frames * SoundQueue::Channels);
        if (!live.isEmpty())
            live.first()->read(out.data(), frames, std::chrono::steady_clock::now());
        return out;
    }

    SoundServer::Opener opener();
};

class FakeSoundServer : public SoundServer
{
public:
    explicit FakeSoundServer(FakeSoundWorld *world) : m_world(world) { world->server = this; }
    ~FakeSoundServer() override { m_world->server = nullptr; }

    void connectToServer() override
    {
        ++m_world->attempts;
        ++m_number;
        QMetaObject::invokeMethod(this, [this, number = m_number] {
            if (number != m_number)
                return;
            if (m_world->mode == FakeSoundWorld::Up)
                emit ready();
            else if (m_world->mode == FakeSoundWorld::Refuses)
                emit failed(QStringLiteral("refused"));
        }, Qt::QueuedConnection);
    }
    void disconnectFromServer() override
    {
        Q_ASSERT(m_world->live.isEmpty());          // the streams go first
        ++m_number;
        ++m_world->disconnects;
    }
    std::unique_ptr<Stream> open(const QString &name, const std::shared_ptr<SoundQueue> &queue) override
    {
        ++m_world->opened;
        return std::make_unique<Playing>(m_world, name, queue);
    }

private:
    struct Playing : Stream
    {
        Playing(FakeSoundWorld *world, const QString &name, const std::shared_ptr<SoundQueue> &queue)
            : m_world(world), m_queue(queue)
        {
            world->live.append(queue.get());
            world->names.append(name);
        }
        ~Playing() override
        {
            const qsizetype i = m_world->live.indexOf(m_queue.get());
            m_world->live.removeAt(i);
            m_world->names.removeAt(i);
        }
        FakeSoundWorld *const m_world;
        const std::shared_ptr<SoundQueue> m_queue;
    };

    FakeSoundWorld *const m_world;
    int m_number = 0;
};

inline SoundServer::Opener FakeSoundWorld::opener()
{
    return [this] { return std::make_unique<FakeSoundServer>(this); };
}
