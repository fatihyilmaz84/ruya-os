cmake_minimum_required(VERSION 3.21)
project(ruya-shell VERSION 0.1.0 LANGUAGES C CXX)

option(RUYA_BUILD_TESTS "Build the Qt Quick tests" ON)
# The image build turns this on (image/Containerfile): ruya-shell is then the Wayland compositor
# (compositor/, ADR-002 option A, T-130). Needs QtWaylandCompositor, which the Windows kit lacks.
option(RUYA_COMPOSITOR "Build ruya-shell as the Wayland compositor (Linux)" OFF)
# The bundled sound theme (T-227, T-294) is installed as files (/usr/share/ruyaos/sounds/dreamglass) and the shell
# reads it there, so the image build (RUYA_COMPOSITOR=ON) does not embed a second copy of its 1.1 MB. The Windows
# build and the Linux test build keep the resource (the dev build's theme, and the fallback if the folder is missing).
if(RUYA_COMPOSITOR)
    set(_ruya_sounds_default OFF)
else()
    set(_ruya_sounds_default ON)
endif()
option(RUYA_SOUNDS_RESOURCE "Embed the bundled sound theme in the binary" ${_ruya_sounds_default})

find_package(Qt6 6.8 REQUIRED COMPONENTS Gui Network Quick Multimedia DBus LinguistTools)
# ScreenPower (T-202) calls QPlatformScreen::setPowerState, a private QPA header. `GuiPrivate` is a
# find_package component only from Qt 6.9; Qt 6.8 (the floor, root CLAUDE.md) offers Qt6::GuiPrivate
# with the Gui package, so asking for the component there would fail the configure step.
if(Qt6_VERSION VERSION_GREATER_EQUAL 6.9)
    find_package(Qt6 6.9 REQUIRED COMPONENTS GuiPrivate)
endif()
qt_standard_project_setup(REQUIRES 6.8)

# RuyaKit (ADR-015, RUY-1404): the tokens, the glass family and the components the shell shares with
# apps, a QML module of its own built from shell/kit once (STATIC here). RuyaShell re-exports it
# (IMPORTS below), so a shell file needs no `import RuyaKit`. A file is listed in one of the two
# modules only (scripts/lint-kit-boundary.ps1). Its test support (WindowGuard, RUY-1568) is built with the tests.
set(RUYAKIT_TEST_SUPPORT ${RUYA_BUILD_TESTS})
add_subdirectory(kit)
# The kit's strings are in its own catalogue (kit/i18n), so the shell's lupdate leaves its targets out.
set_property(DIRECTORY kit PROPERTY QT_EXCLUDE_FROM_TRANSLATION ON)

# Everything except main() and the kit is a static QML module, so the app and the tests share it.
qt_add_library(ruyashell STATIC)

set_source_files_properties(qml/SoundPlayer.qml qml/PowerChoices.qml qml/Notifications.qml qml/DeviceIcons.qml qml/ControllerPads.qml qml/GameControls.qml qml/BluetoothText.qml qml/SoundThemeText.qml qml/ProfileStatus.qml qml/ProfileLooks.qml qml/DurationText.qml qml/ArtRoles.qml qml/DisplayText.qml qml/ThermalText.qml qml/DriveHealth.qml qml/PlayTrust.qml qml/PlayCopy.qml qml/NamedToasts.qml qml/RunnerText.qml qml/InstallationText.qml qml/PortCopy.qml qml/GameOptions.qml qml/PermissionText.qml qml/AppName.qml qml/IdleClock.qml qml/SearchText.qml qml/LibraryQuery.qml qml/TextTemplate.qml qml/GamePageText.qml qml/RunningWork.qml qml/GameDrives.qml qml/GameDriveText.qml qml/GameDriveAway.qml PROPERTIES QT_QML_SINGLETON_TYPE TRUE)

