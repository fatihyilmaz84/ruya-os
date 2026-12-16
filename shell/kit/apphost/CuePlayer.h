#pragma once

#include "RuyaAppHostGlobal.h"

#include <QHash>
#include <QObject>
#include <QUrl>

class QSoundEffect;

// The seam AppSfx plays its cues through (ADR-015 A4.3, RUY-1785): one player per process, shared by every
// engine's AppSfx. The default is EffectCuePlayer below; a host test hands AppSfx a recording fake.
//
// Experimental (ADR-022): internal to the app host until the app template (RUY-111) publishes it.
class RUYAAPPHOST_EXPORT CuePlayer : public QObject
{
    Q_OBJECT

public:
    using QObject::QObject;

    // Loads a cue's file ahead of its first play; a file already loaded is not loaded again.
    virtual void preload(const QUrl &file) = 0;
    // Plays the cue's file at `gain` (linear, 0..1].
    virtual void play(const QUrl &file, qreal gain) = 0;
};

// The default player: one QSoundEffect per file, made on its first preload() and kept, so each cue is loaded
// once per process (as the shell's SoundPlayer.qml preloads its SoundEffects). Its stream goes to the
// profile's pulse server (ADR-010) through the runtime's QtMultimedia (A4.2): the extension bundles no player.
class RUYAAPPHOST_EXPORT EffectCuePlayer : public CuePlayer
{
    Q_OBJECT

public:
    using CuePlayer::CuePlayer;

    void preload(const QUrl &file) override;
    void play(const QUrl &file, qreal gain) override;

private:
    QHash<QUrl, QSoundEffect *> m_effects;
};
