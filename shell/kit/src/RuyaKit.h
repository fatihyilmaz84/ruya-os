#pragma once

#include "RuyaKitGlobal.h"
#include "InputSource.h"
#include "Sfx.h"
#include "ThemeSource.h"

#include <QByteArray>
#include <QString>
#include <QUrl>

#include <functional>

class QObject;
class QQmlEngine;
class QTranslator;

// The C++ side of the RuyaKit QML module (ADR-015 A1/A2), for a host: the shell, or an app.
// Experimental (ADR-022): API level 0.x until the runtime extension ships (Kit-3).
namespace RuyaKit {

// Registers the kit's fonts (Inter and the Material Symbols cuts, 04 §3.2 and §3.7) and makes Inter the
// application font, so every Text inherits it. Call it once, after the QGuiApplication exists and before
// the first engine draws text. Returns false (and warns) if a font could not be registered.
RUYAKIT_EXPORT bool loadFonts();

// Loads the kit's own strings (the names of pad buttons, the theme names) for `language` ("en", "tr")
// into `translator`; the caller installs it (QCoreApplication::installTranslator) and keeps it alive.
// Returns false when the kit has no catalogue for that language.
RUYAKIT_EXPORT bool loadTranslation(QTranslator *translator, const QString &language);

// The host hooks (ADR-015 A2.3): each is the one door to its adapter singleton. Call them before the
// first QML engine reads the adapter; without one every engine gets the kit's default.
//
// Where ThemeSource takes its values from, per engine (see ThemeSource.h): the defaults otherwise.
RUYAKIT_EXPORT void setThemeProvider(ThemeSource::Provider provider);
// Where the components' sound cues go, per engine (see Sfx.h): silence otherwise.
RUYAKIT_EXPORT void setSoundProvider(Sfx::Provider provider);
// Which controller family and Confirm button the glyphs follow, per engine (see InputSource.h): the
// generic glyphs otherwise.
RUYAKIT_EXPORT void setInputProvider(InputSource::Provider provider);

// Where the bytes of a picture come from when it is not a local file (ADR-015 A3.4): ArtPalette (the card
// glow, the top bar's light) decodes a path, `file:` and `qrc:` itself, and hands any other source to the
// fetcher registered for its URL scheme (lower case). The kit has no network or D-Bus code of its own: the
// shell registers http and https (the engine's network access), the platform module the console's art
// scheme (Kit-4). A source whose scheme has no fetcher gives empty art, with no warning.
//
// The kit calls a fetcher on the GUI thread, and it must not block. It calls `done` exactly once, from any
// thread, with the picture's bytes, or with an empty array on failure; the kit takes the answer to the GUI
// thread itself and ignores a second call. `context` is a kit-owned object that lives as long as the
// picture is wanted: parent the request to it, so it ends with it; `done` stays safe (a no-op) after it is
// gone. The kit refuses an answer over ArtPalette::MaxArtBytes; a time-out and redirects are the
// fetcher's own policy.
using ArtFetcher = std::function<void(QQmlEngine *engine, const QUrl &url, QObject *context,
                                      std::function<void(QByteArray)> done)>;

// Registers `fetcher` for `scheme` ("https", case-insensitive), replacing an earlier one with a warning;
// an empty function removes the scheme. `file`, `qrc` and one-letter schemes (a drive path, "C:/...") are
// local and refused with a warning. Call it on the GUI thread, before the first engine asks for a picture.
RUYAKIT_EXPORT void setArtFetcher(const QString &scheme, ArtFetcher fetcher);

}
