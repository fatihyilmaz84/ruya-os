# RuyaAppHost (ADR-015 A4, RUY-1783): the kit's host for an app, the extension's third artifact beside the
# RuyaKit and RuyaPlatform modules: a C++ library with no QML module. RuyaAppHost::install() (RuyaAppHost.h)
# fills RuyaKit's host hooks: the ui.json ThemeSource and InputSource providers (KitUiReader, UiThemeSource,
# UiInputSource) and starts the app's pad (PadKeys over the kit's RuyaKitPads, RUY-1788); the Sfx sink AppSfx
# (Kit-3d, with Qt6::Multimedia) joins it. Built only with the
# SHARED kit (the extension, ../CMakeLists.txt); the shell never links it, and RuyaKit and RuyaPlatform never
# include it (scripts/lint-kit-boundary.ps1 rule g). Qt6::Qml for the kit's API headers (ThemeSource.h).
find_package(Qt6 6.8 REQUIRED COMPONENTS Core Gui Qml)

qt_add_library(ruyaapphost SHARED
    RuyaAppHostGlobal.h
    RuyaAppHost.h RuyaAppHost.cpp
    KitUiReader.h KitUiReader.cpp
    UiThemeSource.h UiThemeSource.cpp
    UiInputSource.h UiInputSource.cpp
    PadKeys.h PadKeys.cpp
)
set_target_properties(ruyaapphost PROPERTIES AUTOMOC ON)
target_compile_definitions(ruyaapphost PRIVATE RUYAAPPHOST_BUILDING)
target_include_directories(ruyaapphost PUBLIC ${CMAKE_CURRENT_SOURCE_DIR})
target_link_libraries(ruyaapphost PUBLIC ruyakit Qt6::Gui Qt6::Qml)
# The kit's private pad library (RUY-1784), taken into this one: PadKeys reads pad1 with it (RUY-1788).
target_link_libraries(ruyaapphost PRIVATE RuyaKitPads)
# Beside the kit's library (one folder per config), where an app's build finds it (RUYAKIT_IMPORT_DIR, as
# ruyakit and ruyaplatform) and a test executable loads it.
set_target_properties(ruyaapphost PROPERTIES
    RUNTIME_OUTPUT_DIRECTORY "${PROJECT_BINARY_DIR}"
    LIBRARY_OUTPUT_DIRECTORY "${PROJECT_BINARY_DIR}"
    ARCHIVE_OUTPUT_DIRECTORY "${PROJECT_BINARY_DIR}")

# In the extension's lib/ (the extension point's add-ld-path), beside libruyakit.
install(TARGETS ruyaapphost LIBRARY DESTINATION ${CMAKE_INSTALL_LIBDIR} RUNTIME DESTINATION ${CMAKE_INSTALL_BINDIR})

# tst_ruyaapphost: the conformance tests of the ui.json providers (a good file, malformed, out of range,
# missing, a rename seen live, another profile's folder never read; the InputSource), of the app's pad
# (PadKeys: Accept by pad1Confirm, repeat, releases, no Guide) and of install() in an engine.
if(RUYAKIT_BUILD_TESTS)
    find_package(Qt6 REQUIRED COMPONENTS Test)
    qt_add_executable(tst_ruyaapphost tests/tst_ruyaapphost.cpp ../tests/FakePadIo.h)
    set_target_properties(tst_ruyaapphost PROPERTIES AUTOMOC ON RUNTIME_OUTPUT_DIRECTORY "${PROJECT_BINARY_DIR}")
    target_link_libraries(tst_ruyaapphost PRIVATE ruyaapphost ruyakit Qt6::Qml Qt6::Test)
    # PadKeys' pad is played through FakePadIo (RUY-1788): a plain PadIo interface (header-only) handed across
    # the library's boundary. The test links no RuyaKitPads code: only the host's one copy runs.
    target_include_directories(tst_ruyaapphost PRIVATE ../pads ../tests)
    target_compile_definitions(tst_ruyaapphost PRIVATE RUYAKIT_IMPORT_DIR="${CMAKE_BINARY_DIR}")
    add_dependencies(tst_ruyaapphost ruyakitplugin)
    add_test(NAME ruyaapphost COMMAND tst_ruyaapphost)
endif()
