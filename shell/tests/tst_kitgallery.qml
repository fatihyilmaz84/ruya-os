import QtQuick
import QtTest
import RuyaShell

// RuyaKit's gallery (RUY-1405, RUY-1564): the kit's TabBar, DialogCard and DialogButton on their own, outside the shell, at the sizes an app
// gives them (04 §5 "Tab bar", "Dialog card", "Dialog buttons"; DS-1 numbers on RUY-1405): their behaviour, and the screenshots (EN and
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
        id: buttonComponent
        DialogButton {
            objectName: "galleryPill"
            text: "Keep importing"
        }
    }

    Component {
        id: dialogComponent
        DialogCard {
            id: dialog
            property int backs: 0
            property string otherKind: "neutral"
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
                DialogButton {
                    id: safeButton
                    objectName: "gallerySafe"
                    u: dialog.u
                    fixedWidth: true
                    text: "Keep importing"
                    Keys.onRightPressed: otherButton.forceActiveFocus()
                }
                DialogButton {
                    id: otherButton
                    objectName: "galleryOther"
                    u: dialog.u
                    kind: dialog.otherKind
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

    SignalSpy { id: pillSpy; signalName: "activated" }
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

        // ---- DialogButton -----------------------------------------------------------------------

        function makePill(props) {
            const pill = createTemporaryObject(buttonComponent, stage, props ?? {})
            verify(pill)
            pillSpy.target = pill
            pillSpy.clear()
            return pill
        }

        function test_pill_neutral_is_glass_and_fills_and_rings_when_focused() {
            const pill = makePill({ u: 2 })
            compare(pill.kind, "neutral")
            compare(pill.color, Theme.glass)
            compare(pill.face.border.color, Theme.glassBorder)
            compare(pill.face.border.width, Theme.hairlineAt(2))
            fuzzyCompare(pill.height, Theme.buttonHeight * 2, 0.01)
            pill.forceActiveFocus()
            tryVerify(() => pill.activeFocus)
            compare(pill.color, Theme.focusFill)
            compare(pill.face.border.color, Theme.focusRing)
            compare(pill.face.border.width, Theme.focusRingWidth * 2)
        }

        function test_pill_danger_keeps_its_fill_and_rings_when_focused() {
            const pill = makePill({ kind: "danger" })
            compare(pill.color, Theme.dangerFill)
            compare(pill.face.border.color, Theme.glassBorder)
            pill.forceActiveFocus()
            tryVerify(() => pill.activeFocus)
            compare(pill.color, Theme.dangerFill, "danger-red whether focused or not")
            compare(pill.face.border.color, Theme.focusRing)
            compare(pill.face.border.width, Theme.focusRingWidth)
        }

        function test_pill_cancel_is_300_u_whatever_the_label() {
            const pill = makePill({ u: 1.5, fixedWidth: true })
            fuzzyCompare(pill.width, 450, 0.01)
            pill.text = "A very long label that is far wider than a Cancel button ever is"
            fuzzyCompare(pill.width, 450, 0.01, "a long label does not widen it")
            const label = findChild(pill, "galleryPillLabel")
            verify(label.truncated, "it elides instead")
        }

        function test_pill_action_is_label_plus_space_l_each_side_and_never_under_300_u() {
            const pill = makePill({ u: 2, text: "OK" })
            const label = findChild(pill, "galleryPillLabel")
            fuzzyCompare(pill.width, 600, 0.01, "a short label: the 300 u floor")
            pill.text = "Delete Player One's saved data and settings"
            fuzzyCompare(pill.width, label.implicitWidth + 2 * Theme.spaceL * 2, 0.01, "a long label: the label plus spaceL each side")
            verify(pill.width > 600)
            compare(pill.naturalWidth, pill.width)
        }

        function test_pill_label_elides_at_max_width_and_the_name_stays_whole() {
            const text = "Delete Player One's saved data and settings"
            const pill = makePill({ text: text, maxWidth: 420 })
            const label = findChild(pill, "galleryPillLabel")
            fuzzyCompare(pill.width, 420, 0.01)
            fuzzyCompare(label.width, 420 - 2 * Theme.spaceL, 0.01)
            verify(label.truncated)
            compare(label.text, text)
            compare(pill.Accessible.name, text, "the full text is the accessible name")
            verify(pill.naturalWidth > 420, "what the label asked for")
            pill.maxWidth = 5000
            verify(!label.truncated)
            compare(pill.width, pill.naturalWidth)
        }

        function test_pill_label_is_plain_text() {
            const pill = makePill({ text: "Forget <b>Ada</b>" })
            const label = findChild(pill, "galleryPillLabel")
            compare(label.textFormat, Text.PlainText)
            compare(pill.Accessible.role, Accessible.Button)
        }

        function test_pill_accept_emits_once_per_press_and_other_keys_do_not() {
            const pill = makePill()
            pill.forceActiveFocus()
            tryVerify(() => pill.activeFocus)
            keyClick(Qt.Key_Return)
            compare(pillSpy.count, 1)
            keyClick(Qt.Key_Enter)
            compare(pillSpy.count, 2)
            keyClick(Qt.Key_Space)
            keyClick(Qt.Key_Left)
            compare(pillSpy.count, 2, "only Accept")
            verify(pill.activeFocus, "the pill keeps its focus; moving is the owner's")
        }

        function test_pill_in_a_row_the_owner_moves_the_focus() {
            const dialog = makeDialog({ shown: true, otherKind: "danger" })
            dialog.safe.forceActiveFocus()
            tryVerify(() => dialog.safe.activeFocus)
            compare(dialog.safe.color, Theme.focusFill)
            compare(dialog.other.color, Theme.dangerFill)
            keyClick(Qt.Key_Right)
            verify(dialog.other.activeFocus)
            verify(!dialog.safe.activeFocus)
            compare(dialog.safe.color, Theme.glass, "the one that lost the focus is at rest")
            compare(dialog.other.face.border.color, Theme.focusRing)
            keyClick(Qt.Key_Left)
            verify(dialog.safe.activeFocus)
            compare(outer.leaked, [])
        }

        function test_dialog_card_border_is_a_hairline_at_its_size() {
            const dialog = makeDialog({ shown: true, u: 2, width: 1280, height: 720 })
            compare(dialog.panel.border.width, Theme.hairlineAt(2))
            compare(dialog.panel.border.color, Theme.glassBorder)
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

                    // The confirm that destroys data: the `danger` pill, focused (its ring on the danger fill).
                    const danger = makeDialog({ shown: true, u: u, width: size[0], height: size[1], otherKind: "danger" })
                    findChild(danger, "galleryTitle").text = texts.title
                    findChild(danger, "galleryDetail").text = texts.detail
                    danger.safe.text = texts.safe
                    danger.other.text = texts.other
                    danger.other.forceActiveFocus()
                    tryVerify(() => danger.other.activeFocus)
                    tryCompare(danger, "opacity", 1)
                    wait(Theme.focusMs + 50)
                    grabImage(stage).save(shotsDir + "/kit-dialog-danger-" + tag + ".png")
                    danger.destroy()
                }
            }
            stage.width = host.width
            stage.height = host.height
        }
    }
}
