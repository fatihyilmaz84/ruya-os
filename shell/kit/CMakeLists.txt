cmake_minimum_required(VERSION 3.21)
# RuyaKit (ADR-015 A1/A2): the console's components and design tokens as a QML module, built from these
# sources once. The shell includes this folder (add_subdirectory) and links the STATIC module, which its
# own module re-exports (IMPORTS RuyaKit); built on its own (cmake -S shell/kit) it is the SHARED module of
# the runtime extension, with its tests (tst_ruyakit, tst_ruyakit_hooks). Nothing here may use the shell:
# scripts/lint-kit-boundary.ps1 holds the rules. No DBus, no Network, no private Qt API (A2.1): the kit
# builds against the shell's Qt and the runtime's (KDE6Sdk, Kit-3), so it stays within the lower one's API.
# Qt6::Qml carries Qt::Network publicly, so a QtNetwork include would still compile: the lint's rule (d)
# refuses it. Bytes from a network come through the host's art fetchers (RuyaKit::setArtFetcher, A3.4).
# An app's host for these hooks is RuyaAppHost (apphost/, A4), built beside the SHARED kit only.
project(ruyakit VERSION 0.1.0 LANGUAGES C CXX)

# Every library of the kit, the private static ones too, exports only what its source marks (RUYAKIT_EXPORT,
# RUYAAPPHOST_EXPORT, a QML module's registration), as on Windows. Without this a class of ours is in every
# app's symbol table, and an app's own class of the same name is called in its place (RUY-2200).
# scripts/lint-kit-exports.sh reads the built libraries.
set(CMAKE_CXX_VISIBILITY_PRESET hidden)
set(CMAKE_VISIBILITY_INLINES_HIDDEN ON)

if(PROJECT_IS_TOP_LEVEL)
    set(_ruyakit_shared_default ON)
else()
    set(_ruyakit_shared_default OFF)
endif()
option(RUYAKIT_SHARED "Build RuyaKit as a shared QML module (the runtime extension) instead of a static one" ${_ruyakit_shared_default})
option(RUYAKIT_BUILD_TESTS "Build the kit tests (tst_ruyakit, tst_ruyakit_hooks) with the shared module" ${PROJECT_IS_TOP_LEVEL})
# RuyaKitTestSupport (testsupport/, RUY-1568): the test runners' WindowGuard, linked by the shell's and the
# kit's test executables (and an app's), never by the runtime kit.
option(RUYAKIT_TEST_SUPPORT "Build RuyaKitTestSupport, the static library a host's test runner links" ${PROJECT_IS_TOP_LEVEL})
# RuyaPlatform (platform/, ADR-015 A3.1): the extension's second module, the Platform1 bindings. The shell
# uses neither binding, so it is built only when the kit is built alone.
option(RUYAKIT_PLATFORM "Build the RuyaPlatform module (shell/kit/platform) beside RuyaKit" ${PROJECT_IS_TOP_LEVEL})
# RuyaAppHost (apphost/, ADR-015 A4): the extension's third artifact, the app's host library
# (RuyaAppHost::install()). Only with the SHARED kit: the shell has its own providers and never links it.
option(RUYAKIT_APPHOST "Build the RuyaAppHost library (shell/kit/apphost) beside the shared RuyaKit" ${PROJECT_IS_TOP_LEVEL})

find_package(Qt6 6.8 REQUIRED COMPONENTS Gui Quick LinguistTools)
# ShaderTools builds the liquid pill's shader (T-205); optional, as in the shell (the pill falls back to the plain one).
find_package(Qt6 6.8 OPTIONAL_COMPONENTS ShaderTools)
if(PROJECT_IS_TOP_LEVEL)
    qt_standard_project_setup(REQUIRES 6.8)
endif()

if(RUYAKIT_SHARED)
    qt_add_library(ruyakit SHARED)
    target_compile_definitions(ruyakit PRIVATE RUYAKIT_BUILDING_SHARED INTERFACE RUYAKIT_SHARED)
