#pragma once

#include "CueMixer.h"

#include <QObject>

#include <functional>
#include <memory>

class QAudioDevice;

// The audio output as CueWorker sees it: a stream that reads its mixer into a small buffer of its own and plays
// from there. A stream is made suspended. The real one is openCueStream()'s; the tests have one that stalls.
//
// Each stream has its own mixer, which outlives the subclass's reader and dies with the stream: never start a
// second QAudioSink on a QIODevice an earlier one used, because Qt (6.11.3, PulseAudio) leaves its readyRead
// connection behind, with a pointer to the freed stream.
class CueStream : public QObject
{
    Q_OBJECT

public:
    using Opener = std::function<std::unique_ptr<CueStream>(const QAudioDevice &)>;

    CueMixer &mixer() { return m_mixer; }

    virtual void resume() = 0;
    virtual void suspend() = 0;
    // Whether the output has taken everything the stream read.
    virtual bool isDrained() const = 0;
    // Off: what the stream holds, and what it reads from now on, comes out as silence.
    virtual void setAudible(bool audible) = 0;

signals:
    void drained();
    // The output ended with an error. The stream is not used again, only deleted, and not from this signal: Qt
    // (6.11.3, QPlatformAudioSinkStream's handleIOError) has freed its own stream under the sink, and the mixer's
    // next readyRead would run into it through the connection the note above describes.
    void failed();

private:
    CueMixer m_mixer{this};
};

// A QAudioSink on `device`; null when there is no device or it does not open.
std::unique_ptr<CueStream> openCueStream(const QAudioDevice &device);