qt_add_qml_module(ruyashell
    URI RuyaShell
    VERSION 1.0
    OUTPUT_DIRECTORY ${CMAKE_CURRENT_BINARY_DIR}/RuyaShell   # lets qmllint resolve the module
    IMPORTS RuyaKit   # every `import RuyaShell` sees RuyaKit's types too
    SOURCES
        src/profiles/ProfilesAnswers.h src/profiles/ProfilesBackend.h src/profiles/ProfileColors.h src/profiles/ProfileAvatars.h
        src/profiles/FreeLooks.h
        src/profiles/ProfileRecords.h
        src/profiles/MockProfilesBackend.h src/profiles/MockProfilesBackend.cpp
        src/profiles/DBusProfilesBackend.h src/profiles/DBusProfilesBackend.cpp
        src/profiles/Profiles.h src/profiles/Profiles.cpp
        src/settings/DeviceSettings.h src/settings/DeviceSettings.cpp
        src/kithost/ShellKit.h src/kithost/ShellKit.cpp
        src/kithost/KitUiWriter.h src/kithost/KitUiWriter.cpp
        src/system/SystemInfo.h src/system/SystemInfo.cpp
        src/system/SystemDetailsBackend.h
        src/system/MockSystemDetailsBackend.h src/system/MockSystemDetailsBackend.cpp
        src/system/DBusSystemDetailsBackend.h src/system/DBusSystemDetailsBackend.cpp
        src/system/SystemDetails.h src/system/SystemDetails.cpp
        src/system/SystemdWatchdog.h src/system/SystemdWatchdog.cpp
        src/audio/AudioBackend.h
        src/audio/MockAudioBackend.h src/audio/MockAudioBackend.cpp
        src/audio/DBusAudioBackend.h src/audio/DBusAudioBackend.cpp
        src/audio/Audio.h src/audio/Audio.cpp
        src/network/NetworkBackend.h
        src/network/MockNetworkBackend.h src/network/MockNetworkBackend.cpp
        src/network/DBusNetworkBackend.h src/network/DBusNetworkBackend.cpp
        src/network/Network.h src/network/Network.cpp
        src/bluetooth/BluetoothBackend.h
        src/bluetooth/MockBluetoothBackend.h src/bluetooth/MockBluetoothBackend.cpp
        src/bluetooth/DBusBluetoothBackend.h src/bluetooth/DBusBluetoothBackend.cpp
        src/bluetooth/Bluetooth.h src/bluetooth/Bluetooth.cpp
        src/battery/BatteryBackend.h
        src/battery/MockBatteryBackend.h src/battery/MockBatteryBackend.cpp
        src/battery/DBusBatteryBackend.h src/battery/DBusBatteryBackend.cpp
        src/battery/Batteries.h src/battery/Batteries.cpp
        src/platform/PlatformBackend.h src/platform/RequestBook.h
        src/platform/MockPlatformBackend.h src/platform/MockPlatformBackend.cpp
        src/platform/DBusPlatformBackend.h src/platform/DBusPlatformBackend.cpp
        src/platform/Platform.h src/platform/Platform.cpp
        src/dbus/DBusValues.h
        src/gamedata/GameDataBackend.h src/gamedata/GameDataFilter.h src/gamedata/GameDataEntry.h
        src/gamedata/MockGameDataBackend.h src/gamedata/MockGameDataBackend.cpp
        src/gamedata/DBusGameDataBackend.h src/gamedata/DBusGameDataBackend.cpp
        src/gamedata/GameData.h src/gamedata/GameData.cpp
        src/gamedata/GameDataImport.h src/gamedata/GameDataJobBook.h src/gamedata/GameDataJobBook.cpp
        src/gamedata/ImportSession.h src/gamedata/ImportSession.cpp
        src/common/AppId.h src/common/DBusRead.h src/common/ListLog.h src/common/ProfileId.h src/common/UserAcl.h
        src/time/TimeBackend.h
        src/time/MockTimeBackend.h src/time/MockTimeBackend.cpp
        src/time/DBusTimeBackend.h src/time/DBusTimeBackend.cpp
        src/time/TimeZone.h src/time/TimeZone.cpp
        src/display/DisplayBackend.h
        src/display/MockDisplayBackend.h src/display/MockDisplayBackend.cpp
        src/display/DBusDisplayBackend.h src/display/DBusDisplayBackend.cpp
        src/display/Display.h src/display/Display.cpp
        src/thermal/ThermalBackend.h
        src/thermal/MockThermalBackend.h src/thermal/MockThermalBackend.cpp
        src/thermal/DBusThermalBackend.h src/thermal/DBusThermalBackend.cpp
        src/thermal/Thermal.h src/thermal/Thermal.cpp
        src/storage/StorageBackend.h
        src/storage/MockStorageBackend.h src/storage/MockStorageBackend.cpp
        src/storage/DBusStorageBackend.h src/storage/DBusStorageBackend.cpp
        src/storage/Storage.h src/storage/Storage.cpp
        src/store/StoreBackend.h src/store/JobBook.h src/store/JobBook.cpp src/store/JobQueue.h src/store/JobQueue.cpp
        src/store/MockStoreBackend.h src/store/MockStoreBackend.cpp
        src/store/DBusStoreBackend.h src/store/DBusStoreBackend.cpp
        src/store/Store.h src/store/Store.cpp
        src/play/PlayBackend.h
        src/play/MockPlayBackend.h src/play/MockPlayBackend.cpp
        src/play/DBusPlayBackend.h src/play/DBusPlayBackend.cpp src/play/PlayInfoRecord.h
        src/play/Play.h src/play/Play.cpp
        src/library/LibraryBackend.h
        src/library/MockLibraryBackend.h src/library/MockLibraryBackend.cpp
        src/library/MockHomeLayout.h src/library/MockHomeLayout.cpp
        src/library/DBusLibraryBackend.h src/library/DBusLibraryBackend.cpp src/library/LibraryItemRecord.h
        src/library/Library.h src/library/Library.cpp
        src/update/UpdateBackend.h
        src/update/MockUpdateBackend.h src/update/MockUpdateBackend.cpp
        src/update/DBusUpdateBackend.h src/update/DBusUpdateBackend.cpp
        src/update/Update.h src/update/Update.cpp
        src/session/SessionSignals.h
        src/session/SessionBackend.h
        src/session/MockSessionBackend.h src/session/MockSessionBackend.cpp
        src/session/DBusSessionBackend.h src/session/DBusSessionBackend.cpp
        src/session/Session.h src/session/Session.cpp
        src/session/AppGate.h src/session/AppGate.cpp
        src/usage/UsageBackend.h
        src/usage/MockUsageBackend.h src/usage/MockUsageBackend.cpp
        src/usage/DBusUsageBackend.h src/usage/DBusUsageBackend.cpp
        src/usage/UsageStats.h src/usage/UsageStats.cpp
        src/usage/Usage.h src/usage/Usage.cpp
        src/power/PowerBackend.h
        src/power/MockPowerBackend.h src/power/MockPowerBackend.cpp
        src/power/DBusPowerBackend.h src/power/DBusPowerBackend.cpp
        src/power/Power.h src/power/Power.cpp
        src/power/IdleInhibit.h src/power/IdleInhibit.cpp
        src/power/MonotonicClock.h src/power/MonotonicClock.cpp
        src/power/ScreenPower.h src/power/ScreenPower.cpp
        src/input/KeyRouter.h src/input/KeyRouter.cpp
        src/input/EmergencyReader.h src/input/EmergencyReader.cpp
        src/input/InputBackend.h
        src/input/InputProfileCalls.h src/input/InputProfileCalls.cpp
        src/input/MockInputProfiles.h src/input/MockInputProfiles.cpp
        src/input/MockInputBackend.h src/input/MockInputBackend.cpp
        src/input/DBusInputBackend.h src/input/DBusInputBackend.cpp
        src/input/Input.h src/input/Input.cpp
        src/probe/PageProbe.h src/probe/PageProbe.cpp src/probe/HubProbe.h src/probe/HubProbe.cpp
        src/wallpaper/Wallpapers.h src/wallpaper/Wallpapers.cpp
        src/art/MockArt.h
        src/sound/SoundThemeCheck.h src/sound/SoundThemeCheck.cpp
        src/sound/SoundThemes.h src/sound/SoundThemes.cpp
        src/sound/SoundCue.h src/sound/SoundCue.cpp
        src/sound/PlayerSound.h src/sound/PlayerSound.cpp
        src/performance/FrameMeter.h src/performance/FrameMeter.cpp
        src/performance/VblankClock.h src/performance/FramePacer.h src/performance/FramePacer.cpp
        src/performance/PerformanceBackend.h
        src/performance/MockPerformanceBackend.h src/performance/MockPerformanceBackend.cpp
        src/performance/DBusPerformanceBackend.h src/performance/DBusPerformanceBackend.cpp
        src/performance/Performance.h src/performance/Performance.cpp
        src/gamesettings/GameSettingsSchema.h src/gamesettings/GameSettingsSchema.cpp
        src/notifications/NotificationsBackend.h
        src/notifications/MockNotificationsBackend.h src/notifications/MockNotificationsBackend.cpp
        src/notifications/DBusNotificationsBackend.h src/notifications/DBusNotificationsBackend.cpp
        src/notifications/NotificationCentre.h src/notifications/NotificationCentre.cpp
        src/gamesettings/GameSettings.h src/gamesettings/GameSettings.cpp
    QML_FILES
        qml/Main.qml
        qml/Shell.qml
        qml/SoundPlayer.qml
        qml/AmbientLoop.qml
        qml/ThermalText.qml
        qml/DriveHealth.qml
        qml/Notifications.qml
        qml/DeviceIcons.qml
        qml/ControllerPads.qml
        qml/PadNumbering.qml
        qml/BluetoothText.qml
        qml/NamedToasts.qml
        qml/ProfileStatus.qml
        qml/SoundThemeText.qml
        qml/DisplayText.qml
        qml/ModeConfirm.qml
        qml/OutputConfirm.qml
        qml/OutputPicker.qml
        qml/TrialConfirm.qml
        qml/ModePicker.qml
        qml/Setup.qml
        qml/PerformanceReadout.qml
        qml/NamedText.qml
        qml/ToastLayer.qml
        qml/VolumeOsd.qml
        qml/PlayTrust.qml
        qml/PlayCopy.qml
        qml/RunnerText.qml
        qml/InstallationText.qml
        qml/PortCopy.qml
        qml/PermissionText.qml
        qml/AppName.qml
        qml/InstallSourcesPage.qml
        qml/InstallPackagePage.qml
        qml/InstallConfirmSheet.qml
        qml/InstallResultDialog.qml
        qml/TrustRow.qml
        qml/SignerSheet.qml
        qml/PermissionList.qml
        qml/TrailerPlayer.qml
        qml/PlayerChip.qml
        qml/Backdrop.qml
        qml/WallpaperLayer.qml
        qml/WallpaperPicker.qml
        qml/ProfilePicker.qml
        qml/WhosPlaying.qml
        qml/ControllerPairHint.qml
        qml/ControllerOnboarding.qml
        qml/ControllerToasts.qml
        qml/ButtonTest.qml
        qml/ButtonTestPage.qml
        qml/PadDiagram.qml
        qml/GameControls.qml
        qml/ControlsIntro.qml
        qml/ControlsPage.qml
        qml/ControlsImportPicker.qml
        qml/RemapPage.qml
        qml/RemapCapture.qml
        qml/StickPage.qml
        qml/StickPlot.qml
        qml/ProfileCard.qml
        qml/PinPad.qml
        qml/Page.qml
        qml/ComingSoon.qml
        qml/LibraryPage.qml
        qml/GamesPage.qml
        qml/AppsPage.qml
        qml/MediaPage.qml
        qml/StorePage.qml
        qml/AppDetailPage.qml
        qml/ArtGrid.qml
        qml/LibraryCardState.qml
        qml/HeroBlock.qml
        qml/HeroShade.qml
        qml/CoverMove.qml
        qml/HomeBed.qml
        qml/HomeColumn.qml
        qml/HomeRow.qml
        qml/RowsShade.qml
        qml/HomeRowModel.qml
        qml/HomeReorder.qml
        qml/HomePane.qml
        qml/IdModel.qml
        qml/OptionsMenu.qml
        qml/SectionNav.qml
        qml/IdleClock.qml
        qml/ScreenSaver.qml
        qml/PowerSavingPane.qml
        qml/GlyphHalo.qml
        qml/TopBarInk.qml
        qml/TopBarLight.qml
        qml/GameAbout.qml
        qml/GameInformation.qml
        qml/GameLinks.qml
        qml/GameManage.qml
        qml/GamePageHeader.qml
        qml/GamePageItem.qml
        qml/GamePageJob.qml
        qml/GamePageSheets.qml
        qml/GamePageText.qml
        qml/GamePermissions.qml
        qml/BatteryChip.qml
        qml/BatteryMore.qml
        qml/BatteryListModal.qml
        qml/SettingsPage.qml
        qml/PowerPage.qml
        qml/PowerConfirm.qml
        qml/UninstallConfirm.qml
        qml/RomDoorDialog.qml
        qml/ManageConfirm.qml
        qml/GameDrives.qml
        qml/GameDriveText.qml
        qml/GameDriveCard.qml
        qml/GameDriveAway.qml
        qml/DriveLeaveCard.qml
        qml/ManageDrive.qml
        qml/JobResult.qml
        qml/JobResultSheet.qml
        qml/ProblemList.qml
        qml/AccessCard.qml
        qml/AccessPicker.qml
        qml/ImportSheet.qml
        qml/SearchText.qml
        qml/LibraryQuery.qml
        qml/RomDoorHost.qml
        qml/GuideHold.qml
        qml/GuideHoldLayer.qml
        qml/PowerChoices.qml
        qml/PowerCard.qml
        qml/PointerCatcher.qml
        qml/HubPause.qml
        qml/HubPerformanceTab.qml
        qml/HubPowerTab.qml
        qml/HubRow.qml
        qml/HubRowContent.qml
        qml/HubRowList.qml
        qml/HubTab.qml
        qml/HubTrayGlyphs.qml
        qml/HubTabs.qml
        qml/HubTabName.qml
        qml/QuickMenu.qml
        qml/HubAppsTab.qml
        qml/HubAudioTab.qml
        qml/HubControllersTab.qml
        qml/HubAppRow.qml
        qml/AcceptGuard.qml
        qml/HubEmpty.qml
        qml/RunningWork.qml
        qml/HubNotificationsTab.qml
        qml/NotificationRow.qml
        qml/NotificationCentreView.qml
        qml/NotificationItems.qml
        qml/SideCover.qml
        qml/NotificationsPage.qml
        qml/NotificationsPane.qml
        qml/PrivacyPane.qml
        qml/LaunchSplash.qml
        qml/ThermalNotice.qml
        qml/ThermalPolicy.qml
        qml/ProfilePaneBase.qml
        qml/PadControlsPage.qml
        qml/MyProfilePane.qml
        qml/ManageProfilesPane.qml
        qml/ManagedProfilePage.qml
        qml/PersonPage.qml
        qml/EditProfilePage.qml
        qml/ProfileChanges.qml
        qml/ProfileLooks.qml
        qml/LookRow.qml
        qml/LookSheet.qml
        qml/LookSlot.qml
        qml/AppPermissionsPage.qml
        qml/RomKeyChoices.qml
        qml/CompatibilityPage.qml
        qml/GameOptions.qml
        qml/GameOptionsPage.qml
        qml/PlayWithPicker.qml
        qml/PlayWithSource.qml
        qml/PlayWithState.qml
        qml/PortCopyState.qml
        qml/GameLinkRow.qml
        qml/ManageDefaultApp.qml
        qml/ManagePlay.qml
        qml/InstallationChoice.qml
        qml/ProfileAddFlow.qml
        qml/ProfileAddSheet.qml
        qml/ProfileManageFlow.qml
        qml/ChangePinFlow.qml
        qml/DisplayPane.qml
        qml/AudioPane.qml
        qml/NetworkPane.qml
        qml/BluetoothDeviceActions.qml
        qml/BluetoothPane.qml
        qml/ControllersPane.qml
        qml/ControllerPage.qml
        qml/PadGone.qml
        qml/PadTest.qml
        qml/StoragePane.qml
        qml/SystemPane.qml
        qml/ZoneChooser.qml
        qml/ZonePicker.qml
        qml/AboutPane.qml
        qml/SystemInfoPage.qml
        qml/SystemInfoRows.qml
        qml/ActivityPage.qml
        qml/ActivityGamePage.qml
        qml/GameActivity.qml
        qml/ScreenshotRow.qml
        qml/ScreenshotViewer.qml
        qml/DurationText.qml
        qml/TextTemplate.qml
        qml/ArtRoles.qml
        qml/UsagePresence.qml
        qml/InputRoute.qml
        qml/LaunchPads.qml
        qml/RemovedGameControls.qml
        qml/ControllerChoice.qml
    RESOURCES
        src/gamesettings/mock-game-settings.json
        assets/wallpapers/catalog.json
        assets/wallpapers/dusk.jpg
        assets/wallpapers/aurora.jpg
        assets/wallpapers/ember.jpg
        assets/wallpapers/lagoon.jpg
        assets/wallpapers/orchid.jpg
        assets/wallpapers/daybreak.jpg
)

