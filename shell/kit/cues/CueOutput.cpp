#include "CueOutput.h"

#include "CueFile.h"

#include <utility>

std::shared_ptr<CueOutput> CueOutput::shared(const SoundServer::Opener &opener)
{
    static std::weak_ptr<CueOutput> current;
    std::shared_ptr<CueOutput> output = current.lock();
    if (!output) {
        output = std::make_shared<CueOutput>(SoundConnection::shared(opener));
        current = output;
    }
    return output;
}

CueOutput::CueOutput(std::shared_ptr<SoundConnection> connection, int checkMs)
    : m_stream(std::move(connection), QStringLiteral("UI sounds"), m_mixer)
{
    m_check.setSingleShot(true);
    m_check.setInterval(checkMs);
    connect(&m_check, &QTimer::timeout, this, &CueOutput::check);
    m_reader.setMaxThreadCount(1);
    m_stream.pause();
}

CueOutput::~CueOutput()
{
    m_reader.clear();
    m_reader.waitForDone();         // a reader's last answer is posted to this object, and goes with it
}

int CueOutput::addCue(const QString &path)
{
    const int id = ++m_lastId;
    m_reading.insert(id, {});
    m_reader.start([this, id, path] {
        QString why;
        CueFile::Wav wav;
        CueMixer::Samples samples;
        if (CueFile::read(path, &wav, &why))
            samples = std::make_shared<const QList<float>>(CueFile::stereo(wav));
        else
            qWarning("ruya-cues: UI sound %s not played: %s", qPrintable(path), qPrintable(why));
        QMetaObject::invokeMethod(this, [this, id, samples] { onRead(id, samples); }, Qt::QueuedConnection);
    });
    return id;
}

void CueOutput::removeCue(int id)
{
    m_reading.remove(id);
    m_cues.remove(id);
}

void CueOutput::onRead(int id, const CueMixer::Samples &samples)
{
    if (!m_reading.contains(id))
        return;                     // removed since
    const QList<Asked> asked = m_reading.take(id);
    if (!samples)
        return;
    m_cues.insert(id, samples);
    for (const Asked &one : asked)
        sound(samples, one);
}

void CueOutput::play(int id, float gain)
{
    const Asked asked{gain, QDeadlineTimer(LateMs)};
    if (const auto reading = m_reading.find(id); reading != m_reading.end())
        reading->append(asked);
    else if (const CueMixer::Samples samples = m_cues.value(id))
        sound(samples, asked);
}

void CueOutput::sound(const CueMixer::Samples &samples, const Asked &asked)
{
    m_mixer->add(samples, asked.gain, asked.startBy);
    m_stream.play();
    m_stream.wake();
    if (!m_check.isActive())
        m_check.start();
}

void CueOutput::check()
{
    const qint64 pulled = m_mixer->pulled();
    const bool progress = std::exchange(m_pulled, pulled) != pulled;
    if (!m_mixer->isActive() && m_stream.isDrained()) {
        m_stalls = 0;
        if (!progress) {            // silent for a whole interval
            m_stream.pause();
            return;
        }
    } else if (progress) {
        m_stalls = 0;
    } else if (++m_stalls >= StallChecks) {
        m_stalls = 0;
        m_stream.close();           // what the output holds goes with it
        m_mixer->clear();
        m_stream.pause();
        return;
    }
    m_check.start();
}
