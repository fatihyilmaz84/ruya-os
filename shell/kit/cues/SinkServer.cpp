// The sound output of a development host (Windows, macOS) through QAudioSink. Never on Linux: there Qt's sink aborts
// the process after a restart of the sound server (SoundConnection.h).
#include <QtGlobal>
#ifdef Q_OS_LINUX
#error "On Linux the sound goes through PulseServer.cpp"
#endif

#include "SoundServer.h"

#include "SoundSource.h"

#include <QAudioDevice>
#include <QAudioSink>
#include <QIODevice>
#include <QMediaDevices>

namespace {
class SourceDevice : public QIODevice
{
public:
    explicit SourceDevice(const std::shared_ptr<SoundSource> &source) : m_source(source) { open(ReadOnly | Unbuffered); }
    bool isSequential() const override { return true; }
    qint64 bytesAvailable() const override { return SoundSource::SampleRate * FrameBytes; }      // readData() says what there is

protected:
    qint64 readData(char *data, qint64 bytes) override
    {
        return FrameBytes
            * m_source->read(reinterpret_cast<float *>(data), bytes / FrameBytes, std::chrono::steady_clock::now());
    }
    qint64 writeData(const char *, qint64) override { return -1; }

private:
    static constexpr qint64 FrameBytes = SoundSource::Channels * sizeof(float);
    const std::shared_ptr<SoundSource> m_source;
};

class SinkStream : public SoundServer::Stream
{
public:
    SinkStream(const QAudioFormat &format, const std::shared_ptr<SoundSource> &source, bool paused)
        : m_device(source)
        , m_sink(QMediaDevices::defaultAudioOutput(), format)
    {
        m_sink.setBufferSize(format.bytesForDuration(40000));
        m_sink.start(&m_device);
        if (paused)
            m_sink.suspend();
    }
    ~SinkStream() override { m_sink.reset(); }

    void setPaused(bool paused) override { paused ? m_sink.suspend() : m_sink.resume(); }
    void wake() override { emit m_device.readyRead(); }
    bool isDrained() const override { return m_sink.bytesFree() >= m_sink.bufferSize(); }

private:
    // Outlives the sink that reads it, and is never another's: Qt (6.11.3) leaves its readyRead connection behind.
    SourceDevice m_device;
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

    std::unique_ptr<Stream> open(const QString &, const std::shared_ptr<SoundSource> &source, bool paused) override
    {
        QAudioFormat format;
        format.setSampleRate(SoundSource::SampleRate);
        format.setChannelCount(SoundSource::Channels);
        format.setSampleFormat(QAudioFormat::Float);
        return std::make_unique<SinkStream>(format, source, paused);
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
