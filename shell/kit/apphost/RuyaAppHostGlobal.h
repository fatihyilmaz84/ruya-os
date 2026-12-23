#pragma once

#include <QtCore/qglobal.h>

// RuyaAppHost is always a shared library (the runtime extension's lib/, ADR-015 A4): exported while it is
// built (apphost/CMakeLists.txt sets the definition, for its own test too), imported by an app. Only RuyaAppHost.h's
// functions carry it: an exported class would clash with an app's class of the same name (lint-kit-exports.sh).
#if defined(RUYAAPPHOST_BUILDING)
#  define RUYAAPPHOST_EXPORT Q_DECL_EXPORT
#else
#  define RUYAAPPHOST_EXPORT Q_DECL_IMPORT
#endif
