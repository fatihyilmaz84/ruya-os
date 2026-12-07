import QtQuick
import QtTest
import RuyaShell

// RuyaKit's gallery (RUY-1405): the kit's TabBar and DialogCard on their own, outside the shell, at the sizes an app
// gives them (04 §5 "Tab bar", "Dialog card"; DS-1 numbers on RUY-1405): their behaviour, and the screenshots (EN and
// TR, 720p and 1080p) that `dev.ps1 shots` saves for review.
Item {
    id: host
    width: 1920
    height: 1080

    // A host scope that counts the keys that reach it: a bar's unaccepted ends, a dialog's leaks.
    FocusScope {
        id: outer
        anchors.fill: parent
        property var leaked: []
        Keys.onPressed: event => {
            outer.leaked = outer.leaked.concat([event.key])
            event.accepted = true
        }

        Rectangle {
            id: stage
            objectName: "kitStage"
            width: host.width
            height: host.height
            color: Theme.background
        }
    }

    Component {
        id: barComponent
        TabBar {
            keys: ["systems", "import", "settings"]
            labels: ["Systems", "Import", "Settings"]
        }
    }

    Component {
        id: dialogComponent
        DialogCard {
            id: dialog
            property int backs: 0
            property alias safe: safeButton
            property alias other: otherButton
            width: stage.width
            height: stage.height
            Text {
                objectName: "galleryTitle"
                anchors.horizontalCenter: parent.horizontalCenter
                width: Math.min(implicitWidth, dialog.contentMax)
                elide: Text.ElideRight
                text: "Cancel this import?"
                color: Theme.text
                font.pixelSize: Theme.typeTitle * dialog.u
                font.weight: Theme.weightDemiBold
            }
            Text {
                objectName: "galleryDetail"
                anchors.horizontalCenter: parent.horizontalCenter
                width: Math.min(implicitWidth, dialog.textMax)
                wrapMode: Text.Wrap
                horizontalAlignment: Text.AlignHCenter
                text: "Copying from SANDISK stops."
                color: Theme.textDim
                font.pixelSize: Theme.typeBody * dialog.u
            }
            Row {
                objectName: "galleryButtons"
                anchors.horizontalCenter: parent.horizontalCenter
                spacing: Theme.spaceM * dialog.u
                SecondaryButton {
                    id: safeButton
                    u: dialog.u
                    width: Math.max(300 * dialog.u, implicitWidth)
                    text: "Keep importing"
                    Keys.onRightPressed: otherButton.forceActiveFocus()
                }
                SecondaryButton {
                    id: otherButton
                    u: dialog.u
                    width: Math.max(300 * dialog.u, implicitWidth)
                    text: "Cancel import"
                    Keys.onLeftPressed: safeButton.forceActiveFocus()
                }
            }
            // The owner's own handler still sees each press (Back), the card takes them all.
            Keys.onPressed: event => {
                if (BackKey.isBackOrBackspace(event.key))
                    dialog.backs++
            }
        }
    }

    // RUY-1552: a game header as the ROM Manager's game page draws it, with an item in each slot.
    Component {
        id: headerComponent
        GameHeader {
            width: 1728 * u
            badges: [{ text: "PlayStation", name: "hdrSystem" }, { text: "Europe", name: "hdrRegion" },
                     { text: "Identified", kind: "success", name: "hdrIdentified" },
                     { text: "Unavailable", name: "hdrUnavailable", shown: false }]
            line: "2 discs · 1.3 GB"
            actions: [{ key: "play", text: "Play", primary: true, dimmed: true, name: "hdrPlay" },
                      { key: "fix", text: "Fix match…", name: "hdrFix" }, { key: "delete", text: "Delete…", name: "hdrDelete" }]
            status: [{ text: "Start this game from Games for now.", name: "hdrReason" },
                     { text: "Can't play: Lanternfall (Disc 2).cue is missing.", name: "hdrMissing", tone: "warning", shown: false },
                     { text: "Something went wrong. Try again.", name: "hdrError", tone: "error", bold: true, shown: false }]
            art.appId: "rom:lanternfall"
            art.appName: "Lanternfall"
            belowLine: Rectangle { objectName: "hdrBelowLine"; width: 200; height: 10; color: "transparent" }
            Rectangle { objectName: "hdrExtra"; width: 200; height: 10; color: "transparent" }
        }
    }

    SignalSpy { id: acceptedSpy; signalName: "actionAccepted" }
    SignalSpy { id: focusedSpy; signalName: "actionFocused" }

    Component {
        id: titleComponent
        PageTitle { text: "Lanternfall" }
    }

    SignalSpy { id: activatedSpy; signalName: "activated" }
    SignalSpy { id: stepSpy; signalName: "stepRequested" }
    SignalSpy { id: downSpy; signalName: "downRequested" }
    SignalSpy { id: backSpy; signalName: "backRequested" }

    TestCase {
        id: tc
        name: "KitGallery"
        when: windowShown

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            outer.leaked = []
            for (const spy of [activatedSpy, stepSpy, downSpy, backSpy])
                spy.clear()
        }

        function cleanup() {
            DeviceSettings.language = "en"
        }

        function makeBar(props) {
            const bar = createTemporaryObject(barComponent, stage, props ?? {})
            verify(bar)
            for (const spy of [activatedSpy, stepSpy, downSpy, backSpy])
                spy.target = bar
            bar.forceActiveFocus()
            tryVerify(() => bar.activeFocus)
            return bar
        }

        function makeDialog(props) {
            const dialog = createTemporaryObject(dialogComponent, stage, props ?? {})
            verify(dialog)
            return dialog
        }

        // ---- TabBar -----------------------------------------------------------------------------

        function test_tabbar_left_right_change_the_tab_and_stop_at_the_ends() {
            const bar = makeBar()
            compare(bar.currentKey, "systems")
            compare(bar.selectedKey, "systems", "the current tab is the selected one by default")
            keyClick(Qt.Key_Right)
            compare(bar.currentKey, "import")
            compare(bar.selectedKey, "import", "Left/Right change the tab")
            verify(bar.activeFocus, "the bar keeps the focus, its pills never take it")
            keyClick(Qt.Key_Right)
            compare(bar.currentKey, "settings")
            compare(outer.leaked.length, 0)
            keyClick(Qt.Key_Right)                       // the last pill: no wrap, the key is the owner's
            compare(bar.currentKey, "settings", "no wrap")
            compare(outer.leaked, [Qt.Key_Right], "Right at the end is left to the owner")
            verify(bar.activeFocus)
            keyClick(Qt.Key_Left)
            keyClick(Qt.Key_Left)
            compare(bar.currentKey, "systems")
            keyClick(Qt.Key_Left)
            compare(bar.currentKey, "systems")
            compare(outer.leaked, [Qt.Key_Right, Qt.Key_Left], "Left at the start too")
            compare(activatedSpy.count, 0, "moving never activates")
        }

        function test_tabbar_lb_rb_ask_for_a_step() {
            const bar = makeBar()
            keyClick(Qt.Key_PageDown)
            compare(stepSpy.count, 1)
            compare(stepSpy.signalArguments[0][0], 1, "RB: the next tab")
            keyClick(Qt.Key_PageUp)
            compare(stepSpy.count, 2)
            compare(stepSpy.signalArguments[1][0], -1, "LB: the previous tab")
            compare(bar.currentKey, "systems", "the owner steps; the bar only asks")
            compare(outer.leaked.length, 0, "LB/RB are taken")
            verify(bar.activeFocus)
        }

        function test_tabbar_down_back_and_accept_signal_the_owner() {
            const bar = makeBar()
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Down)
            compare(downSpy.count, 1)
            keyClick(Qt.Key_Escape)
            compare(backSpy.count, 1)
            keyClick(Qt.Key_Return)
            compare(activatedSpy.count, 1)
            compare(activatedSpy.signalArguments[0][0], "import")
            compare(outer.leaked.length, 0)
            verify(bar.activeFocus, "the owner moves the focus, the bar never does")
            keyClick(Qt.Key_Up)
            compare(outer.leaked, [Qt.Key_Up], "Up is the owner's")
        }

        function test_tabbar_ring_sits_outside_the_selected_pill() {
            const bar = makeBar()
            const glide = findChild(bar, "navGlide")
            tryVerify(() => glide.active, 2000, "the highlight glides under the focused pill")
            verify(findChild(bar, "navPillRing_systems").visible, "the ring outside the selected pill")
            compare(findChild(bar, "navPillFill_systems").color, Theme.primaryFill)
            compare(findChild(bar, "navLabel_systems").color, Theme.onPrimary)
            compare(findChild(bar, "navLabel_systems").font.weight, Theme.weightDemiBold)
            compare(findChild(bar, "navLabel_import").font.weight, Theme.weightRegular)
            // An owner that opens a tab on Accept (the section nav): the focused pill is not the selected one.
            bar.selectedKey = "settings"
            verify(!findChild(bar, "navPillRing_systems").visible)
            compare(findChild(bar, "navPillFill_systems").border.width, Theme.focusRingWidth * bar.u, "the ring on its edge")
            stage.forceActiveFocus()
            tryCompare(bar, "activeFocus", false)
            compare(findChild(bar, "navPillFill_systems").border.width, 0, "no ring without the focus")
            tryCompare(glide, "visible", false)
        }

        function test_tabbar_of_one_pill_shows_its_own_fill() {
            const bar = makeBar({ keys: ["notifications"], labels: ["Notifications"], icons: ["notifications"], selectedKey: "home" })
            const glide = findChild(bar, "navGlide")
            compare(glide.active, false, "one pill: nothing to glide between")
            compare(findChild(bar, "navPillFill_notifications").color, Theme.focusFill)
            verify(findChild(bar, "navIcon_notifications").visible)
            compare(findChild(bar, "navLabel_notifications").text, "", "an icon pill shows no word")
            compare(bar.Accessible.name, "Notifications")
            compare(findChild(bar, "navIcon_notifications").filled, false)
            bar.filledKeys = ["notifications"]
            compare(findChild(bar, "navIcon_notifications").filled, true)
        }

        function test_tabbar_geometry_data() {
            return [{ tag: "1080p", u: 1 }, { tag: "720p", u: 2 / 3 }]
        }
        function test_tabbar_geometry(data) {
            const bar = makeBar({ u: data.u })
            fuzzyCompare(bar.height, 92 * data.u, 0.01)               // DS-1: 92 high, padding spaceXs
            const pill = findChild(bar, "navPill_systems")
            fuzzyCompare(pill.height, Theme.buttonHeight * data.u, 0.01) // pills 76 high
            fuzzyCompare(pill.width, findChild(bar, "navLabel_systems").implicitWidth + 2 * Theme.spaceL * data.u, 0.01)
            const next = findChild(bar, "navPill_import")
            fuzzyCompare(next.x - (pill.x + pill.width), Theme.spaceXxs * data.u, 0.01)
            fuzzyCompare(bar.width, findChild(bar, "navPills").width + 2 * Theme.spaceXs * data.u, 0.01)
            compare(bar.Accessible.name, "Systems")
            compare(pill.Accessible.role, Accessible.PageTab)
            verify(pill.Accessible.selected)
        }

        // ---- DialogCard -------------------------------------------------------------------------

        function test_dialog_takes_every_key_and_its_owner_still_sees_back() {
            const dialog = makeDialog({ shown: true })
            dialog.safe.forceActiveFocus()
            tryVerify(() => dialog.safe.activeFocus)
            const keys = [Qt.Key_Up, Qt.Key_Down, Qt.Key_Left, Qt.Key_Return, Qt.Key_PageUp, Qt.Key_PageDown,
                          Qt.Key_Menu, Qt.Key_HomePage, Qt.Key_A, Qt.Key_1, Qt.Key_Backspace, Qt.Key_Escape]
            for (const key of keys)
                keyClick(key)
            compare(outer.leaked, [], "nothing leaks under the dialog")
            compare(dialog.backs, 2, "the owner's handler saw Backspace and Esc")
            verify(dialog.safe.activeFocus, "the focus stays on the safe button")
            keyClick(Qt.Key_Right)
            verify(dialog.other.activeFocus)
            keyClick(Qt.Key_Left)
            verify(dialog.safe.activeFocus)
        }

        function test_dialog_inside_a_modal_leaves_the_keys_to_it() {
            const dialog = makeDialog({ shown: true, modal: false })
            dialog.safe.forceActiveFocus()
            tryVerify(() => dialog.safe.activeFocus)
            keyClick(Qt.Key_Escape)
            keyClick(Qt.Key_Down)
            compare(outer.leaked, [Qt.Key_Escape, Qt.Key_Down], "the modal around it gets them")
        }

        function test_dialog_shown_fades_and_enables() {
            const dialog = makeDialog()
            compare(dialog.visible, false)
            compare(dialog.enabled, false)
            dialog.shown = true
            verify(dialog.enabled, "enabled at once")
            tryCompare(dialog, "visible", true)
            tryCompare(dialog, "opacity", 1)
            dialog.shown = false
            compare(dialog.enabled, false, "takes no keys while it fades out")
            tryCompare(dialog, "visible", false)
        }

        function test_dialog_card_geometry_data() {
            return [{ tag: "1080p", u: 1, w: 1920, h: 1080 }, { tag: "720p", u: 2 / 3, w: 1280, h: 720 }]
        }
        function test_dialog_card_geometry(data) {
            const dialog = makeDialog({ shown: true, u: data.u, width: data.w, height: data.h })
            const panel = dialog.panel
            const column = dialog.column
            tryVerify(() => column.width > 0)
            fuzzyCompare(panel.width, column.width + 120 * data.u, 0.01)   // 60 u each side
            fuzzyCompare(panel.height, column.height + 96 * data.u, 0.01)  // spaceXl above and below
            fuzzyCompare(panel.x + panel.width / 2, data.w / 2, 0.5)
            fuzzyCompare(panel.y + panel.height / 2, data.h / 2, 0.5)
            fuzzyCompare(column.x + column.width / 2, data.w / 2, 0.5)
            compare(panel.radius, Theme.radiusL * data.u)
            compare(panel.color, Theme.panel)
            compare(panel.border.color, Theme.glassBorder)
            fuzzyCompare(column.spacing, Theme.spaceL * data.u, 0.01)
            fuzzyCompare(dialog.contentMax, 1180 * data.u, 0.01)         // max width 1300 u minus the padding
            fuzzyCompare(dialog.textMax, 1100 * data.u, 0.01)
            verify(findChild(dialog, "dialogScrim").visible)
            compare(findChild(dialog, "dialogScrim").color, Theme.scrim)
        }

        function test_dialog_fit_to_screen_caps_the_card_and_its_texts() {
            const dialog = makeDialog({ shown: true, u: 2, width: 1280, height: 720, fitToScreen: true })
            fuzzyCompare(dialog.contentMax, 1280 - 2 * Theme.spaceXl * 2 - 120 * 2, 0.01)
            fuzzyCompare(dialog.textMax, dialog.contentMax, 0.01, "the screen is narrower than 1100 u")
            dialog.column.width = 2000                    // content that would not fit
            verify(dialog.panel.width <= 1280 - 2 * Theme.spaceXl * 2 + 0.5, "the card stays on the screen: " + dialog.panel.width)
            dialog.fitToScreen = false
            fuzzyCompare(dialog.panel.width, 2000 + 120 * 2, 0.01, "without it the card follows its content")
        }

        function test_dialog_card_hides_for_another_step() {
            const dialog = makeDialog({ shown: true })
            dialog.cardShown = false
            verify(!dialog.panel.visible && !dialog.column.visible, "the card hides")
            verify(!findChild(dialog, "dialogScrim").visible, "and its scrim")
            verify(dialog.visible, "the dialog itself stays (its step shows something else)")
            dialog.cardShown = true
            dialog.scrimShown = false
            verify(dialog.panel.visible)
            verify(!findChild(dialog, "dialogScrim").visible, "a card on its owner's scrim")
        }

        // ---- GameHeader (RUY-1552) ----------------------------------------------------------------

        function makeHeader(props) {
            const header = createTemporaryObject(headerComponent, stage, props ?? {})
            verify(header)
            acceptedSpy.clear()
            focusedSpy.clear()
            acceptedSpy.target = header
            focusedSpy.target = header
            return header
        }

        function test_gameheader_buttons_are_the_focus_grid_and_signal_the_owner() {
            const header = makeHeader()
            const items = header.actionItems()
            compare(items.map(b => b.objectName), ["hdrPlay", "hdrFix", "hdrDelete"], "the primary first, then the others in order")
            verify(items[0].dimmed, "the primary action's dimmed state")
            items[0].forceActiveFocus()
            tryVerify(() => items[0].activeFocus)
            compare(focusedSpy.count, 1)
            compare(focusedSpy.signalArguments[0][0], items[0], "the focused button is named")
            keyClick(Qt.Key_Return)
            compare(acceptedSpy.count, 1, "Accept on a dimmed button still fires")
            compare(acceptedSpy.signalArguments[0][0], "play")
            items[2].forceActiveFocus()
            keyClick(Qt.Key_Return)
            compare(acceptedSpy.signalArguments[1][0], "delete")
            compare(outer.leaked.length, 0)
        }

        // A new text or dimmed state keeps the button and its focus (a progress tick, the language); a secondary
        // key that goes takes its button with it.
        function test_gameheader_buttons_are_keyed() {
            const header = makeHeader()
            const play = header.actionItems()[0]
            const fix = header.actionItems()[1]
            fix.forceActiveFocus()
            tryVerify(() => fix.activeFocus)
            header.actions = [{ key: "busy", text: "40 %", primary: true, dimmed: false, name: "hdrPlay" },
                              { key: "fix", text: "Eşleşmeyi düzelt…", name: "hdrFix" }, { key: "delete", text: "Sil…", name: "hdrDelete" }]
            compare(header.actionItems()[0], play, "the same primary button")
            compare(header.actionItems()[1], fix, "the same secondary button")
            compare(play.text, "40 %")
            verify(!play.dimmed)
            compare(fix.text, "Eşleşmeyi düzelt…")
            verify(fix.activeFocus, "the focus stays")
            play.forceActiveFocus()
            keyClick(Qt.Key_Return)
            compare(acceptedSpy.signalArguments[0][0], "busy", "Accept names the current key")
            header.actions = [{ key: "delete", text: "Delete…", name: "hdrDelete" }]
            compare(header.actionItems().map(b => b.objectName), ["hdrDelete"])
            verify(findChild(header, "gameHeaderButtons").visible)
            header.actions = []
            compare(header.actionItems().length, 0)
            verify(!findChild(header, "gameHeaderButtons").visible, "no button: no button row")
            compare(findChild(header, "gameHeaderButtons").height, 0)
        }

        function test_gameheader_badges_and_status_lines_keep_their_items() {
            const header = makeHeader()
            const unavailable = findChild(header, "hdrUnavailable")
            verify(unavailable && !unavailable.visible, "a hidden entry keeps its badge")
            verify(findChild(header, "hdrSystem").visible)
            compare(findChild(header, "hdrIdentified").kind, "success")
            compare(findChild(header, "hdrSystem").kind, "neutral", "neutral by default")
            const missing = findChild(header, "hdrMissing")
            verify(missing && !missing.visible)
            compare(missing.color, Theme.warningText)
            compare(findChild(header, "hdrError").color, Theme.errorText)
            compare(findChild(header, "hdrError").font.weight, Theme.weightDemiBold)
            compare(findChild(header, "hdrReason").color, Theme.text)
            compare(findChild(header, "hdrReason").font.weight, Theme.weightRegular)
            // A binding that flips an entry keeps the item (a test or a page holds it across a language change).
            header.badges = [{ text: "PlayStation", name: "hdrSystem" }, { text: "Europe", name: "hdrRegion" },
                             { text: "Tanındı", kind: "success", name: "hdrIdentified" },
                             { text: "Kullanılamıyor", name: "hdrUnavailable", shown: true }]
            compare(findChild(header, "hdrUnavailable"), unavailable, "the same badge")
            verify(unavailable.visible)
            compare(findChild(header, "hdrIdentified").text, "Tanındı")
            header.badges = header.badges.map(b => Object.assign({}, b, { shown: false }))
            verify(!findChild(header, "gameHeaderBadges").visible, "no badge shows: the row hides")
            header.line = ""
            header.summary = ""
            verify(!header.lineLabel.visible && !header.summaryLabel.visible, "an empty line or summary hides")
            header.summary = "A <b>tag</b>"
            compare(header.summaryLabel.textFormat, Text.PlainText)
        }

        function test_gameheader_slots_sit_in_reading_order() {
            const header = makeHeader({ summary: "Two lines at most." })
            const at = name => findChild(header, name).mapToItem(header, 0, 0).y
            const lineY = header.lineLabel.mapToItem(header, 0, 0).y
            const summaryY = header.summaryLabel.mapToItem(header, 0, 0).y
            verify(lineY < at("hdrBelowLine") && at("hdrBelowLine") < summaryY, "belowLine: between the line and the summary")
            verify(at("gameHeaderButtons") < at("hdrExtra") && at("hdrExtra") < at("gameHeaderStatus"),
                   "the default slot: between the buttons and the status lines")
        }

        function test_gameheader_geometry_data() {
            return [{ tag: "1080p", u: 1 }, { tag: "720p", u: 2 / 3 }]
        }
        function test_gameheader_geometry(data) {
            const header = makeHeader({ u: data.u })
            const u = data.u
            fuzzyCompare(findChild(header, "gameHeaderColumn").width, 960 * u, 0.01)
            fuzzyCompare(header.art.width, 704 * u, 0.01)
            fuzzyCompare(header.art.height, 396 * u, 0.01)
            fuzzyCompare(header.art.x + header.art.width, header.width, 0.01, "the art at the right edge")
            compare(header.art.y, 0)
            fuzzyCompare(header.height, Math.max(396 * u, findChild(header, "gameHeaderColumn").height), 0.01)
            fuzzyCompare(findChild(header, "gameHeaderBadges").height, 36 * u, 0.01)
            fuzzyCompare(findChild(header, "gameHeaderBadges").spacing, Theme.spaceXs * u, 0.01)
            const play = header.actionItems()[0]
            const fix = header.actionItems()[1]
            fuzzyCompare(play.height, Theme.rowHeight * u, 0.01)
            verify(play.width >= 280 * u - 0.01 && fix.width >= 280 * u - 0.01, "at least 280 u wide")
            fuzzyCompare(play.mapToItem(findChild(header, "gameHeaderButtons"), 0, 0).y, 32 * u, 0.01, "32 u above the buttons")
            fuzzyCompare(fix.x - (play.x + play.width), Theme.spaceM * u, 0.01)
            compare(findChild(header, "hdrReason").font.pixelSize, Math.floor(Theme.typeCaption * u))   // an int, cut
            compare(header.lineLabel.font.pixelSize, Math.floor(Theme.typeBody * u))
        }

        // ---- PageTitle (RUY-1552) -----------------------------------------------------------------

        // The title places itself from the safe-area insets its owner gives (the shell's Page and an app alike):
        // x 96, y 164 at 1080p and x 64, y 109.33 at 720p with the default 5 % safe area.
        function test_pagetitle_sits_110_u_below_the_safe_area_data() {
            return [{ tag: "1080p", u: 1, mx: 96, my: 54 }, { tag: "720p", u: 2 / 3, mx: 64, my: 36 }]
        }
        function test_pagetitle_sits_110_u_below_the_safe_area(data) {
            const title = createTemporaryObject(titleComponent, stage, { u: data.u, marginX: data.mx, marginY: data.my })
            verify(title)
            fuzzyCompare(title.x, data.mx, 0.01)
            fuzzyCompare(title.y, data.my + 110 * data.u, 0.01)
            fuzzyCompare(title.y, 164 * data.u, 0.01, "y 164 at 1080p, its 2/3 at 720p")
        }

        function test_pagetitle_is_display_light_plain_text_data() {
            return [{ tag: "1080p", u: 1 }, { tag: "720p", u: 2 / 3 }]
        }
        function test_pagetitle_is_display_light_plain_text(data) {
            const title = createTemporaryObject(titleComponent, stage, { u: data.u })
            verify(title)
            compare(title.font.pixelSize, Math.floor(Theme.typeDisplay * data.u))   // an int: 42.67 is cut to 42 at 720p
            compare(title.font.weight, Theme.weightLight)
            compare(title.color, Theme.text)
            title.text = "<b>Lanternfall</b>"
            compare(title.textFormat, Text.PlainText, "a name is shown as written")
        }

        // ---- screenshots ------------------------------------------------------------------------

        // The two components at 1080p and 720p, in English and Turkish: the tab bar where the ROM Manager puts it
        // (x 96, y 54), focused on its first tab and, below, at rest with the second selected; the confirm card the
        // ROM Manager shows for a running import (DS-1 copy), the safe button focused.
        function test_zz_screenshots() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            const words = {
                en: { tabs: ["Systems", "Import", "Settings"], title: "Cancel this import?", detail: "Copying from SANDISK stops.",
                      safe: "Keep importing", other: "Cancel import" },
                tr: { tabs: ["Sistemler", "İçe aktar", "Ayarlar"], title: "Bu içe aktarma iptal edilsin mi?",
                      detail: "SANDISK sürücüsünden kopyalama durur.", safe: "Devam et", other: "İçe aktarmayı iptal et" }
            }
            for (const lang of ["en", "tr"]) {
                DeviceSettings.language = lang
                for (const size of [[1920, 1080], [1280, 720]]) {
                    const u = size[1] / 1080
                    const tag = lang + "-" + size[1]
                    stage.width = size[0]
                    stage.height = size[1]

                    const focusedBar = createTemporaryObject(barComponent, stage, { u: u, x: 96 * u, y: 54 * u, labels: words[lang].tabs })
                    const restingBar = createTemporaryObject(barComponent, stage, { u: u, x: 96 * u, y: 200 * u, labels: words[lang].tabs, currentIndex: 1 })
                    focusedBar.forceActiveFocus()
                    tryVerify(() => findChild(focusedBar, "navGlide").active)
                    wait(Theme.glideMs + 50)
                    grabImage(stage).save(shotsDir + "/kit-tabbar-" + tag + ".png")
                    focusedBar.destroy()
                    restingBar.destroy()

                    const dialog = makeDialog({ shown: true, u: u, width: size[0], height: size[1] })
                    const texts = words[lang]
                    findChild(dialog, "galleryTitle").text = texts.title
                    findChild(dialog, "galleryDetail").text = texts.detail
                    dialog.safe.text = texts.safe
                    dialog.other.text = texts.other
                    dialog.safe.forceActiveFocus()
                    tryVerify(() => dialog.safe.activeFocus)
                    tryCompare(dialog, "opacity", 1)
                    wait(Theme.focusMs + 50)
                    grabImage(stage).save(shotsDir + "/kit-dialog-" + tag + ".png")
                    dialog.destroy()
                }
            }
            stage.width = host.width
            stage.height = host.height
        }

        // RUY-1552: the page title and the game header where the ROM Manager's game page puts them (title x 96, y 164;
        // header x 96, y 258, 1728 wide), DS-1 copy, Play dimmed and focused, at 1080p and 720p, in English and Turkish.
        function test_zz_screenshots_gameheader() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            const words = {
                en: { region: "Europe", identified: "Identified", line: "2 discs · 1.3 GB", play: "Play", fix: "Fix match…",
                      del: "Delete…", reason: "Start this game from Games for now.",
                      missing: "Can't play: Lanternfall (Disc 2).cue is missing." },
                tr: { region: "Avrupa", identified: "Tanındı", line: "2 disk · 1,3 GB", play: "Oyna", fix: "Eşleşmeyi düzelt…",
                      del: "Sil…", reason: "Şimdilik bu oyunu Oyunlar’dan başlatın.",
                      missing: "Oynatılamıyor: Lanternfall (Disc 2).cue eksik." }
            }
            for (const lang of ["en", "tr"]) {
                DeviceSettings.language = lang
                const w = words[lang]
                for (const size of [[1920, 1080], [1280, 720]]) {
                    const u = size[1] / 1080
                    stage.width = size[0]
                    stage.height = size[1]
                    const title = createTemporaryObject(titleComponent, stage, { u: u, marginX: 96 * u, marginY: 54 * u })
                    const header = makeHeader({ u: u, x: 96 * u, y: 258 * u })
                    header.badges = [{ text: "PlayStation" }, { text: w.region }, { text: w.identified, kind: "success" }]
                    header.line = w.line
                    header.actions = [{ key: "play", text: w.play, primary: true, dimmed: true }, { key: "fix", text: w.fix },
                                      { key: "delete", text: w.del }]
                    header.status = [{ text: w.reason }, { text: w.missing, tone: "warning" }]
                    header.actionItems()[0].forceActiveFocus()
                    tryVerify(() => header.actionItems()[0].activeFocus)
                    wait(Theme.focusMs + 50)
                    grabImage(stage).save(shotsDir + "/kit-gameheader-" + lang + "-" + size[1] + ".png")
                    header.destroy()
                    title.destroy()
                }
            }
            stage.width = host.width
            stage.height = host.height
        }
    }
}
