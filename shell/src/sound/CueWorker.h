#pragma once

#include "CueMixer.h"

#include <QAudioDevice>
#include <QAudioSink>
#include <QDeadlineTimer>
#include <QHash>
#include <QTimer>

#include <memory>

// CueOutput's half on the thread "ruya-cues": every member is used on that thread only.
class CueWorker : public QObject
{
    Q_OBJECT

public:
    CueWorker();
    ~CueWorker() override;

    void setDevice(const QAudioDevice &device);
    void setCue(int id, const QString &path);
    void play(int id, float gain, QDeadlineTimer startBy);

private:
    void open();
    void close();

    QHash<int, CueMixer::Samples> m_cues;
    QAudioDevice m_device;
    CueMixer m_mixer{this};
    QTimer m_rest{this};                    // suspends the stream when nothing sounds any more
    std::unique_ptr<QAudioSink> m_sink;     // reads m_mixer, so it goes first
};