else()
    qt_add_library(ruyakit STATIC)
endif()

set_source_files_properties(qml/Theme.qml qml/themes/Themes.qml qml/themes/ThemeMath.qml qml/Glyphs.qml qml/CapsText.qml qml/BackKey.qml qml/ControlState.qml qml/GlareGate.qml qml/LiquidGate.qml qml/ItemOffset.qml qml/CoverArt.qml qml/ImportWords.qml PROPERTIES QT_QML_SINGLETON_TYPE TRUE)

qt_add_qml_module(ruyakit
    URI RuyaKit
    VERSION 0.1
    # The top build folder: next to RuyaShell when the shell includes the kit, so qmllint and the tests
    # resolve both modules with one import path.
    OUTPUT_DIRECTORY ${CMAKE_BINARY_DIR}/RuyaKit
    SOURCES
        src/RuyaKitGlobal.h
        src/RuyaKit.h src/RuyaKit.cpp
        src/HostHooks_p.h
        src/ThemeSource.h src/ThemeSource.cpp
        src/Sfx.h src/Sfx.cpp
        src/InputSource.h src/InputSource.cpp
        src/ArtPalette.h src/ArtPalette.cpp src/Luminance.h
        # The app-host helpers (RUY-1568): the UI language switch and the formatters (Format.bytes).
        src/LanguageLoader.h src/LanguageLoader.cpp
        src/Format.h src/Format.cpp
        # The UI language's alphabetical order (RUY-1913), for the console's own screens and apps.
        src/Collator.h src/Collator.cpp
        # The backend pattern's shared headers (header-only, RUY-1407): which transport a facade picks
        # (RUYA_SERVICES) and the late-reply guard. The shell's facades and RuyaPlatform include them.
        src/ServicesChoice.h src/RequestSequence.h
        # ui.json's folder, names and version (header-only, RUY-1783): the shell's writer and the app host's reader.
        src/UiJson.h
    QML_FILES
        qml/Theme.qml
        qml/themes/ThemeSet.qml
        qml/themes/Themes.qml
        qml/themes/ThemeMath.qml
        qml/Icon.qml
        qml/Glyphs.qml
        qml/CapsText.qml
        qml/BackKey.qml
        qml/ControlState.qml
        qml/ItemOffset.qml
        qml/ImportWords.qml
        qml/SmoothMask.qml
        qml/GlassLayers.qml
        qml/GlassRim.qml
        qml/GlassShadow.qml
        qml/GlassPill.qml
        qml/GlassSheet.qml
        qml/ModalLayer.qml
        qml/LiquidGlass.qml
        qml/LiquidGate.qml
        qml/GlareGate.qml
        qml/FocusGlide.qml
        qml/CardFocusLayers.qml
        qml/Badge.qml
        qml/MovingBadge.qml
        qml/ProgressBar.qml
        qml/PrimaryButton.qml
        qml/SecondaryButton.qml
        qml/HoldRing.qml
        qml/ArtRing.qml
        qml/OptionsMark.qml
        qml/MenuRow.qml
        qml/MenuRowPlaces.qml
        qml/HoldClock.qml
        qml/AcceptHold.qml
        qml/ButtonGlyph.qml
        qml/HintBar.qml
        qml/HintShade.qml
        qml/AwayFade.qml
        qml/FocusedName.qml
        qml/TailText.qml
        qml/LineBox.qml
        qml/TitleLogo.qml
        qml/TextEntry.qml
        qml/BarChart.qml
        qml/AppArt.qml
        qml/BlurredCopy.qml
        qml/FillImage.qml
        qml/PictureFade.qml
        qml/PersonDisc.qml
        qml/TextBed.qml
        qml/PageArtwork.qml
        qml/CardFacts.qml
        qml/CardBase.qml
        qml/ArtCard.qml
        qml/CoverCard.qml
        qml/SystemTile.qml
        qml/RowGrid.qml
        qml/WholeRowsList.qml
        qml/CoverArt.qml
        qml/CoverGrid.qml
        qml/CoverRoom.qml
        qml/SettingsPane.qml
        qml/BadgeDot.qml
        qml/TabBar.qml
        qml/DialogCard.qml
        qml/GameHeader.qml
        qml/GameHeaderButtons.qml
        qml/PageTitle.qml
        qml/DialogButton.qml
        qml/DialogButtonRow.qml
        qml/FadeMask.qml
        qml/TextSheet.qml
        qml/FormSheet.qml
        qml/FocusReturn.qml
        qml/GlideBlock.qml
        qml/GlideColumn.qml
        qml/FilterChip.qml
        qml/FilterSheet.qml
        qml/FilterBar.qml
        qml/FilterEmpty.qml
        qml/controls/GroupLabel.qml
        qml/controls/SettingNote.qml
        qml/controls/NoteStop.qml
        qml/controls/RowColumn.qml
        qml/controls/GlyphNote.qml
        qml/controls/SettingRow.qml
        qml/controls/SettingControl.qml
        qml/controls/ToggleRow.qml
        qml/controls/ChoiceRow.qml
        qml/controls/SliderRow.qml
        qml/controls/ThemeRow.qml
        qml/controls/ChartRow.qml
    RESOURCES
        assets/glass-grain.png
        fonts/MaterialSymbolsRounded.ttf
        fonts/MaterialSymbolsRoundedFilled.ttf
        fonts/Inter-Regular.ttf
        fonts/Inter-Light.ttf
        fonts/Inter-SemiBold.ttf
        fonts/Inter-Bold.ttf
)

