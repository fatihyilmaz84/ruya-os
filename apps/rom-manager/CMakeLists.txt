cmake_minimum_required(VERSION 3.21)
# The ROM Manager (org.ruyaos.RomManager, ADR-015 A1, RUY-1408): a first-party app on RuyaKit and the
# RuyaPlatform bindings, QML with a thin C++ host. A project of its own that finds the kit as an app does in
# the runtime extension: in an import folder (RUYAKIT_IMPORT_DIR) that holds the RuyaKit and RuyaPlatform
# modules, here the kit's standalone SHARED build (cmake -S shell/kit; dev.ps1 passes shell\build-kit-win,
# CI shell/build-kit; in the image's Flatpak build the extension's /app/ruyaos/qml, org.ruyaos.RomManager.json,
# RUY-1643). Never add_subdirectory(shell/kit) (the kit
# would be built a second time) and never a copy or a static kit inside the app (ADR-015 A1.1): the app
# links the kit's shared library for its C++ API (RuyaKit::loadFonts, LanguageLoader) and the app host's
# (RuyaAppHost::install(), ADR-015 A4; the test runner does not install it) and loads both QML
# modules from the import path at run time. The kit exports no CMake package, so its libraries are
# imported targets over the build's files.
project(rom-manager VERSION 0.1.0 LANGUAGES CXX)

option(ROMMANAGER_BUILD_TESTS "Build the app's Qt Quick tests (tst_rommanager)" ON)
set(RUYAKIT_IMPORT_DIR "" CACHE PATH "The kit's standalone build folder (cmake -S shell/kit), which holds RuyaKit/ and RuyaPlatform/")
if(NOT EXISTS "${RUYAKIT_IMPORT_DIR}/RuyaKit/qmldir" OR NOT EXISTS "${RUYAKIT_IMPORT_DIR}/RuyaPlatform/qmldir")
    message(FATAL_ERROR "RUYAKIT_IMPORT_DIR (\"${RUYAKIT_IMPORT_DIR}\") must be a built kit: cmake -S shell/kit -B <dir>, then -DRUYAKIT_IMPORT_DIR=<dir>")
endif()

find_package(Qt6 6.8 REQUIRED COMPONENTS Gui Quick LinguistTools)
qt_standard_project_setup(REQUIRES 6.8)

