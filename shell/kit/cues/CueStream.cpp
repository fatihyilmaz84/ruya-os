#include "CueStream.h"

#include "CueFile.h"

#include <QAudioDevice>
#include <QAudioSink>

namespace {
// What the sink may hold ahead: a second cue starts at most this much after it is asked for.
constexpr int BufferMs = 40;

class SinkStream : public CueStream
{
public:
    SinkStream(const QAudioDevice &device, const QAudioFormat &format)
        : m_sink(device, format)
    {
        connect(&m_sink, &QAudioSink::stateChanged, this, [this](QAudio::State state) {
            if (state == QAudio::IdleState)
                emit drained();
            else if (state == QAudio::StoppedState && m_sink.error() != QAudio::NoError)
                emit failed();
        });
        m_sink.setBufferSize(format.bytesForDuration(BufferMs * 1000));
        m_sink.start(&mixer());
        if (m_sink.error() == QAudio::NoError)
            m_sink.suspend();
    }
    ~SinkStream() override { m_sink.reset(); }

    QAudio::Error error() const { return m_sink.error(); }

    void resume() override { m_sink.resume(); }
    void suspend() override { m_sink.suspend(); }
    bool isDrained() const override { return m_sink.bytesFree() >= m_sink.bufferSize(); }
    void setAudible(bool audible) override { m_sink.setVolume(audible ? 1.0 : 0.0); }

private:
    QAudioSink m_sink;
};
} // namespace

// Known limit: a sound server that restarts leaves the stream dead, and Qt does not say so (the state does not
// change). The cues are then silent until the default output changes, as with QSoundEffect. Do not reopen here on
// a guess: until Qt has its connection back (it retries every 3 s), QAudioSink::start() aborts the process
// (`pa_context_get_state: Assertion 'c' failed`, Qt 6.11.3), and Qt has no public way to ask.
// CueOutput opens only when it is made and when Qt reports a changed output, and Qt reports that over a live
// connection; a server that dies in the moment between the report and the open still has that abort.
std::unique_ptr<CueStream> openCueStream(const QAudioDevice &device)
{
    if (device.isNull())
        return nullptr;             // no output at all: silent until one appears
    QAudioFormat format;
    format.setSampleRate(CueFile::SampleRate);
    format.setChannelCount(CueMixer::Channels);
    format.setSampleFormat(QAudioFormat::Float);
    if (!device.isFormatSupported(format)) {
        qWarning("ruya-cues: UI sounds are off: %s takes no 48 kHz stereo", qPrintable(device.description()));
        return nullptr;
    }
    auto stream = std::make_unique<SinkStream>(device, format);
    if (stream->error() != QAudio::NoError) {
        qWarning("ruya-cues: UI sounds are off: the output did not open (error %d)", int(stream->error()));
        return nullptr;
    }
    return stream;
}