# Precompiled shaders (04 §3.8 liquid pill, T-205; §5.16 text bed, RUY-2151): GLSL 440 -> .qsb for every backend, embedded at
# qrc:/qt/qml/RuyaKit/qml/shaders/, next to the QML files. Never inline GLSL in QML.
if(TARGET Qt6::ShaderTools)
    qt_add_shaders(ruyakit "ruyakit_shaders"
        PREFIX "/qt/qml/RuyaKit/qml"
        FILES shaders/liquid.frag shaders/textbed.frag
    )
else()
    message(WARNING "Qt6 ShaderTools not found: the liquid pill falls back to the plain pill, the text bed of an artwork to a gradient")
endif()

# qmltyperegistrar includes the QML_ELEMENT headers by file name; a host includes RuyaKit.h.
target_include_directories(ruyakit PUBLIC src)
target_link_libraries(ruyakit PRIVATE Qt6::Gui Qt6::Quick)

# The kit's own strings (theme names, pad button names), compiled to :/i18n/ruyakit_<lang>.qm.
# LanguageLoader (src/LanguageLoader.h) installs it with the host's own (the shell: DeviceSettings).
# Refresh the .ts files with the update_translations target, as the shell's.
qt_add_translations(ruyakit
    SOURCE_TARGETS ruyakit   # the module's files only (the shell's catalogue leaves this folder out)
    TS_FILES i18n/ruyakit_en.ts i18n/ruyakit_tr.ts
    RESOURCE_PREFIX /i18n
    LUPDATE_OPTIONS -locations relative
)

# Visual Studio skips qmltyperegistrar on the first build after a header changed (T-116): the same
# guard as the shell's, for this target (../cmake/GuardStaleQmlTypes.cmake).
include(${CMAKE_CURRENT_SOURCE_DIR}/../cmake/GuardStaleQmlTypes.cmake)
ruya_guard_stale_qmltypes(ruyakit CMAKELISTS "${CMAKE_CURRENT_LIST_FILE}"
    OUTPUTS "${CMAKE_CURRENT_BINARY_DIR}/ruyakit_qmltyperegistrations.cpp"
            "${CMAKE_BINARY_DIR}/RuyaKit/ruyakit.qmltypes")

