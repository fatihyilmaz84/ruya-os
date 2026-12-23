# RuyaAppHost (ADR-015 A4, RUY-1783): the kit's host for an app, the extension's third artifact beside the
# RuyaKit and RuyaPlatform modules: a C++ library with no QML module. RuyaAppHost::install() (RuyaAppHost.h)
# fills RuyaKit's host hooks: the ui.json ThemeSource and InputSource providers (KitUiReader, UiThemeSource,
# UiInputSource), the Sfx sink AppSfx over a CuePlayer (RUY-1785; the kit's cue player RuyaKitCues, RUY-2200) and
# starts the app's pad (PadKeys over the kit's RuyaKitPads, RUY-1788). Built only with the
# SHARED kit (the extension, ../CMakeLists.txt); the shell never links it, and RuyaKit and RuyaPlatform never
# include it; a QtMultimedia header is for ../cues only (scripts/lint-kit-boundary.ps1 rule g). Qt6::Qml for the kit's API
# headers (ThemeSource.h).
find_package(Qt6 6.8 REQUIRED COMPONENTS Core Gui Qml)

# The sources once, as objects: the library and tst_ruyaapphost take them, so nothing is exported for the test.
qt_add_library(RuyaAppHostObjects OBJECT
    RuyaAppHostGlobal.h
    RuyaAppHost.h RuyaAppHost_p.h RuyaAppHost.cpp
    KitUiReader.h KitUiReader.cpp
    UiThemeSource.h UiThemeSource.cpp
    UiInputSource.h UiInputSource.cpp
    PadKeys.h PadKeys.cpp
    CuePlayer.h CuePlayer.cpp
    AppSfx.h AppSfx.cpp
)
set_target_properties(RuyaAppHostObjects PROPERTIES AUTOMOC ON POSITION_INDEPENDENT_CODE ON)
target_compile_definitions(RuyaAppHostObjects PUBLIC RUYAAPPHOST_BUILDING)
target_include_directories(RuyaAppHostObjects PUBLIC ${CMAKE_CURRENT_SOURCE_DIR})
target_link_libraries(RuyaAppHostObjects PUBLIC ruyakit Qt6::Gui Qt6::Qml)
# The kit's private pad library (RUY-1784): PadKeys reads pad1 with it (RUY-1788). And its private cue player
# (RUY-2200): MixedCuePlayer plays through it.
target_link_libraries(RuyaAppHostObjects PUBLIC RuyaKitPads RuyaKitCues)

# The library: only RuyaAppHost::install() comes out of it.
qt_add_library(ruyaapphost SHARED RuyaAppHost.h)
set_target_properties(ruyaapphost PROPERTIES LINKER_LANGUAGE CXX)
target_include_directories(ruyaapphost PUBLIC ${CMAKE_CURRENT_SOURCE_DIR})
target_link_libraries(ruyaapphost PUBLIC ruyakit Qt6::Gui Qt6::Qml PRIVATE RuyaAppHostObjects)
# Beside the kit's library (one folder per config), where an app's build finds it (RUYAKIT_IMPORT_DIR, as
# ruyakit and ruyaplatform) and a test executable loads it.
set_target_properties(ruyaapphost PROPERTIES
    RUNTIME_OUTPUT_DIRECTORY "${PROJECT_BINARY_DIR}"
    LIBRARY_OUTPUT_DIRECTORY "${PROJECT_BINARY_DIR}"
    ARCHIVE_OUTPUT_DIRECTORY "${PROJECT_BINARY_DIR}")

# In the extension's lib/ (the extension point's add-ld-path), beside libruyakit.
install(TARGETS ruyaapphost LIBRARY DESTINATION ${CMAKE_INSTALL_LIBDIR} RUNTIME DESTINATION ${CMAKE_INSTALL_BINDIR})

