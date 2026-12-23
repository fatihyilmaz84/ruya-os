#include "CueWorker.h"

#include "SoundThemeCheck.h"

#include <algorithm>

namespace {
// What the sink may hold ahead: a second cue starts at most this much after it is asked for.
constexpr int BufferMs = 40;
// How long the stream stays open after the last cue's end: longer than BufferMs plus the output's own latency,
// so suspending never cuts a cue's tail.
constexpr int RestMs = 500;

QAudioFormat cueFormat()
{
    QAudioFormat format;
    format.setSampleRate(SoundTheme::CueSampleRate);
    format.setChannelCount(CueMixer::Channels);
    format.setSampleFormat(QAudioFormat::Float);
    return format;
}
} // namespace

CueWorker::CueWorker()
{
    m_rest.setSingleShot(true);
    connect(&m_rest, &QTimer::timeout, this, [this] {
        if (m_sink)
            m_sink->suspend();
    });
}

CueWorker::~CueWorker()
{
    close();
}

void CueWorker::setDevice(const QAudioDevice &device)
{
    if (m_sink && device == m_device)
        return;
    close();
    m_device = device;
    open();
}

void CueWorker::setCue(int id, const QString &path)
{
    m_cues.remove(id);
    if (path.isEmpty())
        return;
    QString why;
    QList<float> samples = SoundTheme::readCue(path, &why);
    if (samples.isEmpty()) {
        qWarning("ruya-shell: UI sound %s not played: %s", qPrintable(path), qPrintable(why));
        return;
    }
    m_cues.insert(id, std::make_shared<const QList<float>>(std::move(samples)));
}

void CueWorker::play(int id, float gain, QDeadlineTimer startBy)
{
    const CueMixer::Samples samples = m_cues.value(id);
    if (!samples)
        return;
    if (m_sink && m_sink->state() == QAudio::StoppedState) {     // the sound server went away
        close();
        open();
    }
    if (!m_sink)
        return;
    m_mixer.add(samples, gain, startBy);
    m_sink->resume();
    emit m_mixer.readyRead();       // the sink reads at once, not at its next period
    const int cueMs = int(samples->size() / CueMixer::Channels * 1000 / SoundTheme::CueSampleRate);
    m_rest.start(std::max(m_rest.remainingTime(), cueMs + RestMs));
}

void CueWorker::open()
{
    if (m_device.isNull())
        return;                     // no output at all: silent until one appears
    const QAudioFormat format = cueFormat();
    if (!m_device.isFormatSupported(format)) {
        qWarning("ruya-shell: UI sounds are off: %s takes no 48 kHz stereo", qPrintable(m_device.description()));
        return;
    }
    m_sink = std::make_unique<QAudioSink>(m_device, format);
    m_sink->setBufferSize(format.bytesForDuration(BufferMs * 1000));
    m_sink->start(&m_mixer);
    if (m_sink->error() != QAudio::NoError) {
        qWarning("ruya-shell: UI sounds are off: the output did not open (error %d)", int(m_sink->error()));
        close();
        return;
    }
    m_sink->suspend();
}

void CueWorker::close()
{
    m_rest.stop();
    if (!m_sink)
        return;
    m_sink->reset();
    m_sink.reset();
}
