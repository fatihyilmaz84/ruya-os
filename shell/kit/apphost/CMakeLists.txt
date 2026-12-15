# RuyaAppHost (ADR-015 A4, RUY-1783): the kit's host for an app, the extension's third artifact beside the
# RuyaKit and RuyaPlatform modules: a C++ library with no QML module. RuyaAppHost::install() (RuyaAppHost.h)
# fills RuyaKit's host hooks: the ui.json ThemeSource provider (KitUiReader, UiThemeSource); the evdev
# InputSource (Kit-3c-2) and the Sfx sink AppSfx (Kit-3d, with Qt6::Multimedia) join it. Built only with the
# SHARED kit (the extension, ../CMakeLists.txt); the shell never links it, and RuyaKit and RuyaPlatform never
# include it (scripts/lint-kit-boundary.ps1 rule g). Qt6::Qml for the kit's API headers (ThemeSource.h).
find_package(Qt6 6.8 REQUIRED COMPONENTS Core Gui Qml)

qt_add_library(ruyaapphost SHARED
    RuyaAppHostGlobal.h
    RuyaAppHost.h RuyaAppHost.cpp
    KitUiReader.h KitUiReader.cpp
    UiThemeSource.h UiThemeSource.cpp
)
set_target_properties(ruyaapphost PROPERTIES AUTOMOC ON)
target_compile_definitions(ruyaapphost PRIVATE RUYAAPPHOST_BUILDING)
target_include_directories(ruyaapphost PUBLIC ${CMAKE_CURRENT_SOURCE_DIR})
target_link_libraries(ruyaapphost PUBLIC ruyakit Qt6::Gui Qt6::Qml)
# Beside the kit's library (one folder per config), where an app's build finds it (RUYAKIT_IMPORT_DIR, as
# ruyakit and ruyaplatform) and a test executable loads it.
set_target_properties(ruyaapphost PROPERTIES
    RUNTIME_OUTPUT_DIRECTORY "${PROJECT_BINARY_DIR}"
    LIBRARY_OUTPUT_DIRECTORY "${PROJECT_BINARY_DIR}"
    ARCHIVE_OUTPUT_DIRECTORY "${PROJECT_BINARY_DIR}")

# In the extension's lib/ (the extension point's add-ld-path), beside libruyakit.
install(TARGETS ruyaapphost LIBRARY DESTINATION ${CMAKE_INSTALL_LIBDIR} RUNTIME DESTINATION ${CMAKE_INSTALL_BINDIR})

# tst_ruyaapphost: the conformance tests of the ui.json provider (a good file, malformed, out of range,
# missing, a rename seen live, another profile's folder never read) and of install() in an engine.
if(RUYAKIT_BUILD_TESTS)
    find_package(Qt6 REQUIRED COMPONENTS Test)
    qt_add_executable(tst_ruyaapphost tests/tst_ruyaapphost.cpp)
    set_target_properties(tst_ruyaapphost PROPERTIES AUTOMOC ON RUNTIME_OUTPUT_DIRECTORY "${PROJECT_BINARY_DIR}")
    target_link_libraries(tst_ruyaapphost PRIVATE ruyaapphost ruyakit Qt6::Qml Qt6::Test)
    target_compile_definitions(tst_ruyaapphost PRIVATE RUYAKIT_IMPORT_DIR="${CMAKE_BINARY_DIR}")
    add_dependencies(tst_ruyaapphost ruyakitplugin)
    add_test(NAME ruyaapphost COMMAND tst_ruyaapphost)
endif()
