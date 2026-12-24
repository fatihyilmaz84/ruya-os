#include "CueMixer.h"

#include <algorithm>
#include <utility>

void CueMixer::add(const Samples &samples, float gain, QDeadlineTimer startBy)
{
    if (!samples || samples->size() < Channels)
        return;
    const std::lock_guard lock(m_mutex);
    if (m_voices.size() >= MaxVoices)
        m_voices.removeFirst();
    m_voices.append({samples, gain, 0, startBy});
}

void CueMixer::clear()
{
    const std::lock_guard lock(m_mutex);
    m_voices.clear();
}

void CueMixer::lost()
{
    const std::lock_guard lock(m_mutex);
    m_voices.removeIf([](const Voice &voice) { return voice.at > 0; });
}

bool CueMixer::isActive() const
{
    const std::lock_guard lock(m_mutex);
    return !m_voices.isEmpty();
}

qint64 CueMixer::pulled() const
{
    const std::lock_guard lock(m_mutex);
    return m_pulled;
}

void CueMixer::dropLate()
{
    if (m_voices.isEmpty())
        return;
    const Voice newest = m_voices.takeLast();
    m_voices.removeIf([](const Voice &voice) { return voice.at == 0 && voice.startBy.hasExpired(); });
    m_voices.append(newest);
}

qint64 CueMixer::read(float *out, qint64 frames, Time)
{
    const std::lock_guard lock(m_mutex);
    dropLate();
    qsizetype count = 0;            // samples: as many as the longest cue has
    for (const Voice &voice : std::as_const(m_voices))
        count = std::max(count, voice.samples->size() - voice.at);
    count = std::min(count / Channels, qsizetype(frames)) * Channels;
    std::fill(out, out + count, 0.0f);
    for (Voice &voice : m_voices) {
        const qsizetype n = std::min(count, voice.samples->size() - voice.at);
        const float *from = voice.samples->constData() + voice.at;
        for (qsizetype i = 0; i < n; ++i)
            out[i] += from[i] * voice.gain;
        voice.at += n;
    }
    for (qsizetype i = 0; i < count; ++i)
        out[i] = std::clamp(out[i], -1.0f, 1.0f);
    m_voices.removeIf([](const Voice &voice) { return voice.samples->size() - voice.at < Channels; });
    m_pulled += count / Channels;
    return count / Channels;
}