# Licences of the bundled fonts (T-157, T-145), installed with the shell (/usr/share/licenses/ruyaos).
include(GNUInstallDirs)
install(FILES fonts/LICENSE-MaterialSymbols.txt fonts/OFL-Inter.txt DESTINATION share/licenses/ruyaos)

# The runtime extension's tree (ADR-015 A2.2, RUY-1643): the image's flatpak-builder installs the SHARED
# build into /app/ruyaos (org.ruyaos.Platform.json, the extension point's directory): the libraries in lib/
# (the extension point's add-ld-path, so an app and each plugin find them), each QML module's plugin, qmldir
# and qmltypes in qml/<URI>/ (QML_IMPORT_PATH=/app/ruyaos/qml); the QML files are compiled into the library
# (the qmldir's `prefer :/qt/qml/...`). The shell links the STATIC module and installs none of this.
if(RUYAKIT_SHARED)
    install(TARGETS ruyakit LIBRARY DESTINATION ${CMAKE_INSTALL_LIBDIR} RUNTIME DESTINATION ${CMAKE_INSTALL_BINDIR})
    install(TARGETS ruyakitplugin LIBRARY DESTINATION qml/RuyaKit RUNTIME DESTINATION qml/RuyaKit)
    install(FILES "${CMAKE_BINARY_DIR}/RuyaKit/qmldir" "${CMAKE_BINARY_DIR}/RuyaKit/ruyakit.qmltypes" DESTINATION qml/RuyaKit)
endif()

# RuyaKitPads (ADR-015 A3.3, RUY-1784): the pad reader (PadDevices, evdev, Linux) and the navigation table
# (PadMapper, ruya-inputd's Phase 0 table), kit-private C++: no QML type, no header in RuyaKit's API, never
# linked into the ruyakit module. Its users link it: the shell's emergency reader (shell/src/input,
# shell -> kit) and the app host library (shell/kit/apphost, ADR-015 A4: its PadKeys reads pad1 in the app
# mode, RUY-1788). PadIo is the seam of its system calls (a test plays the nodes). Position-independent, so
# the shared app host can take it in. Tested by tst_kitpads (below) with the kit alone.
qt_add_library(RuyaKitPads STATIC
    pads/PadMapper.h pads/PadMapper.cpp
    pads/PadIo.h
    pads/PadDevices.h pads/PadDevices.cpp)
set_target_properties(RuyaKitPads PROPERTIES AUTOMOC ON POSITION_INDEPENDENT_CODE ON)
target_include_directories(RuyaKitPads PUBLIC pads)
target_link_libraries(RuyaKitPads PUBLIC Qt6::Core)

# RuyaKitCues (ADR-015 A4.3 amendments, RUY-2200, RUY-2201, RUY-2220): the sound the console's own programs make.
# SoundConnection is the process's own connection to the sound server; the UI cues (CueOutput: a mixer and one stream on
# it, with the WAV reader CueFile) and the shell's PlayerSound play through it. Kit-private C++ as RuyaKitPads: no QML
# type, no installed header, never linked into the ruyakit and ruyaplatform modules, which stay player-free (A3.1).
# Its users link it: the shell (shell/src/sound) and the app host library (shell/kit/apphost). Position-independent, so
# the shared app host can take it in. Tested by tst_kitcues.
qt_add_library(RuyaKitCues STATIC
    cues/CueFile.h cues/CueFile.cpp
    cues/CueMixer.h cues/CueMixer.cpp
    cues/CueOutput.h cues/CueOutput.cpp
    cues/SoundSource.h
    cues/SoundQueue.h cues/SoundQueue.cpp
    cues/SoundServer.h
    cues/SoundConnection.h cues/SoundConnection.cpp)
