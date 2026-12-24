#pragma once

#include "SoundServer.h"

#include <QElapsedTimer>
#include <QObject>
#include <QSet>
#include <QString>
#include <QTimer>

#include <memory>

class SoundSource;
class SoundStream;

// The process's own connection to the sound server (ADR-015 A4.3, second amendment; RUY-2201). It exists because Qt's
// does not survive the server: after a restart QAudioSink::start() aborts the process (Qt 6.11.3,
// `pa_context_get_state: Assertion 'c' failed`), and Qt has no public way to ask. So Qt decodes, and SoundStream plays.
//
// A connection that fails is made again: at once, then after 250 ms, doubling to 5 s, for as long as a stream
// plays. A stream that starts to play tries at once. Paused streams alone ask only once more, at once, so that the
// stream is there before the next sound; after that they wait for one that plays. Everything here is on the thread
// it was made on.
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

    void follow(SoundStream *stream);       // its state changed
    void open(SoundStream *stream);
    bool isWanted() const;
    void attempt();
    void onReady();
    void onFailed(const QString &why);
    int scaled(int ms) const { return int(ms * m_pauseScale); }

    const double m_pauseScale;
    std::unique_ptr<SoundServer> m_server;
    QSet<SoundStream *> m_streams;          // that play or are paused
    State m_state = State::Idle;
    QTimer m_retry{this};
    QElapsedTimer m_readyFor;
    int m_pauseMs = 0;                      // before the next attempt
    bool m_said = false;                    // the loss is in the log
};

// One source's stream. Closed (as made), it is not at the server; paused, it is there and starts at once.
class SoundStream
{
public:
    // `name` is what a mixer shows.
    SoundStream(std::shared_ptr<SoundConnection> connection, const QString &name, std::shared_ptr<SoundSource> source);
    ~SoundStream();

    void play() { setState(State::Playing); }
    void pause() { setState(State::Paused); }
    void close() { setState(State::Closed); }

    // As SoundServer::Stream's. Without a server there is nothing to wake, and nothing it still has to play.
    void wake();
    bool isDrained() const;

private:
    Q_DISABLE_COPY(SoundStream)
    friend class SoundConnection;
    enum class State { Closed, Paused, Playing };

    void setState(State state);

    const std::shared_ptr<SoundConnection> m_connection;
    const QString m_name;
    const std::shared_ptr<SoundSource> m_source;
    State m_state = State::Closed;
    std::unique_ptr<SoundServer::Stream> m_atServer;    // null while closed, or without a connection
};
