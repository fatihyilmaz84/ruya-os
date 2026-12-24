#pragma once

#include <QAudioBufferOutput>
#include <QMediaPlayer>
#include <QObject>
#include <QPointer>
#include <QQmlEngine>
#include <QQmlParserStatus>
#include <QString>

#include <memory>

class SoundQueue;
class SoundStream;

// The sound of a MediaPlayer, in place of QtMultimedia's AudioOutput (RUY-2201): the player only decodes, and the
// shell plays it on its own connection to the sound server (SoundConnection, which says why). There is a stream
// at the server while the player plays; stop, pause and a seek leave no old sound. Without this (or when muted) a
// player is silent and opens nothing.
//
//     MediaPlayer { id: player }
//     PlayerSound { player: player; name: "Trailer"; volume: 0.5 }
class PlayerSound : public QObject, public QQmlParserStatus
{
    Q_OBJECT
    QML_ELEMENT
    Q_INTERFACES(QQmlParserStatus)

    // The MediaPlayer. (A QObject: QtMultimedia gives QML no name for the class behind it.)
    Q_PROPERTY(QObject *player READ player WRITE setPlayer NOTIFY playerChanged REQUIRED)
    Q_PROPERTY(QString name MEMBER m_name NOTIFY nameChanged)       // what a mixer shows; read once, when it is complete
    Q_PROPERTY(qreal volume READ volume WRITE setVolume NOTIFY volumeChanged)       // linear, 0..1
    Q_PROPERTY(bool muted READ isMuted WRITE setMuted NOTIFY mutedChanged)          // no connection, no stream

public:
    explicit PlayerSound(QObject *parent = nullptr);
    ~PlayerSound() override;

    QObject *player() const { return m_player; }
    void setPlayer(QObject *player);
    qreal volume() const { return m_volume; }
    void setVolume(qreal volume);
    bool isMuted() const { return m_muted; }
    void setMuted(bool muted);

    void classBegin() override { m_complete = false; }
    void componentComplete() override;

signals:
    void playerChanged();
    void nameChanged();
    void volumeChanged();
    void mutedChanged();

private:
    void attach();
    void detach();
    void follow();

    QPointer<QMediaPlayer> m_player;
    QString m_name;
    qreal m_volume = 1.0;
    bool m_muted = false;
    bool m_complete = true;
    std::shared_ptr<SoundQueue> m_queue;            // null while there is no player, or muted
    std::unique_ptr<SoundStream> m_stream;          // with it: plays the queue
    std::unique_ptr<QAudioBufferOutput> m_decoded;  // the player's output, which fills the queue
};
