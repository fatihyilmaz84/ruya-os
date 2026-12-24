#pragma once

#include <QtGlobal>

#include <atomic>
#include <chrono>
#include <mutex>
#include <vector>

// The decoded sound of one source between the thread that decodes it and the thread that plays it (RUY-2201):
// 48 kHz float stereo. push() and read() come from two threads; the rest from any.
//
// The decoder hands each buffer over at its own time (Qt paces it by the same clock as the picture), so what waits
// here is how late the sound is. A buffer is played a fixed lead after it came: long enough for the largest block the
// server asks for, and for a late buffer. The lead is taken anew after a start, a jump or a gap. While it plays, the
// two clocks drift apart, and a server that misses a turn leaves a block behind; when more than Slack waits beyond
// what should, the oldest goes.
class SoundQueue
{
public:
    static constexpr int SampleRate = 48000;
    static constexpr int Channels = 2;
    using Time = std::chrono::steady_clock::time_point;

    static constexpr std::chrono::milliseconds MinLead{40};
    static constexpr std::chrono::milliseconds Margin{15};      // the lead beyond a block of the server's
    static constexpr std::chrono::milliseconds Slack{15};
    static constexpr std::chrono::milliseconds Jump{20};        // a buffer this far from where the last ended is another place

    // Closed (as made), it takes nothing and holds nothing.
    void setOpen(bool open);
    // Drops what waits; what comes next has its lead again.
    void clear();
    // Linear. read() goes there within one block, so a step never clicks.
    void setGain(float gain) { m_gain = gain; }

    // `start` is where the buffer belongs in its source.
    void push(const float *samples, qint64 frames, std::chrono::microseconds start, Time now);
    // Fills `out`, with silence where there is nothing to play.
    void read(float *out, qint64 frames, Time now);

    qint64 waiting() const;         // frames

private:
    void clearLocked();
    void dropLocked(qint64 frames);
    qint64 waitingLocked() const { return qint64(m_samples.size() - m_head) / Channels; }

    mutable std::mutex m_mutex;
    std::vector<float> m_samples;               // from m_head on
    std::size_t m_head = 0;
    std::chrono::microseconds m_end{0};         // where the last buffer ended in its source
    Time m_came;                                // when the oldest sample came; used until it plays
    qint64 m_block = 0;                         // frames the server asked for last, and when
    Time m_lastRead;
    bool m_open = false;
    bool m_playing = false;
    float m_gainNow = 0;
    std::atomic<float> m_gain{1.0f};
};
