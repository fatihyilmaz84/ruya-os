#pragma once

#include "RuyaKitGlobal.h"
#include "InputSource.h"
#include "Sfx.h"
#include "ThemeSource.h"

#include <QString>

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

}
