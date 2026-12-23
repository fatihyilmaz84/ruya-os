#pragma once

class KitUiReader;

// The app host's private half (RuyaAppHost.h is an app's), for its own test: not exported from the library.
namespace RuyaAppHost {

// install() with the ui.json reader given (a test's folder); the providers follow `reader`, which must outlive
// every engine.
void install(KitUiReader *reader);

}