# A development host has no image: the avatar pictures are the repository's (ProfileAvatars.h).
if(NOT CMAKE_SYSTEM_NAME STREQUAL "Linux")
    target_compile_definitions(ruyashell PRIVATE
        RUYA_LOOKS_SOURCE_DIR="${CMAKE_CURRENT_SOURCE_DIR}/../image/rootfs/usr/share/ruyaos/looks")
endif()

if(RUYA_SOUNDS_RESOURCE)
    qt_target_qml_sources(ruyashell
        RESOURCES
            sounds/dreamglass/navigate.wav
            sounds/dreamglass/select.wav
            sounds/dreamglass/back.wav
            sounds/dreamglass/error.wav
            sounds/dreamglass/notification.wav
            sounds/dreamglass/warning.wav
            sounds/dreamglass/open.wav
            sounds/dreamglass/close.wav
            sounds/dreamglass/page.wav
            sounds/dreamglass/volume.wav
            sounds/dreamglass/startup.wav
            sounds/dreamglass/toggle-on.wav
            sounds/dreamglass/toggle-off.wav
            sounds/dreamglass/ambient.flac
            sounds/dreamglass/theme.json
            sounds/dreamglass/README.md
            sounds/dreamglass/LICENSE-Sounds.txt
    )
endif()

