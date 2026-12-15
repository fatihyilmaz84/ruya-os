#pragma once

#include <QtCore/qglobal.h>

// RuyaAppHost is always a shared library (the runtime extension's lib/, ADR-015 A4): exported while it is
// built (apphost/CMakeLists.txt sets the definition), imported by an app and the tests.
#if defined(RUYAAPPHOST_BUILDING)
#  define RUYAAPPHOST_EXPORT Q_DECL_EXPORT
#else
#  define RUYAAPPHOST_EXPORT Q_DECL_IMPORT
#endif
