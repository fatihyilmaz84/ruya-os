#pragma once

#include "SoundServer.h"
#include "SoundSource.h"

#include <QList>
#include <QString>
#include <QStringList>

#include <chrono>
#include <memory>
#include <utility>

// A sound server for the tests (RUY-2201): tst_kitcues for the connection and the cues (shell/kit/cues) and the shell's
// tests of its QML types (PlayerSound and SoundCue, shell/tests/tst_main.cpp). The test holds this world; the server
// itself is the connection's.
struct FakeSoundWorld
{
    struct Stream
    {
        void fill()
        {
            QList<float> more(HoldFrames * SoundSource::Channels - held.size());
            more.resize(source->read(more.data(), more.size() / SoundSource::Channels, std::chrono::steady_clock::now())
                        * SoundSource::Channels);
            held += more;
        }

        const QString name;
        const std::shared_ptr<SoundSource> source;
        bool paused;
        QList<float> held;              // read, and not played yet
        mutable int drainedAsked = 0;
    };
    static constexpr qint64 HoldFrames = 1920;      // 40 ms

    enum { Refuses, Hangs, Up } mode = Up;
    int attempts = 0;
    int opened = 0;
    int disconnects = 0;
    QList<Stream *> live;               // the streams that are open now, the oldest first
    QList<float> heard;                 // what serve() played
    SoundServer *server = nullptr;

    void die() { mode = Refuses; emit server->failed(QStringLiteral("gone")); }

    QStringList names() const
    {
        QStringList names;
        for (const Stream *stream : live)
            names.append(stream->name);
        return names;
    }

    // What the first stream plays now, `frames` of it.
    QList<float> hear(qint64 frames) const
    {
        QList<float> out(frames * SoundSource::Channels);
        if (!live.isEmpty())
            live.first()->source->read(out.data(), frames, std::chrono::steady_clock::now());
        return out;
    }

    // The first stream plays until its source has no more. Until then the stream has read what it holds and no
    // more, as at a server whose output is slow or stalls.
    void serve()
    {
        if (live.isEmpty() || live.first()->paused)
            return;
        Stream *const stream = live.first();
        for (stream->fill(); !stream->held.isEmpty(); stream->fill())
            heard += std::exchange(stream->held, {});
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
    std::unique_ptr<Stream> open(const QString &name, const std::shared_ptr<SoundSource> &source, bool paused) override
    {
        ++m_world->opened;
        return std::make_unique<Playing>(m_world, name, source, paused);
    }

private:
    struct Playing : Stream
    {
        Playing(FakeSoundWorld *world, const QString &name, const std::shared_ptr<SoundSource> &source, bool paused)
            : m_world(world), m_stream{name, source, paused, {}}
        {
            world->live.append(&m_stream);
        }
        ~Playing() override { m_world->live.removeOne(&m_stream); }
        void setPaused(bool paused) override { m_stream.paused = paused; }
        void wake() override { m_stream.fill(); }
        bool isDrained() const override { ++m_stream.drainedAsked; return m_stream.held.isEmpty(); }

        FakeSoundWorld *const m_world;
        FakeSoundWorld::Stream m_stream;
    };

    FakeSoundWorld *const m_world;
    int m_number = 0;
};

inline SoundServer::Opener FakeSoundWorld::opener()
{
    return [this] { return std::make_unique<FakeSoundServer>(this); };
}
