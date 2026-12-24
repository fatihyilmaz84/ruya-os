#pragma once

#include <QObject>
#include <QString>

#include <functional>
#include <memory>

class SoundSource;

// The sound server as SoundConnection sees it (RUY-2201): one connection and the streams on it. The real one is
// openSoundServer()'s, PulseServer.cpp on Linux and SinkServer.cpp elsewhere; the tests have one that refuses and dies.
class SoundServer : public QObject
{
    Q_OBJECT

public:
    using Opener = std::function<std::unique_ptr<SoundServer>()>;

    // One stream; its destruction ends it, and nothing reads the source after that.
    class Stream
    {
    public:
        virtual ~Stream() = default;
        // Paused, it stays at the server, which has nothing to play and may let the output sleep.
        virtual void setPaused(bool paused) = 0;
        // The source has sound again after it gave less than it was asked for: the server gets it now.
        virtual void wake() = 0;
        // Whether the server has played all it read.
        virtual bool isDrained() const = 0;
    };

    // Answers with ready() or failed(), never before it returns.
    virtual void connectToServer() = 0;
    // Ends the connection, or the attempt; no signal follows. The streams are gone before this is called.
    virtual void disconnectFromServer() = 0;
    // On a ready connection, to the default output, wherever that goes. A stream that does not open is a failed().
    virtual std::unique_ptr<Stream> open(const QString &name, const std::shared_ptr<SoundSource> &source, bool paused) = 0;

signals:
    void ready();
    void failed(const QString &why);        // the attempt, or the connection; it is over
};

std::unique_ptr<SoundServer> openSoundServer();
