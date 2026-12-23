#include "CueWorker.h"

#include "SoundThemeCheck.h"

#include <utility>

CueWorker::CueWorker(CueStream::Opener opener, int checkMs)
    : m_opener(std::move(opener))
{
    m_check.setSingleShot(true);
    m_check.setInterval(checkMs);
    connect(&m_check, &QTimer::timeout, this, &CueWorker::check);
}

CueWorker::~CueWorker()
{
    close();
}

void CueWorker::setDevice(const QAudioDevice &device)
{
    if (m_stream && device == m_device)
        return;
    open(device);
}

void CueWorker::open(const QAudioDevice &device)
{
    close();
    m_device = device;
    m_stream = m_opener(m_device);
    if (m_stream) {
        // A stalled output that came back: check() makes it audible again and suspends it.
        connect(m_stream.get(), &CueStream::drained, this, [this] {
            if (m_stalled)
                m_check.start();
        });
    }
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
    if (!samples || !m_stream)
        return;
    if (m_stalled) {
        if (!m_stream->isDrained())
            return;                 // it would wait behind an old cue
        setStalled(false);
    }
    m_stream->mixer().add(samples, gain, startBy);
    m_stream->resume();
    emit m_stream->mixer().readyRead();       // the stream reads at once, not at its next period
    if (!m_check.isActive())
        m_check.start();
}

void CueWorker::check()
{
    if (!m_stream)
        return;
    CueMixer &mixer = m_stream->mixer();
    const bool progress = mixer.pulled() != m_pulled;
    m_pulled = mixer.pulled();
    if (m_stream->isDrained() && !mixer.isActive()) {
        m_stalls = 0;
        setStalled(false);
        if (!progress) {            // silent for a whole interval
            m_stream->suspend();
            return;
        }
    } else if (progress) {
        m_stalls = 0;
    } else if (++m_stalls >= StallChecks) {
        // It keeps running, silent, so that what it holds drains when the output comes back.
        mixer.clear();
        setStalled(true);
        return;
    }
    m_check.start();
}

void CueWorker::setStalled(bool stalled)
{
    if (m_stalled == stalled)
        return;
    m_stalled = stalled;
    m_stalls = 0;
    m_stream->setAudible(!stalled);
}

void CueWorker::close()
{
    m_check.stop();
    m_stream.reset();               // with its mixer: a cue cut off here does not go on at the next output
    m_pulled = 0;
    m_stalls = 0;
    m_stalled = false;
}
