#pragma once

#include "RuyaAppHostGlobal.h"

#include <QHash>
#include <QObject>
#include <QUrl>

#include <memory>

class CueOutput;

// The seam AppSfx plays its cues through (ADR-015 A4.3, RUY-1785): one player per process, shared by every
// engine's AppSfx. The default is MixedCuePlayer below; a host test hands AppSfx a recording fake.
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

// The default player: the console's own (RuyaKitCues, shell/kit/cues; CueOutput.h says why it is not
// QSoundEffect). Each file is read once per process, off the GUI thread, and the cues that sound at once are mixed
// into one stream, which goes to the profile's pulse server (ADR-010) through the runtime's QtMultimedia (A4.2):
// the extension bundles no player. The output is opened by the first preload().
//
// It ends on aboutToQuit: the stream and its thread need the application object, and a child of the application
// dies after it. A cue asked for later is silent.
class RUYAAPPHOST_EXPORT MixedCuePlayer : public CuePlayer
{
    Q_OBJECT

public:
    explicit MixedCuePlayer(QObject *parent = nullptr);     // needs a QCoreApplication
    ~MixedCuePlayer() override;

    void preload(const QUrl &file) override;        // a local file; nothing else
    void play(const QUrl &file, qreal gain) override;

    // The object on the player's thread, null before the first preload() and after the end (tests).
    QObject *worker() const;

private:
    std::shared_ptr<CueOutput> m_output;
    QHash<QUrl, int> m_cues;                        // CueOutput's ids
    bool m_ended = false;
};
