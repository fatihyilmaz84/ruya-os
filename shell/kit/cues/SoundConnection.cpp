#include "SoundConnection.h"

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
    m_playing.clear();
    m_server->disconnectFromServer();
}

void SoundConnection::play(SoundStream *stream)
{
    if (m_playing.contains(stream))
        return;
    m_playing.insert(stream, nullptr);
    if (m_state == State::Ready)
        m_playing[stream] = m_server->open(stream->name(), stream->queue());
    else if (m_state != State::Connecting)
        attempt();
}

void SoundConnection::end(SoundStream *stream)
{
    m_playing.remove(stream);
    if (m_playing.isEmpty() && m_state == State::Waiting) {
        m_retry.stop();
        m_state = State::Idle;
    }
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
    for (auto it = m_playing.begin(); it != m_playing.end(); ++it)
        it.value() = m_server->open(it.key()->name(), it.key()->queue());
}

void SoundConnection::onFailed(const QString &why)
{
    if (!std::exchange(m_said, true))
        qWarning("ruya-sound: no sound server: %s", qPrintable(why));
    for (auto &stream : m_playing)
        stream.reset();
    m_server->disconnectFromServer();
    if (m_state == State::Ready && m_readyFor.elapsed() >= scaled(LongestPauseMs))
        m_pauseMs = 0;
    if (m_playing.isEmpty()) {
        m_state = State::Idle;
        return;
    }
    m_state = State::Waiting;
    m_retry.start(scaled(m_pauseMs));
    m_pauseMs = std::clamp(m_pauseMs * 2, FirstPauseMs, LongestPauseMs);
}

SoundStream::SoundStream(std::shared_ptr<SoundConnection> connection, const QString &name)
    : m_connection(std::move(connection))
    , m_name(name)
{
}

SoundStream::~SoundStream()
{
    setPlaying(false);
}

void SoundStream::setPlaying(bool playing)
{
    m_queue->setOpen(playing);
    if (playing)
        m_connection->play(this);
    else
        m_connection->end(this);
}
