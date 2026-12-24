// The sound output of a development host (Windows, macOS) through QAudioSink. Never on Linux: there Qt's sink aborts
// the process after a restart of the sound server (SoundConnection.h).
#include <QtGlobal>
#ifdef Q_OS_LINUX
#error "On Linux the sound goes through PulseServer.cpp"
#endif

#include "SoundServer.h"

#include "SoundQueue.h"

#include <QAudioDevice>
#include <QAudioSink>
#include <QIODevice>
#include <QMediaDevices>

namespace {
class QueueDevice : public QIODevice
{
public:
    explicit QueueDevice(const std::shared_ptr<SoundQueue> &queue) : m_queue(queue) { open(ReadOnly | Unbuffered); }
    bool isSequential() const override { return true; }
    qint64 bytesAvailable() const override { return SoundQueue::SampleRate * FrameBytes; }      // it never ends

protected:
    qint64 readData(char *data, qint64 bytes) override
    {
        const qint64 frames = bytes / FrameBytes;
        m_queue->read(reinterpret_cast<float *>(data), frames, std::chrono::steady_clock::now());
        return frames * FrameBytes;
    }
    qint64 writeData(const char *, qint64) override { return -1; }

private:
    static constexpr qint64 FrameBytes = SoundQueue::Channels * sizeof(float);
    const std::shared_ptr<SoundQueue> m_queue;
};

class SinkStream : public SoundServer::Stream
{
public:
    SinkStream(const QAudioFormat &format, const std::shared_ptr<SoundQueue> &queue)
        : m_device(queue)
        , m_sink(QMediaDevices::defaultAudioOutput(), format)
    {
        m_sink.setBufferSize(format.bytesForDuration(40000));
        m_sink.start(&m_device);
    }
    ~SinkStream() override { m_sink.reset(); }

private:
    QueueDevice m_device;                   // outlives the sink that reads it
    QAudioSink m_sink;
};

// "The server" is the default output: another one is a new connection.
class SinkServer : public SoundServer
{
public:
    SinkServer()
    {
        connect(&m_devices, &QMediaDevices::audioOutputsChanged, this, [this] {
            if (m_connected && QMediaDevices::defaultAudioOutput() != m_output)
                emit failed(QStringLiteral("the default output changed"));
        });
    }

    void connectToServer() override
    {
        m_connected = true;
        m_output = QMediaDevices::defaultAudioOutput();
        QMetaObject::invokeMethod(this, [this] {
            if (!m_connected)
                return;
            if (m_output.isNull())
                emit failed(QStringLiteral("no audio output"));
            else
                emit ready();
        }, Qt::QueuedConnection);
    }
    void disconnectFromServer() override { m_connected = false; }

    std::unique_ptr<Stream> open(const QString &, const std::shared_ptr<SoundQueue> &queue) override
    {
        QAudioFormat format;
        format.setSampleRate(SoundQueue::SampleRate);
        format.setChannelCount(SoundQueue::Channels);
        format.setSampleFormat(QAudioFormat::Float);
        return std::make_unique<SinkStream>(format, queue);
    }

private:
    QMediaDevices m_devices;
    QAudioDevice m_output;
    bool m_connected = false;
};
} // namespace

std::unique_ptr<SoundServer> openSoundServer()
{
    return std::make_unique<SinkServer>();
}