set_target_properties(RuyaKitCues PROPERTIES AUTOMOC ON POSITION_INDEPENDENT_CODE ON)
target_include_directories(RuyaKitCues PUBLIC cues)
target_link_libraries(RuyaKitCues PUBLIC Qt6::Core)
# The sound server behind SoundServer.h: libpulse itself on Linux, which links no QtMultimedia for it (an app that
# plays only the console's cues must not need it); QAudioSink on a development host.
if(CMAKE_SYSTEM_NAME STREQUAL "Linux")
    find_package(PkgConfig REQUIRED)
    pkg_check_modules(PULSE REQUIRED IMPORTED_TARGET GLOBAL libpulse)
    target_sources(RuyaKitCues PRIVATE cues/PulseServer.cpp)
    target_link_libraries(RuyaKitCues PRIVATE PkgConfig::PULSE)
else()
    find_package(Qt6 6.8 REQUIRED COMPONENTS Multimedia)
    target_sources(RuyaKitCues PRIVATE cues/SinkServer.cpp)
    target_link_libraries(RuyaKitCues PRIVATE Qt6::Multimedia)
endif()

# RuyaKitTestSupport (RUY-1568): what a Qt Quick test runner of the shell or of an app links: the
# `windowGuard` every test's init() asks (testsupport/WindowGuard.h), the `keySender` that sends a held key's
# auto-repeats (testsupport/KeySender.h, RUY-1592) and the theme provider with the `hooks`
# that set the UI language and the tokens (testsupport/ThemeHooks.h, RUY-1585). Built where tests are (the
# shell sets RUYAKIT_TEST_SUPPORT from RUYA_BUILD_TESTS before it includes this folder), so the image needs
# no QtTest.
if(RUYAKIT_TEST_SUPPORT)
    find_package(Qt6 REQUIRED COMPONENTS Test)
    qt_add_library(RuyaKitTestSupport STATIC
        testsupport/BindingLoops.h
        testsupport/WindowGuard.h testsupport/WindowGuard.cpp
        testsupport/KeySender.h testsupport/KeySender.cpp
        testsupport/ThemeHooks.h testsupport/ThemeHooks.cpp)
    set_target_properties(RuyaKitTestSupport PROPERTIES AUTOMOC ON)
    target_include_directories(RuyaKitTestSupport PUBLIC testsupport)
    target_link_libraries(RuyaKitTestSupport PUBLIC Qt6::Gui Qt6::Quick Qt6::Test ruyakit)
endif()

