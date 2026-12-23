#include "SoundCue.h"

#include "CueOutput.h"

#include <QQmlFile>

namespace {
int nextId()
{
    static int id = 0;
    return ++id;
}
} // namespace

SoundCue::SoundCue(QObject *parent)
    : QObject(parent)
    , m_id(nextId())
{
}

SoundCue::~SoundCue()
{
    if (m_output)
        m_output->setCue(m_id, QString());
}

void SoundCue::setSource(const QUrl &source)
{
    if (m_source == source)
        return;
    m_source = source;
    load();
    emit sourceChanged();
}

void SoundCue::setVolume(qreal volume)
{
    volume = qBound(0.0, volume, 1.0);
    if (qFuzzyCompare(m_volume + 1.0, volume + 1.0))
        return;
    m_volume = volume;
    emit volumeChanged();
}

void SoundCue::setMuted(bool muted)
{
    if (m_muted == muted)
        return;
    m_muted = muted;
    load();
    emit mutedChanged();
}

void SoundCue::componentComplete()
{
    m_complete = true;
    load();
}

void SoundCue::play()
{
    if (m_output && m_volume > 0)
        m_output->play(m_id, float(m_volume));
}

void SoundCue::load()
{
    if (!m_complete)
        return;
    const QString path = m_muted ? QString() : QQmlFile::urlToLocalFileOrQrc(m_source);
    if (path.isEmpty()) {
        if (m_output)
            m_output->setCue(m_id, QString());
        m_output.reset();
        return;
    }
    if (!m_output)
        m_output = CueOutput::shared();
    m_output->setCue(m_id, path);
}
