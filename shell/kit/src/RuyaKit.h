#pragma once

#include "RuyaKitGlobal.h"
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

// Where ThemeSource takes its values from, per engine (see ThemeSource.h). Call it before the first
// QML engine reads ThemeSource or Theme; without it every engine gets the defaults.
RUYAKIT_EXPORT void setThemeProvider(ThemeSource::Provider provider);

}
