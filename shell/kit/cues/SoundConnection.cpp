#include "SoundConnection.h"

#include "SoundSource.h"

#include <algorithm>
#include <utility>

std::shared_ptr<SoundConnection> SoundConnection::shared(const SoundServer::Opener &opener)
{
    static std::weak_ptr<SoundConnection> current;
    std::shared_ptr<SoundConnection> connection = current.lock();
    if (!connection) {
        connection = std::make_shared<SoundConnection>(opener);
        current = connection;
    }
    return connection;
}

SoundConnection::SoundConnection(const SoundServer::Opener &opener, double pauseScale)
    : m_pauseScale(pauseScale)
    , m_server(opener())
{
    m_retry.setSingleShot(true);
    connect(&m_retry, &QTimer::timeout, this, &SoundConnection::attempt);
    connect(m_server.get(), &SoundServer::ready, this, &SoundConnection::onReady);
    connect(m_server.get(), &SoundServer::failed, this, &SoundConnection::onFailed);
}

SoundConnection::~SoundConnection()
{
    m_server->disconnectFromServer();       // each stream holds the connection, so they are gone
}

void SoundConnection::follow(SoundStream *stream)
{
    if (stream->m_state == SoundStream::State::Closed) {
        m_streams.remove(stream);
        stream->m_atServer.reset();
    } else {
        m_streams.insert(stream);
        if (stream->m_atServer)
            stream->m_atServer->setPaused(stream->m_state == SoundStream::State::Paused);
        else if (m_state == State::Ready)
            open(stream);
        else if (m_state != State::Connecting && (stream->m_state == SoundStream::State::Playing || m_pauseMs == 0))
            attempt();
    }
    if (m_state == State::Waiting && !isWanted()) {
        m_retry.stop();
        m_state = State::Idle;
    }
}

void SoundConnection::open(SoundStream *stream)
{
    stream->m_atServer = m_server->open(stream->m_name, stream->m_source, stream->m_state == SoundStream::State::Paused);
}

// m_pauseMs is 0 until an attempt has failed, and again after a connection that lasted.
bool SoundConnection::isWanted() const
{
    return std::any_of(m_streams.begin(), m_streams.end(), [this](const SoundStream *stream) {
        return stream->m_state == SoundStream::State::Playing || m_pauseMs == 0;
    });
}

void SoundConnection::attempt()
{
    m_retry.stop();
    m_state = State::Connecting;
    m_server->connectToServer();
}

void SoundConnection::onReady()
{
    m_state = State::Ready;
    m_readyFor.start();
    if (std::exchange(m_said, false))
        qInfo("ruya-sound: the sound server is there again");
    for (SoundStream *stream : std::as_const(m_streams))
        open(stream);
}

void SoundConnection::onFailed(const QString &why)
{
    if (!std::exchange(m_said, true))
        qWarning("ruya-sound: no sound server: %s", qPrintable(why));
    for (SoundStream *stream : std::as_const(m_streams)) {
        if (std::exchange(stream->m_atServer, nullptr))
            stream->m_source->lost();
    }
    m_server->disconnectFromServer();
    if (m_state == State::Ready && m_readyFor.elapsed() >= scaled(LongestPauseMs))
        m_pauseMs = 0;
    if (!isWanted()) {
        m_state = State::Idle;
        return;
    }
    m_state = State::Waiting;
    m_retry.start(scaled(m_pauseMs));
    m_pauseMs = std::clamp(m_pauseMs * 2, FirstPauseMs, LongestPauseMs);
}

SoundStream::SoundStream(std::shared_ptr<SoundConnection> connection, const QString &name,
                         std::shared_ptr<SoundSource> source)
    : m_connection(std::move(connection))
    , m_name(name)
    , m_source(std::move(source))
{
}

SoundStream::~SoundStream()
{
    close();
}

void SoundStream::setState(State state)
{
    if (m_state == state)
        return;
    m_state = state;
    m_connection->follow(this);
}

void SoundStream::wake()
{
    if (m_atServer)
        m_atServer->wake();
}

bool SoundStream::isDrained() const
{
    return !m_atServer || m_atServer->isDrained();
}
