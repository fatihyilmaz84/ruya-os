#pragma once

#include "CueStream.h"

#include <QByteArray>
#include <QDataStream>
#include <QList>

#include <cstring>
#include <memory>
#include <utility>

// What the cue player's tests share (RUY-2198): tst_kitcues for the player's classes (shell/kit/cues) and the
// shell's test of its QML type (SoundCue, shell/tests/tst_main.cpp).

// A 16-bit PCM WAV file of these samples (interleaved).
inline QByteArray cueWav(const QList<qint16> &samples, quint16 channels, quint32 rate)
{
    QByteArray wav;
    QDataStream out(&wav, QIODevice::WriteOnly);
    out.setByteOrder(QDataStream::LittleEndian);
    const quint32 bytes = quint32(samples.size() * 2);
    out.writeRawData("RIFF", 4);
    out << quint32(36 + bytes);
    out.writeRawData("WAVEfmt ", 8);
    out << quint32(16) << quint16(1) << channels << rate << quint32(rate * channels * 2) << quint16(channels * 2) << quint16(16);
    out.writeRawData("data", 4);
    out << bytes;
    for (qint16 sample : samples)
        out << sample;
    return wav;
}

// An audio output for the tests: it holds up to 40 ms like the real one, and takes them only in serve(), so one
// that nobody serves is a sound server that does not answer. `heard` is what came out.
class FakeCueStream : public CueStream
{
public:
    static constexpr qint64 HoldBytes = 1920 * CueMixer::FrameBytes;

    // Connected as QAudioSink does it (Qt 6.11.3): in the mixer's name, never taken back. `ghostReads` counts
    // what reaches a stream that is gone; a real one would use freed memory there.
    explicit FakeCueStream(int *ghostReads = nullptr)
    {
        connect(&mixer(), &QIODevice::readyRead, &mixer(), [this, ghostReads, alive = std::weak_ptr<int>(m_alive)] {
            if (!alive.expired())
                fill();
            else if (ghostReads)
                ++*ghostReads;
        });
    }

    void resume() override { suspended = false; }
    void suspend() override { suspended = true; }
    bool isDrained() const override { ++drainedAsked; return m_held.isEmpty(); }
    void setAudible(bool on) override { audible = on; }

    void fail() { emit failed(); }          // as a QAudioSink whose server is gone

    void serve()
    {
        while (!suspended && !m_held.isEmpty()) {
            QList<float> out(m_held.size() / qsizetype(sizeof(float)));
            std::memcpy(out.data(), m_held.constData(), std::size_t(m_held.size()));
            for (const float sample : std::as_const(out))
                heard.append(audible ? sample : 0.0f);
            m_held.clear();
            fill();
        }
        emit drained();
    }

    bool suspended = true;
    bool audible = true;
    mutable int drainedAsked = 0;
    QList<float> heard;

private:
    void fill() { m_held += mixer().read(HoldBytes - m_held.size()); }

    const std::shared_ptr<int> m_alive = std::make_shared<int>(0);
    QByteArray m_held;
};
