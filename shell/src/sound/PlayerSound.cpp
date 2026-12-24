#include "PlayerSound.h"

#include "SoundConnection.h"
#include "SoundQueue.h"

#include <QAudioBuffer>

PlayerSound::PlayerSound(QObject *parent)
    : QObject(parent)
{
}

PlayerSound::~PlayerSound()
{
    detach();
}

void PlayerSound::setPlayer(QObject *player)
{
    if (m_player == player)
        return;
    if (m_player)
        m_player->disconnect(this);
    detach();
    m_player = qobject_cast<QMediaPlayer *>(player);
    if (m_player)
        connect(m_player, &QMediaPlayer::playbackStateChanged, this, &PlayerSound::follow);
    attach();
    emit playerChanged();
}

void PlayerSound::componentComplete()
{
    m_complete = true;
    attach();
}

void PlayerSound::setVolume(qreal volume)
{
    volume = qBound(0.0, volume, 1.0);
    if (qFuzzyCompare(m_volume + 1.0, volume + 1.0))
        return;
    m_volume = volume;
    if (m_queue)
        m_queue->setGain(float(m_volume));
    emit volumeChanged();
}

void PlayerSound::setMuted(bool muted)
{
    if (m_muted == muted)
        return;
    m_muted = muted;
    detach();
    attach();
    emit mutedChanged();
}

// The player first: it waits for its decoder's thread, which may be in the output (Qt's own destructor of the output
// does not find the player, 6.11.3).
void PlayerSound::detach()
{
    if (m_player && m_decoded)
        m_player->setAudioBufferOutput(nullptr);
    m_decoded.reset();
    m_stream.reset();
    m_queue.reset();
}

// Before the player plays: one that starts without an output has no sound until it starts again (Qt 6.11.3).
void PlayerSound::attach()
{
    if (m_complete && m_player && !m_muted) {
        m_queue = std::make_shared<SoundQueue>();
        m_queue->setGain(float(m_volume));
        m_stream = std::make_unique<SoundStream>(SoundConnection::shared(), m_name, m_queue);
        QAudioFormat format;
        format.setSampleRate(SoundQueue::SampleRate);
        format.setChannelCount(SoundQueue::Channels);
        format.setSampleFormat(QAudioFormat::Float);
        m_decoded = std::make_unique<QAudioBufferOutput>(format);
        // On the decoder's thread, so that a busy GUI thread never breaks up the sound; the queue is held by the
        // connection too, not by this object alone.
        connect(m_decoded.get(), &QAudioBufferOutput::audioBufferReceived, m_decoded.get(),
                [queue = m_queue](const QAudioBuffer &buffer) {
                    queue->push(buffer.constData<float>(), buffer.frameCount(),
                                std::chrono::microseconds(buffer.startTime()), std::chrono::steady_clock::now());
                }, Qt::DirectConnection);
        m_player->setAudioBufferOutput(m_decoded.get());
    }
    follow();
}

void PlayerSound::follow()
{
    if (!m_stream)
        return;
    const bool playing = m_player->playbackState() == QMediaPlayer::PlayingState;
    m_queue->setOpen(playing);
    playing ? m_stream->play() : m_stream->close();
}
