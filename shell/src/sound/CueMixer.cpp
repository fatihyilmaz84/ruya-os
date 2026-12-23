#include "CueMixer.h"

#include <algorithm>
#include <cstring>

CueMixer::CueMixer(QObject *parent)
    : QIODevice(parent)
{
    // Unbuffered: QIODevice would otherwise read ahead, and a cue would wait behind what it holds.
    open(QIODevice::ReadOnly | QIODevice::Unbuffered);
}

void CueMixer::add(const Samples &samples, float gain, QDeadlineTimer startBy)
{
    if (!samples || samples->size() < Channels)
        return;
    if (m_voices.size() >= MaxVoices)
        m_voices.erase(m_voices.begin());
    m_voices.push_back({samples, gain, 0, startBy});
}

void CueMixer::dropLate()
{
    if (m_voices.empty())
        return;
    const auto newest = m_voices.end() - 1;
    m_voices.erase(std::remove_if(m_voices.begin(), newest,
                                  [](const Voice &v) { return v.at == 0 && v.startBy.hasExpired(); }),
                   newest);
}

qint64 CueMixer::bytesAvailable() const
{
    qsizetype longest = 0;
    for (const Voice &voice : m_voices)
        longest = std::max(longest, voice.samples->size() - voice.at);
    return longest / Channels * FrameBytes + QIODevice::bytesAvailable();
}

qint64 CueMixer::readData(char *data, qint64 maxSize)
{
    if (maxSize < FrameBytes)
        return 0;
    dropLate();
    const qint64 bytes = std::min(maxSize / FrameBytes * FrameBytes, CueMixer::bytesAvailable());
    if (bytes <= 0)
        return 0;
    const qsizetype count = bytes / qsizetype(sizeof(float));
    std::vector<float> mix(std::size_t(count), 0.0f);
    for (Voice &voice : m_voices) {
        const qsizetype n = std::min(count, voice.samples->size() - voice.at);
        const float *from = voice.samples->constData() + voice.at;
        for (qsizetype i = 0; i < n; ++i)
            mix[std::size_t(i)] += from[i] * voice.gain;
        voice.at += n;
    }
    for (float &sample : mix)
        sample = std::clamp(sample, -1.0f, 1.0f);
    std::memcpy(data, mix.data(), std::size_t(bytes));
    m_voices.erase(std::remove_if(m_voices.begin(), m_voices.end(),
                                  [](const Voice &v) { return v.samples->size() - v.at < Channels; }),
                   m_voices.end());
    m_pulled += bytes;
    return bytes;
}