# The kit's C++ API: its headers from the sources (shell/kit/src), its shared library from the build (beside
# the import folder's modules; a multi-config generator puts it in the config's folder) or, in the installed
# extension, from lib/ beside qml/ (shell/kit/CMakeLists.txt's install rules).
set(RUYAKIT_SOURCE_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../../shell/kit")
find_library(RUYAKIT_LIBRARY NAMES ruyakit PATHS "${RUYAKIT_IMPORT_DIR}" "${RUYAKIT_IMPORT_DIR}/../lib" PATH_SUFFIXES Release NO_DEFAULT_PATH REQUIRED)
add_library(RuyaKit::ruyakit UNKNOWN IMPORTED)
set_target_properties(RuyaKit::ruyakit PROPERTIES
    IMPORTED_LOCATION "${RUYAKIT_LIBRARY}"
    INTERFACE_INCLUDE_DIRECTORIES "${RUYAKIT_SOURCE_DIR}/src"
    INTERFACE_COMPILE_DEFINITIONS RUYAKIT_SHARED
    INTERFACE_LINK_LIBRARIES "Qt6::Gui;Qt6::Quick")
# The kit's app host (ADR-015 A4, RUY-1783): RuyaAppHost::install() fills the kit's hooks (the ui.json theme).
# Its library sits beside the kit's, its headers in shell/kit/apphost.
find_library(RUYAAPPHOST_LIBRARY NAMES ruyaapphost PATHS "${RUYAKIT_IMPORT_DIR}" "${RUYAKIT_IMPORT_DIR}/../lib" PATH_SUFFIXES Release NO_DEFAULT_PATH REQUIRED)
add_library(RuyaKit::apphost UNKNOWN IMPORTED)
set_target_properties(RuyaKit::apphost PROPERTIES
    IMPORTED_LOCATION "${RUYAAPPHOST_LIBRARY}"
    INTERFACE_INCLUDE_DIRECTORIES "${RUYAKIT_SOURCE_DIR}/apphost"
    INTERFACE_LINK_LIBRARIES "RuyaKit::ruyakit;Qt6::Gui;Qt6::Qml")

# Everything except main() is a static QML module, so the app and its tests share it (the shell's pattern).
# IMPORT_PATH: qmlcachegen and qmllint resolve RuyaKit and RuyaPlatform in the kit's build.
qt_add_library(rommanager STATIC)
qt_add_qml_module(rommanager
    URI RomManager
    VERSION 1.0
    # The module's folder ends in its target path, as qmllint expects.
    OUTPUT_DIRECTORY ${CMAKE_BINARY_DIR}/RomManager
    QML_FILES
        qml/RomManagerWindow.qml
        qml/RomManagerApp.qml
        qml/RomLibrary.qml
        qml/RomSettings.qml
        qml/RomPage.qml
        qml/RomStatePanel.qml
        qml/RomGrid.qml
        qml/RomGameGrid.qml
        qml/RomEntries.qml
        qml/modelSync.js
        qml/RomSystemsPage.qml
        qml/RomStoragePage.qml
        qml/RomPlacePage.qml
        qml/RomImportPage.qml
        qml/RomSettingsPage.qml
        qml/RomSystemPage.qml
        qml/RomGamePage.qml
        qml/RomSheet.qml
        qml/RomSystemList.qml
        qml/RomJumps.qml
        qml/RomFixSheet.qml
        qml/RomChoice.qml
        qml/RomMovePage.qml
        qml/RomMoveSheet.qml
        qml/RomNeedsPage.qml
        qml/RomRemoval.qml
        qml/RomEntry.qml
        qml/RomFiling.qml
        qml/RomRequest.qml
        qml/RomAnswer.qml
        qml/RomAgain.qml
        qml/RomJobs.qml
        qml/RomJobRow.qml
        qml/RomJobRows.qml
        qml/RomCaption.qml
        qml/RomConfirmDialog.qml
        qml/RomLeaveCard.qml
        qml/RomCancelDialog.qml
    IMPORT_PATH "${RUYAKIT_IMPORT_DIR}"
)
target_link_libraries(rommanager PRIVATE Qt6::Quick)

# The app's strings, compiled to :/i18n/rommanager_<lang>.qm; the kit's LanguageLoader installs them with the
# kit's own (main.cpp). English is the source language; its .ts carries the plural forms. Refresh the .ts
# files with the update_translations target of this build (docs/dev-setup.md).
qt_add_translations(rommanager
    TS_FILES i18n/rommanager_en.ts i18n/rommanager_tr.ts
    RESOURCE_PREFIX /i18n
    LUPDATE_OPTIONS -locations relative
)

qt_add_executable(rom-manager src/main.cpp)
target_link_libraries(rom-manager PRIVATE Qt6::Gui Qt6::Quick rommanagerplugin RuyaKit::ruyakit RuyaKit::apphost)

include(GNUInstallDirs)
install(TARGETS rom-manager RUNTIME DESTINATION ${CMAKE_INSTALL_BINDIR})
install(FILES data/org.ruyaos.RomManager.desktop DESTINATION ${CMAKE_INSTALL_DATADIR}/applications)
install(FILES data/org.ruyaos.RomManager.metainfo.xml DESTINATION ${CMAKE_INSTALL_DATADIR}/metainfo)

# tst_rommanager: the app's Qt Quick tests, offscreen on the mock backends (RUYA_SERVICES=mock), with the kit's
# test support (RuyaKitTestSupport: the `windowGuard` every test's init() asks, the theme `hooks`), built by the
# kit's standalone build beside its library.
if(ROMMANAGER_BUILD_TESTS)
    find_package(Qt6 REQUIRED COMPONENTS QuickTest Test)
    find_library(RUYAKIT_TEST_SUPPORT_LIBRARY NAMES RuyaKitTestSupport PATHS "${RUYAKIT_IMPORT_DIR}" PATH_SUFFIXES Release NO_DEFAULT_PATH REQUIRED)
    add_library(RuyaKit::TestSupport STATIC IMPORTED)
    set_target_properties(RuyaKit::TestSupport PROPERTIES
        IMPORTED_LOCATION "${RUYAKIT_TEST_SUPPORT_LIBRARY}"
        INTERFACE_INCLUDE_DIRECTORIES "${RUYAKIT_SOURCE_DIR}/testsupport"
        INTERFACE_LINK_LIBRARIES "Qt6::Gui;Qt6::Quick;Qt6::Test;RuyaKit::ruyakit")
    enable_testing()
    qt_add_executable(tst_rommanager tests/tst_rommanager.cpp)
    target_link_libraries(tst_rommanager PRIVATE Qt6::Quick Qt6::QuickTest rommanagerplugin RuyaKit::ruyakit RuyaKit::TestSupport)
    target_compile_definitions(tst_rommanager PRIVATE
        QUICK_TEST_SOURCE_DIR="${CMAKE_CURRENT_SOURCE_DIR}/tests"
        RUYAKIT_IMPORT_DIR="${RUYAKIT_IMPORT_DIR}")
    add_test(NAME rommanager COMMAND tst_rommanager)
    set_tests_properties(rommanager PROPERTIES ENVIRONMENT "RUYA_SERVICES=mock")
endif()
