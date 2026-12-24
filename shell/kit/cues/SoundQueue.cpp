#include "SoundQueue.h"

#include <algorithm>

namespace {
qint64 framesOf(std::chrono::nanoseconds time)
{
    return time.count() * SoundQueue::SampleRate / std::nano::den;
}

std::chrono::nanoseconds timeOf(qint64 frames)
{
    return std::chrono::nanoseconds(frames * std::nano::den / SoundQueue::SampleRate);
}

// How long after it came a sample plays, for a server that asks for `block` frames at a time.
qint64 leadFor(qint64 block)
{
    return std::max(framesOf(SoundQueue::MinLead), block + framesOf(SoundQueue::Margin));
}
} // namespace

void SoundQueue::setOpen(bool open)
{
    const std::lock_guard lock(m_mutex);
    m_open = open;
    clearLocked();
}

void SoundQueue::clear()
{
    const std::lock_guard lock(m_mutex);
    clearLocked();
}

void SoundQueue::clearLocked()
{
    m_samples.clear();
    m_head = 0;
    m_playing = false;
}

void SoundQueue::dropLocked(qint64 frames)
{
    m_head += std::size_t(frames * Channels);
    m_came += std::chrono::duration_cast<Time::duration>(timeOf(frames));
}

void SoundQueue::push(const float *samples, qint64 frames, std::chrono::microseconds start, Time now)
{
    const std::lock_guard lock(m_mutex);
    if (!m_open || frames <= 0)
        return;
    if (std::chrono::abs(start - m_end) > Jump)
        clearLocked();
    m_end = start + std::chrono::duration_cast<std::chrono::microseconds>(timeOf(frames));

    // What should wait: at a read all but the block of it, and more with the time since.
    const qint64 lead = leadFor(m_block);
    const qint64 due = m_playing ? lead - m_block + std::min(framesOf(now - m_lastRead), 2 * m_block) : lead;
    if (waitingLocked() > due + framesOf(Slack))
        dropLocked(waitingLocked() - due);
    if (!m_playing && waitingLocked() == 0)
        m_came = now;
    m_samples.erase(m_samples.begin(), m_samples.begin() + std::ptrdiff_t(m_head));
    m_head = 0;
    m_samples.insert(m_samples.end(), samples, samples + frames * Channels);
}

qint64 SoundQueue::read(float *out, qint64 frames, Time now)
{
    const std::lock_guard lock(m_mutex);
    m_block = frames;
    m_lastRead = now;
    qint64 silent = 0;
    if (!m_playing && waitingLocked() > 0) {
        silent = framesOf(m_came - now) + leadFor(frames);
        if (silent < 0)             // the server came late: go on where the sound would be now
            dropLocked(std::min(-silent, waitingLocked()));
        silent = std::clamp<qint64>(silent, 0, frames);
        m_playing = silent < frames && waitingLocked() > 0;
        m_gainNow = m_gain;
    }
    const qint64 played = m_playing ? std::min(frames - silent, waitingLocked()) : 0;
    std::fill(out, out + frames * Channels, 0.0f);
    const float target = m_gain;
    const float step = (target - m_gainNow) / float(std::max<qint64>(frames, 1));
    const float *in = m_samples.data() + m_head;
    for (qint64 i = 0; i < played; ++i) {
        const float gain = m_gainNow + step * float(silent + i + 1);
        for (int c = 0; c < Channels; ++c)
            out[(silent + i) * Channels + c] = in[i * Channels + c] * gain;
    }
    m_gainNow = target;
    m_head += std::size_t(played * Channels);
    if (silent + played < frames)
        m_playing = false;          // ran empty
    return frames;
}

qint64 SoundQueue::waiting() const
{
    const std::lock_guard lock(m_mutex);
    return waitingLocked();
}