# The dynamic-module test: tst_ruyakit links neither the kit nor its plugin; it finds RuyaKit on the import
# path, as an app in the runtime extension does (dev.ps1 test, CI). It instantiates every type of the
# generated qmldir and resolves the host adapters on their defaults (no host registered anything).
# The host hooks test (RUY-1469): tst_ruyakit_hooks links the shared library, as a host does, registers
# test providers for ThemeSource, Sfx and InputSource and checks the tokens, cues and glyphs follow them.
# Each runs its own .qml file (QUICK_TEST_SOURCE_DIR names the file: a folder would run both).
if(RUYAKIT_SHARED AND RUYAKIT_BUILD_TESTS)
    # The plugin beside its qmldir in every generator: a multi-config one (Visual Studio) would put it in
    # RuyaKit/<config>/, where the engine does not look. A generator expression stops the config folder.
    set_target_properties(ruyakitplugin PROPERTIES
        RUNTIME_OUTPUT_DIRECTORY "$<1:${CMAKE_BINARY_DIR}/RuyaKit>"
        LIBRARY_OUTPUT_DIRECTORY "$<1:${CMAKE_BINARY_DIR}/RuyaKit>")
    find_package(Qt6 REQUIRED COMPONENTS QuickTest)
    enable_testing()
    qt_add_executable(tst_ruyakit tests/tst_ruyakit.cpp)
    target_link_libraries(tst_ruyakit PRIVATE Qt6::Quick Qt6::QuickTest)
    target_include_directories(tst_ruyakit PRIVATE testsupport)     # BindingLoops.h, header only
    target_compile_definitions(tst_ruyakit PRIVATE
        QUICK_TEST_SOURCE_DIR="${CMAKE_CURRENT_SOURCE_DIR}/tests/tst_ruyakit.qml"
        RUYAKIT_IMPORT_DIR="${CMAKE_BINARY_DIR}")
    # Built after the module, so a test run never meets an older plugin.
    add_dependencies(tst_ruyakit ruyakitplugin)
    add_test(NAME ruyakit COMMAND tst_ruyakit)

    qt_add_executable(tst_ruyakit_hooks tests/tst_ruyakit_hooks.cpp)
    # RUY-1568: it runs as an app's test runner does, with RuyaKitTestSupport's windowGuard and a host
    # catalogue of its own (tests/i18n, compiled to :/i18n/kittest_<lang>.qm) for LanguageLoader.
    target_link_libraries(tst_ruyakit_hooks PRIVATE Qt6::Quick Qt6::QuickTest ruyakit RuyaKitTestSupport)
    target_compile_definitions(tst_ruyakit_hooks PRIVATE
        QUICK_TEST_SOURCE_DIR="${CMAKE_CURRENT_SOURCE_DIR}/tests/tst_ruyakit_hooks.qml"
        RUYAKIT_IMPORT_DIR="${CMAKE_BINARY_DIR}")
    qt_add_lrelease(TS_FILES tests/i18n/kittest_en.ts tests/i18n/kittest_tr.ts
        LRELEASE_TARGET tst_ruyakit_hooks_lrelease NO_GLOBAL_TARGET QM_FILES_OUTPUT_VARIABLE kittest_qm)
    qt_add_resources(tst_ruyakit_hooks "kittest_i18n" PREFIX "/i18n" BASE "${CMAKE_CURRENT_BINARY_DIR}" FILES ${kittest_qm})
    add_dependencies(tst_ruyakit_hooks ruyakitplugin)
    add_test(NAME ruyakit_hooks COMMAND tst_ruyakit_hooks)

    # The pad library's own test (RUY-1784): the navigation table and the device source's teardown, in
    # C++ (QtTest), since RuyaKitPads has no QML type; the app's mode on a played /dev/input (FakePadIo.h,
    # RUY-1788). The emergency reader's layers stay in the shell's tst_input_emergency.qml.
    find_package(Qt6 REQUIRED COMPONENTS Test)
    qt_add_executable(tst_kitpads tests/tst_kitpads.cpp tests/FakePadIo.h)
    set_target_properties(tst_kitpads PROPERTIES AUTOMOC ON)
    target_link_libraries(tst_kitpads PRIVATE Qt6::Core Qt6::Test RuyaKitPads)
    add_test(NAME kitpads COMMAND tst_kitpads)

    # The sound's own test (RUY-2200, RUY-2201): the WAV reader, the mixer, the cues on an output that stalls or changes,
    # the connection to the sound server and the queue of a player's sound, on FakeSoundServer.h, which the shell's
    # tests of SoundCue and PlayerSound play too; and what the real server says (scripts/with-sound-server.sh).
    qt_add_executable(tst_kitcues tests/tst_kitcues.cpp tests/CueWav.h tests/FakeSoundServer.h)
    set_target_properties(tst_kitcues PROPERTIES AUTOMOC ON)
    target_link_libraries(tst_kitcues PRIVATE Qt6::Gui Qt6::Test RuyaKitCues)
    add_test(NAME kitcues COMMAND tst_kitcues)
endif()

if(RUYAKIT_PLATFORM)
    add_subdirectory(platform)
endif()

if(RUYAKIT_APPHOST)
    if(NOT RUYAKIT_SHARED)
        message(FATAL_ERROR "RUYAKIT_APPHOST needs RUYAKIT_SHARED: the app host links the extension's shared RuyaKit")
    endif()
    add_subdirectory(apphost)
endif()
