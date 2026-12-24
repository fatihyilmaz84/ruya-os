#pragma once

#include "SoundQueue.h"
#include "SoundServer.h"

#include <QElapsedTimer>
#include <QHash>
#include <QObject>
#include <QString>
#include <QTimer>

#include <memory>

class SoundStream;

// The process's own connection to the sound server (ADR-015 A4.3, second amendment; RUY-2201). It exists because Qt's
// does not survive the server: after a restart QAudioSink::start() aborts the process (Qt 6.11.3,
// `pa_context_get_state: Assertion 'c' failed`), and Qt has no public way to ask. So Qt decodes, and SoundStream plays.
//
// A connection that fails is made again: at once, then after 250 ms, doubling to 5 s, for as long as a stream
// plays. A stream that starts to play tries at once. Everything here is on the thread it was made on.
class SoundConnection : public QObject
{
    Q_OBJECT

public:
    static constexpr int FirstPauseMs = 250;
    static constexpr int LongestPauseMs = 5000;     // and how long a connection must have lasted to start again at once

    // The process's one connection, made on first use (with `opener`) and gone with its last user.
    static std::shared_ptr<SoundConnection> shared(const SoundServer::Opener &opener = openSoundServer);

    // `pauseScale` shortens the pauses (tests).
    explicit SoundConnection(const SoundServer::Opener &opener, double pauseScale = 1.0);
    ~SoundConnection() override;

    // How long after the last failure the next attempt comes, -1 when none is waiting (tests).
    int pauseMs() const { return m_retry.isActive() ? m_retry.interval() : -1; }

private:
    friend class SoundStream;
    enum class State { Idle, Waiting, Connecting, Ready };

    void play(SoundStream *stream);
    void end(SoundStream *stream);
    void attempt();
    void onReady();
    void onFailed(const QString &why);
    int scaled(int ms) const { return int(ms * m_pauseScale); }

    const double m_pauseScale;
    std::unique_ptr<SoundServer> m_server;
    QHash<SoundStream *, std::shared_ptr<SoundServer::Stream>> m_playing;   // null while there is no connection
    State m_state = State::Idle;
    QTimer m_retry{this};
    QElapsedTimer m_readyFor;
    int m_pauseMs = 0;                      // before the next attempt
    bool m_said = false;                    // the loss is in the log
};

// One source's stream. It exists at the server only while it plays, so nothing is open for a silent source.
class SoundStream
{
public:
    // `name` is what a mixer shows.
    SoundStream(std::shared_ptr<SoundConnection> connection, const QString &name);
    ~SoundStream();

    void setPlaying(bool playing);          // off: what waits is dropped
    // Where the decoder puts the sound; it may outlive the stream.
    const std::shared_ptr<SoundQueue> &queue() const { return m_queue; }
    const QString &name() const { return m_name; }

private:
    Q_DISABLE_COPY(SoundStream)

    const std::shared_ptr<SoundConnection> m_connection;
    const std::shared_ptr<SoundQueue> m_queue = std::make_shared<SoundQueue>();
    const QString m_name;
};