# qmltyperegistrar includes the QML_ELEMENT headers by file name.
target_include_directories(ruyashell PUBLIC src/kithost src/profiles src/settings src/audio src/network src/bluetooth src/battery src/time src/display src/thermal src/storage src/system src/power src/store src/play src/library src/update src/session src/usage src/input src/probe src/wallpaper src/sound src/art src/gamesettings src/notifications src/platform src/gamedata src/dbus src/common)
# Qt6::GuiPrivate: ScreenPower calls QPlatformScreen::setPowerState (DPMS under eglfs_kms, T-202).
target_include_directories(ruyashell PUBLIC src/performance)   # T-451
target_link_libraries(ruyashell PRIVATE Qt6::Network Qt6::Quick Qt6::Multimedia Qt6::DBus Qt6::GuiPrivate)
# ShellKit (src/kithost) holds the shell's providers of RuyaKit's ThemeSource, Sfx and InputSource.
target_link_libraries(ruyashell PUBLIC ruyakit)
# The emergency reader (src/input/EmergencyReader) reads the pads with the kit's private pad library
# (RuyaKitPads, kit/CMakeLists.txt: PadDevices, PadMapper; ADR-015 A3.3): one copy, shell -> kit.
# PUBLIC: EmergencyReader.h, a header of this module, includes PadDevices.h.
target_link_libraries(ruyashell PUBLIC RuyaKitPads)
# The connection to the sound server, the player of the UI cues and their WAV reader (RuyaKitCues, kit/CMakeLists.txt;
# ADR-015 A4.3 amendments): SoundCue, PlayerSound and the sound theme checker (src/sound) use it, shell -> kit.
target_link_libraries(ruyashell PUBLIC RuyaKitCues)

