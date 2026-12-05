#pragma once

#include <QtCore/qglobal.h>

// RuyaKit's C++ API is exported from the SHARED build (the runtime extension, an app links it) and
// plain in the STATIC build the shell links (shell/kit/CMakeLists.txt sets the two definitions).
#if defined(RUYAKIT_BUILDING_SHARED)
#  define RUYAKIT_EXPORT Q_DECL_EXPORT
#elif defined(RUYAKIT_SHARED)
#  define RUYAKIT_EXPORT Q_DECL_IMPORT
#else
#  define RUYAKIT_EXPORT
#endif
