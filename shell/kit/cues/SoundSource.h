#pragma once

#include <QtGlobal>

#include <chrono>

// What a stream of the sound server's plays (RUY-2220): the decoded sound of a player (SoundQueue) or the UI cues
// (CueMixer), 48 kHz interleaved float stereo. The server reads it on a thread of its own.
class SoundSource
{
public:
    static constexpr int SampleRate = 48000;
    static constexpr int Channels = 2;
    using Time = std::chrono::steady_clock::time_point;

    virtual ~SoundSource() = default;

    // Fills `out` with up to `frames` that play from now on, and says how many. Fewer than asked: there is no more
    // now. The server may ask again at any time, and is sure to after the stream's wake().
    virtual qint64 read(float *out, qint64 frames, Time now) = 0;
    // The server is gone, and with it what it had read. Another stream may read on.
    virtual void lost() {}
};