# Visual Studio generators skip qmltyperegistrar on the first build after a header changed, so a
# new QML_ELEMENT type is "not defined" until the second build, and a removed one breaks the
# compile (T-116). Other generators order these steps correctly.
# See cmake/GuardStaleQmlTypes.cmake; every module of C++ types needs the call (scripts/lint-qmltypes-guard.ps1).
include(cmake/GuardStaleQmlTypes.cmake)
ruya_guard_stale_qmltypes(ruyashell CMAKELISTS "${CMAKE_CURRENT_LIST_FILE}"
    OUTPUTS "${CMAKE_CURRENT_BINARY_DIR}/ruyashell_qmltyperegistrations.cpp"
            "${CMAKE_CURRENT_BINARY_DIR}/RuyaShell/ruyashell.qmltypes")

qt_add_executable(ruya-shell src/main.cpp)
target_link_libraries(ruya-shell PRIVATE Qt6::Gui Qt6::Quick ruyashellplugin ruyakitplugin)
target_include_directories(ruya-shell PRIVATE src/sound)   # --check-sound-theme (T-227) uses the checker without the UI
target_include_directories(ruya-shell PRIVATE src/performance)   # FramePacer's switch (RUY-2559)
target_include_directories(ruya-shell PRIVATE src/system)  # the systemd watchdog (RUY-483), started from main.cpp
target_include_directories(ruya-shell PRIVATE src/kithost kit/src)   # ShellKit and RuyaKit.h (fonts, RUY-1404)

