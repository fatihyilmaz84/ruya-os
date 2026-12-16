#pragma once

#include "RuyaAppHostGlobal.h"
#include "Sfx.h"

#include <QPointer>
#include <QString>
#include <QUrl>

#include <array>

class CuePlayer;
class KitUiReader;

// The app host's Sfx sink (ADR-015 A4.3-A4.5, RUY-1785): one per QML engine, playing the kit components' cues
// through the process's CuePlayer and following the process's KitUiReader.
//
// - Which file: the cue's entry in the `cues` of `<sounds>/<theme>/theme.json`, where <theme> is ui.json's
//   `soundTheme` when it names a theme folder there, else the bundled theme (BundledTheme); a cue the theme
//   does not name comes from the bundled one. A `user:<folder>` theme is the owner's, in ruya-shell's data,
//   so it plays the bundled theme too (A4.5). <sounds> is the extension's share/sounds (soundsDirectory()).
// - How loud: the cue's base gain (baseGain(), as SoundPlayer.qml) times ui.json `uiSoundGain` (clamped to
//   0..1; missing = 1). A product of 0 plays nothing.
// - Never: an ambient bed, the startup cue, ducking (the shell's alone).
// - RUYA_SOUNDS_DRY=1 (tests): the player is never asked, neither to preload nor to play.
// - No player (defaultPlayer() found no sound server socket): every cue is silent.
//
// Experimental (ADR-022): internal to the app host until the app template (RUY-111) publishes it.
class RUYAAPPHOST_EXPORT AppSfx : public Sfx
{
    Q_OBJECT

public:
    // The theme the extension ships (shell/sounds/dreamglass, installed by apphost/CMakeLists.txt).
    static constexpr char BundledTheme[] = "dreamglass";
    // A sane bound on a theme.json: the bundled one is under a kilobyte.
    static constexpr qint64 MaxThemeBytes = 64 * 1024;

    // `player` may be null (silence); it and `reader` must outlive this object or be QObject-deleted first.
    AppSfx(KitUiReader *reader, CuePlayer *player, const QString &soundsDir, QObject *parent = nullptr);

    // The cue's key in a theme.json's `cues` (02 §5): "navigate", ..., "toggle-on", "toggle-off".
    static QString cueKey(Cue cue);
    // The cue's base gain: navigate 0.6, volume 0.8, every other 1 (SoundPlayer.qml's Cue bases).
    static qreal baseGain(Cue cue);
    // Where the themes are: RUYA_SOUNDS_DIR when set (as the shell's SoundThemes), else the extension's
    // share/sounds (/app/ruyaos/share/sounds in an app).
    static QString soundsDirectory();
    // The sound server socket a pulse client of this process connects to: PULSE_SERVER's `unix:` path (Session1
    // sets it, flatpak's --socket=pulseaudio rewrites it to the socket it binds), else
    // $XDG_RUNTIME_DIR/pulse/native; "" when neither is set.
    static QString pulseSocket();
    // The process's player: an EffectCuePlayer when pulseSocket() exists (a non-`unix:` PULSE_SERVER is taken as
    // given), else null and one log line (the app lacks --socket=pulseaudio, or the profile's pulse server is
    // down: not an error, ADR-015 A4.3). install() calls it once.
    static CuePlayer *defaultPlayer(QObject *parent);

    // The file a cue plays now (empty when no theme names it) and the uiSoundGain factor now (tests).
    QUrl file(Cue cue) const { return m_files[int(cue)]; }
    qreal gain() const { return m_gain; }

protected:
    void play(Cue cue) override;

private:
    void apply();

    QPointer<KitUiReader> m_reader;
    QPointer<CuePlayer> m_player;
    const QString m_soundsDir;
    const bool m_dry;
    QString m_theme;            // the soundTheme the files are for
    bool m_resolved = false;
    std::array<QUrl, int(Cue::ToggleOff) + 1> m_files;   // by Cue
    qreal m_gain = 1.0;
};
