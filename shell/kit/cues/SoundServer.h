#pragma once

#include <QObject>
#include <QString>

#include <functional>
#include <memory>

class SoundQueue;

// The sound server as SoundConnection sees it (RUY-2201): one connection and the streams on it. The real one is
// openSoundServer()'s, PulseServer.cpp on Linux and SinkServer.cpp elsewhere; the tests have one that refuses and dies.
class SoundServer : public QObject
{
    Q_OBJECT

public:
    using Opener = std::function<std::unique_ptr<SoundServer>()>;

    // One stream, playing from the moment it is made; its destruction ends it.
    class Stream
    {
    public:
        virtual ~Stream() = default;
    };

    // Answers with ready() or failed(), never before it returns.
    virtual void connectToServer() = 0;
    // Ends the connection, or the attempt; no signal follows. The streams are gone before this is called.
    virtual void disconnectFromServer() = 0;
    // On a ready connection, to the default output, wherever that goes. A stream that does not open is a failed().
    virtual std::unique_ptr<Stream> open(const QString &name, const std::shared_ptr<SoundQueue> &queue) = 0;

signals:
    void ready();
    void failed(const QString &why);        // the attempt, or the connection; it is over
};

std::unique_ptr<SoundServer> openSoundServer();