# A module of its own, outside RuyaShell, so qmllint, lupdate and the tests (Windows) never see it.
if(RUYA_COMPOSITOR)
    find_package(Qt6 REQUIRED COMPONENTS WaylandCompositor)
    qt_add_library(ruyacompositor STATIC)
    qt_add_qml_module(ruyacompositor
        URI RuyaCompositor
        VERSION 1.0
        QML_FILES compositor/Compositor.qml
        SOURCES compositor/IdleInhibitManager.h compositor/IdleInhibitManager.cpp
                compositor/ProfileSockets.h compositor/ProfileSockets.cpp
                compositor/DrmVblankClock.h compositor/DrmVblankClock.cpp
    )
    # Linux only, where the generator orders the registrar correctly: a no-op there, kept so no module
    # of C++ types lacks the guard (scripts/lint-qmltypes-guard.ps1).
    ruya_guard_stale_qmltypes(ruyacompositor CMAKELISTS "${CMAKE_CURRENT_LIST_FILE}"
        OUTPUTS "${CMAKE_CURRENT_BINARY_DIR}/ruyacompositor_qmltyperegistrations.cpp"
                "${CMAKE_CURRENT_BINARY_DIR}/RuyaCompositor/ruyacompositor.qmltypes")
    # The Wayland idle-inhibit protocol (T-202): qtwaylandscanner writes the server glue from the XML.
    qt6_generate_wayland_protocol_server_sources(ruyacompositor
        FILES ${CMAKE_CURRENT_SOURCE_DIR}/compositor/idle-inhibit-unstable-v1.xml)
    # qmltyperegistrar emits __has_include(<IdleInhibitManager.h>); qt_add_qml_module adds only the
    # target's source dir to the include path (QTBUG-93443), so list the folder of the headers.
    # src/common: UserAcl.h (header-only), the one ACL writer ProfileSockets shares with KitUiWriter;
    # kit/src: UiJson.h (header-only), whose plainName UserAcl.h returns (RUY-1783);
    # src/performance: VblankClock.h (header-only), which DrmVblankClock implements. Qt6::GuiPrivate: its DRM fd and CRTC.
    target_include_directories(ruyacompositor PRIVATE compositor src/common src/performance kit/src)
    target_link_libraries(ruyacompositor PRIVATE Qt6::Quick Qt6::WaylandCompositor Qt6::GuiPrivate)
    target_link_libraries(ruya-shell PRIVATE ruyacompositorplugin Qt6::WaylandCompositor)
    target_compile_definitions(ruya-shell PRIVATE RUYA_COMPOSITOR)