# The cues AppSfx plays (ADR-015 A4.4): the bundled theme from its one source tree, shell/sounds/dreamglass
# (the extension's flatpak module takes that folder as a source beside the kit), installed to
# share/sounds/dreamglass: theme.json and every cue file it names but the startup cue; the ambient bed is not a
# cue. AppSfx finds them there (RUYAAPPHOST_SOUNDS_DIR). Their licence goes beside the fonts' (../CMakeLists.txt).
set(RUYAAPPHOST_SOUND_SOURCE "${CMAKE_CURRENT_SOURCE_DIR}/../../sounds")
set(_theme_dir "${RUYAAPPHOST_SOUND_SOURCE}/dreamglass")
set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${_theme_dir}/theme.json")
file(READ "${_theme_dir}/theme.json" _theme)
string(JSON _cue_count LENGTH "${_theme}" cues)
math(EXPR _cue_last "${_cue_count} - 1")
set(_cue_files "${_theme_dir}/theme.json")
foreach(_i RANGE ${_cue_last})
    string(JSON _cue MEMBER "${_theme}" cues ${_i})
    if(NOT _cue STREQUAL "startup")
        string(JSON _cue_file GET "${_theme}" cues ${_cue})
        list(APPEND _cue_files "${_theme_dir}/${_cue_file}")
    endif()
endforeach()
install(FILES ${_cue_files} DESTINATION ${CMAKE_INSTALL_DATADIR}/sounds/dreamglass)
install(FILES "${_theme_dir}/LICENSE-Sounds.txt" DESTINATION ${CMAKE_INSTALL_DATADIR}/licenses/ruyaos)
target_compile_definitions(RuyaAppHostObjects PRIVATE
    RUYAAPPHOST_SOUNDS_DIR="${CMAKE_INSTALL_PREFIX}/${CMAKE_INSTALL_DATADIR}/sounds")

# tst_ruyaapphost: the conformance tests of the ui.json providers (a good file, malformed, out of range,
# missing, a rename seen live, another profile's folder never read; the InputSource), of the app's pad
# (PadKeys: Accept by pad1Confirm, repeat, releases, no Guide), of AppSfx through a recording CuePlayer (the
# cue's file and gain, dry, no socket; every Sfx cue has a file in the source theme), of the default player's
# life (MixedCuePlayer) and of install() in an engine.
if(RUYAKIT_BUILD_TESTS)
    find_package(Qt6 REQUIRED COMPONENTS Test)
    qt_add_executable(tst_ruyaapphost tests/tst_ruyaapphost.cpp ../tests/FakePadIo.h)
    set_target_properties(tst_ruyaapphost PROPERTIES AUTOMOC ON RUNTIME_OUTPUT_DIRECTORY "${PROJECT_BINARY_DIR}")
    target_link_libraries(tst_ruyaapphost PRIVATE RuyaAppHostObjects Qt6::Test)
    # PadKeys' pad is played through FakePadIo (RUY-1788, ../tests).
    target_include_directories(tst_ruyaapphost PRIVATE ../tests)
    target_compile_definitions(tst_ruyaapphost PRIVATE RUYAKIT_IMPORT_DIR="${CMAKE_BINARY_DIR}"
                               RUYA_SOUND_SOURCE="${RUYAAPPHOST_SOUND_SOURCE}")
    add_dependencies(tst_ruyaapphost ruyakitplugin)
    add_test(NAME ruyaapphost COMMAND tst_ruyaapphost)

    # The built library as an app links it: install() is there and fills the kit's hooks (RUY-2200).
    qt_add_executable(tst_apphost_library tests/tst_apphost_library.cpp)
    set_target_properties(tst_apphost_library PROPERTIES AUTOMOC ON RUNTIME_OUTPUT_DIRECTORY "${PROJECT_BINARY_DIR}")
    target_link_libraries(tst_apphost_library PRIVATE ruyaapphost Qt6::Test)
    target_compile_definitions(tst_apphost_library PRIVATE RUYAKIT_IMPORT_DIR="${CMAKE_BINARY_DIR}")
    add_dependencies(tst_apphost_library ruyakitplugin)
    add_test(NAME apphost_library COMMAND tst_apphost_library)
endif()
