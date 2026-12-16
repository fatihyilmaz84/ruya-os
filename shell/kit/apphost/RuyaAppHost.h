#pragma once

#include "RuyaAppHostGlobal.h"

class KitUiReader;

// RuyaAppHost (ADR-015 A4): the kit's host for an app, a C++ library of the runtime extension beside RuyaKit
// and RuyaPlatform (/app/ruyaos/lib). It fills RuyaKit's host hooks (RuyaKit.h) the way the shell fills them
// with its own providers (ShellKit::install()), here from what the console publishes for apps. The shell never
// links it; RuyaKit and RuyaPlatform never include it (scripts/lint-kit-boundary.ps1, rule g).
//
// Experimental (ADR-022): API level 0.x, for the console's first-party apps until the app template (RUY-111).
namespace RuyaAppHost {

// Installs the app host's providers: call it once in main() (a second call does nothing: one reader, one
// watch, RUY-1803), after the QGuiApplication exists and before the
// first QML engine. Today the ThemeSource provider over ui.json (UiThemeSource: the console's theme, effects
// tier, UI size, reduced motion, safe area and language, live) and the InputSource provider over the same
// reader (UiInputSource: the glyphs' pad family and Confirm mode), read from the app's own user's folder
// /run/ruya-ui/<user>/ (KitUiReader); the Sfx provider over the same reader (AppSfx: the components' cues from
// the extension's bundled theme at ui.json's uiSoundGain, through one process-wide CuePlayer; silent without a
// sound server socket, RUY-1785); and the app's pad: PadKeys reads ruya-input/pad1 and sends its navigation
// keys to the focus window (RUY-1788). Without a folder (off the console) every value stays the kit's default;
// without a pad1 (a keyboard sign-in) the app follows the keyboard.
RUYAAPPHOST_EXPORT void install();

// The same with the ui.json reader given (a test's folder); the providers follow `reader`, which must outlive
// every engine.
RUYAAPPHOST_EXPORT void install(KitUiReader *reader);

}