endif()

include(GNUInstallDirs)
install(TARGETS ruya-shell RUNTIME DESTINATION ${CMAKE_INSTALL_BINDIR})
# Licences of the bundled fonts (T-157, T-145) and wallpapers (T-208).
install(FILES assets/wallpapers/LICENSE-Wallpapers.txt DESTINATION share/licenses/ruyaos)   # the fonts' licences: kit/CMakeLists.txt
# The bundled sound theme (T-227): the shell looks in /usr/share/ruyaos/sounds first (a Qt resource is the fallback).
install(DIRECTORY sounds/dreamglass DESTINATION share/ruyaos/sounds)
install(FILES sounds/dreamglass/LICENSE-Sounds.txt DESTINATION share/licenses/ruyaos)

if(RUYA_BUILD_TESTS)
    find_package(Qt6 REQUIRED COMPONENTS QuickTest)
    enable_testing()
    qt_add_executable(tst_ruyashell tests/tst_main.cpp tests/TestKitUiFs.h tests/Announcements.h tests/FramePacerBench.h)
    # Network: the local HTTP server behind the shell's art fetcher test (RUY-1480, tst_art_fetch.qml). Multimedia: PlayerSound.h.
    target_link_libraries(tst_ruyashell PRIVATE Qt6::Network Qt6::Quick Qt6::Multimedia Qt6::QuickTest ruyashellplugin ruyakitplugin RuyaKitTestSupport RuyaKitCues)
    target_include_directories(tst_ruyashell PRIVATE src/sound src/settings src/kithost src/gamedata src/platform src/common src/audio src/library src/play src/store src/profiles src/performance kit/src kit/tests)   # FramePacer.h; CueWav.h, FakeSoundServer.h (kit/tests); the theme-persistence check; ShellKit, KitUiWriter, RuyaKit.h, ServicesChoice.h; the wire-argument checks (GameDataFilter.h, PlatformBackend.h, LibraryItemRecord.h, PlayInfoRecord.h); UserAcl.h; ProfileRecords.h; Audio.h (the ui sound gain's clamp, RUY-1794)
    target_compile_definitions(tst_ruyashell PRIVATE QUICK_TEST_SOURCE_DIR="${CMAKE_CURRENT_SOURCE_DIR}/tests"
        RUYA_DBUS_API_DIR="${CMAKE_CURRENT_SOURCE_DIR}/../api/dbus")
    add_test(NAME qml COMMAND tst_ruyashell)
    set_tests_properties(qml PROPERTIES ENVIRONMENT "RUYA_SERVICES=mock")
endif()

# Translations: the .ts files in i18n/ are compiled to .qm and embedded as :/i18n/ruyashell_<lang>.qm.
# English is the source language, but its .ts carries the plural forms ("1 attempt left").
# RuyaKit's strings have their own catalogue (kit/i18n/ruyakit_<lang>.ts, kit/CMakeLists.txt).
# To add a language: add i18n/ruyashell_<code>.ts here and kit/i18n/ruyakit_<code>.ts there, add the code to DeviceSettings::isValidLanguage
# and to the language rows (SystemPane.qml, Setup.qml). Refresh the .ts files with:
#   cmake --build build-win --config Release --target update_translations
# The last call of this file and IMMEDIATE_CALL: it reads the targets above (their sources are the catalogue), and Qt's own
# deferral comes too late with Visual Studio, where update_translations is made before it and then lacks this catalogue.
qt_add_translations(ruyashell
    IMMEDIATE_CALL
    TS_FILES i18n/ruyashell_en.ts i18n/ruyashell_tr.ts
    RESOURCE_PREFIX /i18n
    LUPDATE_OPTIONS -locations relative
)
