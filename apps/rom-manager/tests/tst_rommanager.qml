import QtQuick
import QtTest
import RuyaKit
import RuyaPlatform
import RomManager

// The ROM Manager starts (RUY-1408, RM-0a): its window comes up with the app's root focused, the app
// registers its Lifecycle connection on the mock and answers Stopping, and its strings follow the UI
// language. The screenshots of the empty window (EN and TR) are `dev.ps1 shots`' (rommanager-empty-*.png).
Item {
    id: host
    width: 1920
    height: 1080

    Component {
        id: appComponent
        RomManagerApp {
            anchors.fill: parent
            focus: true
        }
    }

    Component {
        id: windowComponent
        RomManagerWindow {
            windowed: true
        }
    }

    SignalSpy {
        id: registerSpy
        target: Lifecycle
        signalName: "registerInstanceFinished"
    }
    SignalSpy {
        id: saveSpy
        target: Lifecycle
        signalName: "saveDoneFinished"
    }

    TestCase {
        id: testCase
        name: "RomManager"
        when: windowShown

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            hooks.setLanguage("en")
            Lifecycle.mockReset()
            registerSpy.clear()
            saveSpy.clear()
        }

        // The app as main.cpp starts it: its window up, the app's root in it and focused.
        function test_the_window_starts_with_the_root_focused() {
            const window = createTemporaryObject(windowComponent, testCase)
            verify(window, "the window was created")
            tryVerify(() => window.visible)
            const root = findChild(window.contentItem, "romManager")
            verify(root, "the app's root is in the window")
            window.requestActivate()
            tryVerify(() => window.active, 2000, "the window is active")
            tryVerify(() => root.activeFocus, 2000, "the app's root has the focus")
            compare(window.title, "ROM Manager")
        }

        // Lifecycle (ADR-015 A3.1): the mock answers the app's Register "ok"; a Stopping is answered with a
        // SaveDone the mock takes ("ok" only for a registered connection after a Stopping).
        function test_it_registers_and_answers_stopping() {
            compare(registerSpy.count, 0)
            const app = createTemporaryObject(appComponent, host)
            verify(app)
            tryCompare(registerSpy, "count", 1)
            compare(registerSpy.signalArguments[0][1], "ok", "the mock saw the registration")
            verify(Lifecycle.mockFire("stopping", 5000))
            tryCompare(saveSpy, "count", 1)
            compare(saveSpy.signalArguments[0][1], "ok", "SaveDone after Stopping, on the registered connection")
        }

        // The app's catalogue follows ThemeSource.language through the kit's LanguageLoader (RUY-1568).
        function test_the_strings_follow_the_ui_language() {
            const app = createTemporaryObject(appComponent, host)
            compare(app.appName, "ROM Manager")
            hooks.setLanguage("tr")
            tryCompare(app, "appName", "ROM Yöneticisi")
            hooks.setLanguage("en")
            tryCompare(app, "appName", "ROM Manager")
        }

        // The empty window, in English and Turkish, at 1080p. One app for both languages: a second app made
        // while the first still holds the scope's focus (destroy() is deferred) is created with focus false.
        function test_zz_screenshots() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            const app = createTemporaryObject(appComponent, host)
            tryVerify(() => app.activeFocus)
            for (const shot of [{ lang: "en", name: "ROM Manager" }, { lang: "tr", name: "ROM Yöneticisi" }]) {
                hooks.setLanguage(shot.lang)
                tryCompare(app, "appName", shot.name)
                verify(app.activeFocus, "the app keeps the focus across the language change")
                grabImage(app).save(shotsDir + "/rommanager-empty-" + shot.lang + "-1080.png")
            }
        }
    }
}
