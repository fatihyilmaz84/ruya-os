#pragma once

#include <QObject>

#include <functional>
#include <memory>

class QAudioDevice;
class QIODevice;

// The audio output as CueWorker sees it: a stream that reads the mixer into a small buffer of its own and plays
// from there. A stream is made suspended. The real one is openCueStream()'s; the tests have one that stalls.
class CueStream : public QObject
{
    Q_OBJECT

public:
    using Opener = std::function<std::unique_ptr<CueStream>(const QAudioDevice &, QIODevice *)>;

    virtual void resume() = 0;
    virtual void suspend() = 0;
    // Whether the output has taken everything the stream read.
    virtual bool isDrained() const = 0;
    // Off: what the stream holds, and what it reads from now on, comes out as silence.
    virtual void setAudible(bool audible) = 0;

signals:
    void drained();
};

// A QAudioSink on `device`, reading `mixer`; null when there is no device or it does not open.
std::unique_ptr<CueStream> openCueStream(const QAudioDevice &device, QIODevice *mixer);
