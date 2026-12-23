#pragma once

#include <QObject>
#include <QQmlEngine>
#include <QQmlParserStatus>
#include <QUrl>

#include <memory>

class CueOutput;

// One UI cue for QML (SoundPlayer.qml): a WAV file the sound theme checker accepts, read ahead and played
// through the shell's one cue stream (CueOutput, which says why this is not QtMultimedia's SoundEffect).
// Each play() sounds over the ones before it, at the volume of that moment. A muted cue does nothing and opens
// no output.
class SoundCue : public QObject, public QQmlParserStatus
{
    Q_OBJECT
    QML_ELEMENT
    Q_INTERFACES(QQmlParserStatus)

    Q_PROPERTY(QUrl source READ source WRITE setSource NOTIFY sourceChanged)
    Q_PROPERTY(qreal volume READ volume WRITE setVolume NOTIFY volumeChanged)     // linear, 0..1
    Q_PROPERTY(bool muted READ isMuted WRITE setMuted NOTIFY mutedChanged)

public:
    explicit SoundCue(QObject *parent = nullptr);
    ~SoundCue() override;

    QUrl source() const { return m_source; }
    void setSource(const QUrl &source);
    qreal volume() const { return m_volume; }
    void setVolume(qreal volume);
    bool isMuted() const { return m_muted; }
    void setMuted(bool muted);

    Q_INVOKABLE void play();

    void classBegin() override { m_complete = false; }
    void componentComplete() override;

signals:
    void sourceChanged();
    void volumeChanged();
    void mutedChanged();

private:
    void load();

    int m_id = 0;                            // CueOutput's, 0 without a cue
    QUrl m_source;
    qreal m_volume = 1.0;
    bool m_muted = false;
    bool m_complete = true;
    std::shared_ptr<CueOutput> m_output;     // held while there is something to play
};
