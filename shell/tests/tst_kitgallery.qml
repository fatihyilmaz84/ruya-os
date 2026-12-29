import QtQuick
import QtTest
import RuyaShell

// RuyaKit's gallery (RUY-1405, RUY-1564, RUY-1410): the kit's TabBar, DialogCard, DialogButton and GlideColumn on their own, outside the
// shell, at the sizes an app gives them (04 §5 "Tab bar", "Dialog card", "Dialog buttons", "Glide column"; DS-1 numbers on RUY-1405): their behaviour, and the screenshots (EN and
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

    // The Ruya Hub's bar (04 §5.11, RUY-2031): glyph pills on an opaque panel 760 u wide, `spaceL` from its top.
    readonly property var hubKeys: ["apps", "notifications", "downloads", "performance", "audio", "controllers", "power"]
    readonly property var hubIcons: ({ apps: "apps", notifications: "notifications", downloads: "download", performance: "monitoring",
                                       audio: "volume_up", controllers: "sports_esports", power: "power_settings_new",
                                       game: "settings" })
    Component {
        id: panelBarComponent
        Rectangle {
            id: hubPanel
            property real u: 1
            property var keys: host.hubKeys
            property alias bar: panelBar
            width: 760 * u
            height: 2 * Theme.spaceL * u + panelBar.height
            radius: Theme.radiusL * u
            color: Theme.glassOpaque
            TabBar {
                id: panelBar
                objectName: "hubBar"
                anchors.horizontalCenter: parent.horizontalCenter
                y: Theme.spaceL * u
                u: hubPanel.u
                onPanel: true
                keys: hubPanel.keys
                labels: hubPanel.keys
                icons: hubPanel.keys.map(k => host.hubIcons[k])
                badgeLabels: hubPanel.keys.map(k => k === "notifications" ? "Notifications, new" : k === "downloads" ? "Downloads, downloading" : "")
            }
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

    // A game header as the ROM Manager's game page draws it. Here its buttons, badges and lines as items; where they stand and
    // its screenshots are in tst_game_header.
    Component {
        id: headerComponent
        GameHeader {
            width: 1728 * u
            topEdge: 78 * u
            shadeTop: 898 * u
            badges: [{ text: "PlayStation", name: "hdrSystem", properName: true }, { text: "Europe", name: "hdrRegion" },
                     { text: "Identified", kind: "success", name: "hdrIdentified" },
                     { text: "Unavailable", name: "hdrUnavailable", shown: false }]
            title: "Lanternfall"
            facts: ["PlayStation", "2 discs · 1.3 GB"]
            actions: [{ key: "play", text: "Play", primary: true, dimmed: true, name: "hdrPlay" },
                      { key: "fix", text: tc.romLabels.en.fix, name: "hdrFix" }, { key: "delete", text: "Delete…", name: "hdrDelete" }]
            status: [{ text: "Start this game from Games for now.", name: "hdrReason" },
                     { text: "Can't play: Lanternfall (Disc 2).cue is missing.", name: "hdrMissing", tone: "warning", shown: false },
                     { text: "Something went wrong. Try again.", name: "hdrError", tone: "error", bold: true, shown: false }]
            itemId: "rom:lanternfall"
        }
    }

    SignalSpy { id: acceptedSpy; signalName: "actionAccepted" }
    SignalSpy { id: focusedSpy; signalName: "actionFocused" }
    SignalSpy { id: blockedSpy; signalName: "actionBlocked" }
    Component { id: primaryComponent; PrimaryButton { text: "Create profile" } }
    SignalSpy { id: pressedSpy; signalName: "accepted" }

    Component {
        id: titleComponent
        PageTitle { text: "Lanternfall" }
    }

    Component {
        id: artCardComponent
        ArtCard { }
    }

    Component {
        id: tileComponent
        SystemTile { }          // no `name:` line here: dev.ps1 shots reads the first one as the TestCase's name
    }

    // RUY-1912: the filter bar where the Games page will put it (x 96, y 277, 1728 wide), over a grid of cards (the first
    // row at y 393), with its sheets in the stage; the state is the gallery's own, as a page's would be.
    QtObject {
        id: filters
        property string lang: "en"
        property var on: ({})
        property string sort: "played"
        property string size: "m"
        property string query: ""
        readonly property var systems: ["PC", "Atari 2600", "Atari Lynx", "ColecoVision", "Dreamcast", "Fairchild Channel F",
            "Famicom Disk System", "Game Boy", "Game Boy Advance", "Game Boy Color", "Game Gear", "GameCube", "Intellivision",
            "Master System", "Mega Drive", "MSX", "Neo Geo Pocket", "Nintendo 64", "Nintendo DS", "Nintendo Entertainment System",
            "PC Engine", "PlayStation", "PlayStation 2", "PlayStation Portable", "Saturn", "Sega 32X", "Sega CD",
            "Super Nintendo Entertainment System", "Vectrex", "Virtual Boy", "WonderSwan", "WonderSwan Color"]
        readonly property var words: ({
            en: { source: "Source", system: "System", sort: "Sort", view: "View", flatpak: "Store (Flatpak)",
                  played: "Recently played", name: "Name", added: "Recently added", size: "Card size",
                  s: "Small", m: "Medium", l: "Large", filter: "Filter", sv: "Sort & view" },
            tr: { source: "Kaynak", system: "Sistem", sort: "Sıralama", view: "Görünüm", flatpak: "Mağaza (Flatpak)",
                  played: "Son oynanan", name: "Ad", added: "Son eklenen", size: "Kart boyutu",
                  s: "Küçük", m: "Orta", l: "Büyük", filter: "Filtre", sv: "Sırala ve görünüm" }
        })
        readonly property var w: words[lang]
        readonly property var groups: [
            { key: "source", title: w.source, kind: "multi", values: [
                { key: "rom", label: "ROM", on: on["source:rom"] === true },
                { key: "steam", label: "Steam", on: on["source:steam"] === true },
                { key: "flatpak", label: w.flatpak, on: on["source:flatpak"] === true },
                { key: "play", label: ".play", on: on["source:play"] === true }] },
            { key: "system", title: w.system, kind: "multi",
              values: systems.map(s => ({ key: s, label: s, on: on["system:" + s] === true })) },
            { key: "sort", title: w.sort, kind: "single", values: ["played", "name", "added"].map(k => ({ key: k, label: w[k], on: sort === k })) },
            { key: "view", title: w.view, kind: "choice", label: w.size, values: ["s", "m", "l"].map(k => ({ key: k, label: w[k], on: size === k })) }
        ]
        readonly property var buttons: [{ title: w.filter, icon: "filter_list", groupKeys: ["source", "system"] },
                                        { title: w.sv, icon: "sort", groupKeys: ["sort", "view"] }]
        function flip(group, value) {
            const next = Object.assign({}, on)
            if (next[group + ":" + value])
                delete next[group + ":" + value]
            else
                next[group + ":" + value] = true
            on = next
        }
    }
    Component {
        id: filterBarComponent
        FilterBar {
            overlay: stage
            groups: filters.groups
            buttons: filters.buttons
            query: filters.query
            onToggled: (group, value) => filters.flip(group, value)
            onChosen: (group, value) => { if (group === "sort") filters.sort = value; else filters.size = value }
            onCleared: { filters.on = ({}); filters.query = "" }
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

        // Nothing under the current tab to go to: Accept is taken, silent and does nothing (the Hub's empty tab, RUY-2033).
        function test_tabbar_accept_with_nothing_to_go_to() {
            const bar = makeBar()
            bar.canAccept = false
            const sounds = SoundPlayer.selectCount
            keyClick(Qt.Key_Return)
            compare(activatedSpy.count, 0)
            compare(SoundPlayer.selectCount, sounds)
            compare(outer.leaked.length, 0, "the key is taken all the same")
            bar.canAccept = true
            keyClick(Qt.Key_Return)
            compare(activatedSpy.count, 1)
        }

        // A key held on from an earlier press is not a second press.
        function test_tabbar_accept_and_back_act_once_per_press() {
            makeBar()
            keySender.hold(host.Window.window, Qt.Key_Return, 4)
            compare(activatedSpy.count, 1)
            keySender.hold(host.Window.window, Qt.Key_Escape, 4)
            compare(backSpy.count, 1)
            compare(outer.leaked.length, 0, "the repeats are taken")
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

        // RUY-2177 (04 §5.5 "Room in the top bar"): in a short room the padding gives way first, then the row scrolls.
        function test_tabbar_in_a_short_room() {
            const bar = makeBar()
            const label = findChild(bar, "navLabel_import")
            const pill = findChild(bar, "navPill_import")
            const padding = () => Math.round((pill.width - label.implicitWidth) / 2 / bar.u)
            const wide = bar.width
            compare(padding(), Theme.spaceL)
            verify(!bar.overflows)
            bar.maximumWidth = bar.widthAt(Theme.spaceL) - 1
            compare(padding(), Theme.spaceM)
            bar.maximumWidth = bar.widthAt(Theme.spaceM) - 1
            compare(padding(), Theme.spaceS)
            verify(!bar.overflows, "every tab still shows")
            verify(bar.width < wide)
            verify(!findChild(bar, "navViewport").clip)
            // A step to another tab moves the heavier weight, never the padding.
            bar.maximumWidth = bar.compactWidth
            for (let i = 0; i < 3; ++i) {
                bar.currentIndex = i
                compare(padding(), Theme.spaceS)
                verify(!bar.overflows, "tab " + i)
            }
        }

        // The tab lies whole inside the bar, clear of its soft edges.
        function tabIsWhole(bar, key) {
            const mask = findChild(bar, "navFadeMask")
            const pill = findChild(bar, "navPill_" + key)
            const left = pill.mapToItem(bar, 0, 0).x
            return left >= bar.width * mask.before - 0.5 && left + pill.width <= bar.width * (1 - mask.after) + 0.5
        }
        function test_tabbar_scrolls_to_the_kept_tab() {
            const bar = makeBar()
            bar.maximumWidth = bar.compactWidth * 0.6
            const mask = findChild(bar, "navFadeMask")
            const whole = key => tabIsWhole(bar, key)
            verify(bar.overflows)
            compare(bar.width, bar.maximumWidth, "no wider than its room")
            verify(findChild(bar, "navViewport").clip)
            tryVerify(() => whole("systems"), 2000)
            compare(mask.before, 0, "nothing before the first tab")
            verify(mask.after > 0, "more after it")
            keyClick(Qt.Key_Right)
            tryVerify(() => whole("import"), 2000, "the focused tab is whole")
            keyClick(Qt.Key_Right)
            tryVerify(() => whole("settings"), 2000)
            verify(mask.before > 0)
            compare(mask.after, 0, "nothing after the last")
            // Without the focus the selected tab is the one that stays.
            bar.selectedKey = "systems"
            tryVerify(() => whole("settings"), 2000, "the focus is on Settings")
            stage.forceActiveFocus()
            tryVerify(() => whole("systems"), 2000, "the selected tab")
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

        // ---- TabBar on a panel, and the dot (RUY-2031, 04 §5.11) ---------------------------------

        function makePanelBar(props) {
            const panel = createTemporaryObject(panelBarComponent, stage, props ?? {})
            verify(panel)
            panel.bar.forceActiveFocus()
            tryVerify(() => panel.bar.activeFocus)
            return panel.bar
        }
        function dotsOf(bar) {
            return bar.keys.filter(k => findChild(bar, "navDot_" + k).visible)
        }

        function test_tabbar_on_a_panel_has_a_plain_ground() {
            const bar = makePanelBar()
            const plain = findChild(bar, "tabBarPanelGround")
            verify(plain)
            compare(plain.color, Theme.glass)
            compare(plain.border.width, 1)
            compare(plain.border.color, Theme.glassBorder)
            compare(plain.width, bar.width)
            compare(plain.height, bar.height)
            compare(plain.radius, bar.height / 2)
            for (const name of ["glassBlur", "glassShadow", "glassFill", "liquidLoader"])
                compare(findChild(bar, name), null, name + " is not there: no glass on glass")
            const glassBar = makeBar()                       // any other bar, by default
            verify(findChild(glassBar, "glassBlur"))
            compare(findChild(glassBar, "tabBarPanelGround"), null)
        }

        function test_tabbar_on_a_panel_widths_data() {
            return [{ tag: "six", keys: host.hubKeys.filter(k => k !== "downloads"), width: 492 },
                    { tag: "seven", keys: host.hubKeys, width: 572 },
                    { tag: "eight", keys: host.hubKeys.slice(0, 6).concat(["game", "power"]), width: 652 },
                    { tag: "seven at 720p", keys: host.hubKeys, width: 572, u: 2 / 3 }]
        }
        function test_tabbar_on_a_panel_widths(data) {
            const u = data.u ?? 1
            const bar = makePanelBar({ keys: data.keys, u: u })
            fuzzyCompare(bar.width, data.width * u, 0.01)
            fuzzyCompare(bar.height, 92 * u, 0.01)
            const first = findChild(bar, "navPill_apps")
            fuzzyCompare(first.width, 76 * u, 0.01)
            compare(first.width, first.height, "a round pill")
            fuzzyCompare(findChild(bar, "navPill_notifications").x - first.width - first.x, 4 * u, 0.01)
        }

        function test_tabbar_dot_shows_for_the_listed_keys_but_not_on_the_current_tab() {
            const bar = makePanelBar()
            compare(dotsOf(bar), [])
            bar.badgeKeys = ["notifications", "downloads"]
            compare(dotsOf(bar), ["notifications", "downloads"])
            const names = k => findChild(bar, "navPill_" + k).Accessible.name
            compare(names("notifications"), "Notifications, new")
            compare(names("downloads"), "Downloads, downloading")
            compare(names("audio"), "audio")
            keyClick(Qt.Key_Right)
            compare(bar.selectedKey, "notifications")
            compare(dotsOf(bar), ["downloads"], "the current tab's content says it")
            compare(names("notifications"), "notifications")
            compare(bar.Accessible.name, "notifications")
            // An owner that opens a tab on Accept: a focused pill that is not the current tab keeps its dot.
            bar.selectedKey = "apps"
            compare(dotsOf(bar), ["notifications", "downloads"])
            compare(bar.Accessible.name, "Notifications, new", "the bar speaks for the pill with the focus")
            bar.badgeKeys = []
            compare(dotsOf(bar), [])
            compare(bar.Accessible.name, "notifications")
        }

        function test_tabbar_dot_geometry_data() {
            return [{ tag: "1080p", u: 1 }, { tag: "720p", u: 2 / 3 }]
        }
        function test_tabbar_dot_geometry(data) {
            const bar = makePanelBar({ u: data.u })
            bar.badgeKeys = ["notifications"]
            const pill = findChild(bar, "navPill_notifications")
            const dot = findChild(bar, "navDot_notifications")
            const at = dot.mapToItem(pill, 0, 0)
            fuzzyCompare(dot.width, 18 * data.u, 0.01)
            fuzzyCompare(dot.height, 18 * data.u, 0.01)
            compare(dot.radius, dot.width / 2)
            fuzzyCompare(at.y, 12 * data.u, 0.01, "from the top edge")
            fuzzyCompare(pill.width - at.x - dot.width, 12 * data.u, 0.01, "from the right edge")
            compare(dot.color, Theme.primaryFill)
            fuzzyCompare(dot.border.width, 2 * data.u, 0.01)
            compare(dot.border.color, Theme.glassOpaque)
        }

        // Seven tabs with the focus, six without it, eight; the two dots, dark and light, 1080p and 720p. No words: one
        // language.
        function test_zz_screenshots_tabbar_on_a_panel() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            for (const theme of ["dreamglass", "daylight"]) {
                DeviceSettings.theme = theme
                tryCompare(Theme, "lightness", theme === "daylight" ? 1 : 0, 3000)          // its colours fade over tintMs
                for (const size of [[1920, 1080], [1280, 720]]) {
                    const u = size[1] / 1080
                    stage.width = size[0]
                    stage.height = size[1]
                    const sets = [host.hubKeys, host.hubKeys.filter(k => k !== "downloads"), host.hubKeys.slice(0, 6).concat(["game", "power"])]
                    const panels = sets.map((keys, i) => createTemporaryObject(panelBarComponent, stage,
                                                                               { u: u, keys: keys, x: 96 * u, y: (54 + i * 200) * u }))
                    for (const p of panels)
                        p.bar.badgeKeys = ["notifications", "downloads"]
                    panels[1].bar.currentIndex = 3
                    panels[2].bar.currentIndex = 1
                    panels[0].bar.forceActiveFocus()
                    tryVerify(() => findChild(panels[0].bar, "navGlide").active)
                    wait(Theme.glideMs + 50)
                    grabImage(stage).save(shotsDir + "/kit-tabbar-panel-" + theme + "-" + size[1] + ".png")
                    for (const p of panels)
                        p.destroy()
                }
            }
            DeviceSettings.theme = "dreamglass"
            stage.width = host.width
            stage.height = host.height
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
            // Centred in the band above the hint bar (Theme.bandTop .. bandBottom).
            fuzzyCompare(panel.y + panel.height / 2, (Theme.bandTop(data.h) + Theme.bandBottom(data.h, data.u)) / 2, 0.5)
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
            dialog.u = 1                                  // the safe area is the wider margin
            fuzzyCompare(dialog.room, 1280 * (1 - 2 * Theme.safeArea), 0.01)
            dialog.u = 2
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

        readonly property var romLabels: ({
            en: { play: "Play", fix: "Fix match…", del: "Delete…" },
            tr: { play: "Oyna", fix: "Eşleştir…", del: "Sil…" }
        })

        function makeHeader(props) {
            const header = createTemporaryObject(headerComponent, stage, props ?? {})
            verify(header)
            acceptedSpy.clear()
            focusedSpy.clear()
            blockedSpy.clear()
            acceptedSpy.target = header
            focusedSpy.target = header
            blockedSpy.target = header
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
            // RUY-1581: one rule for both kinds, a dimmed Accept is `actionBlocked`, never `actionAccepted`.
            compare(acceptedSpy.count, 0, "Accept on a dimmed primary does not fire it")
            compare(blockedSpy.count, 1, "the owner hears it was blocked, to say why")
            compare(blockedSpy.signalArguments[0][0], "play")
            items[2].forceActiveFocus()
            keyClick(Qt.Key_Return)
            compare(acceptedSpy.count, 1)
            compare(acceptedSpy.signalArguments[0][0], "delete")
            compare(blockedSpy.count, 1, "an action that is not dimmed is not blocked")
            compare(outer.leaked.length, 0)
        }

        // RUY-1581: a dimmed primary action blocks like a dimmed secondary one, and undimmed it fires again.
        function test_gameheader_dimmed_primary_is_blocked_then_accepted_once_undimmed() {
            const header = makeHeader()
            const play = header.actionItems()[0]
            play.forceActiveFocus()
            tryVerify(() => play.activeFocus)
            keyClick(Qt.Key_Return)
            keyClick(Qt.Key_Enter)
            compare(acceptedSpy.count, 0)
            compare(blockedSpy.count, 2)
            compare(blockedSpy.signalArguments[1][0], "play")
            header.actions = header.actions.map(a => Object.assign({}, a, { dimmed: false }))
            keyClick(Qt.Key_Return)
            compare(acceptedSpy.count, 1, "undimmed again, Accept fires")
            compare(blockedSpy.count, 2)
        }

        // RUY-1581: a button with `acceptOnRelease` always leaves the key to its owner (AcceptHold: a tap on the release,
        // a long press for the Options menu, key repeat swallowed), dimmed or not, of either kind; the owner's tap calls
        // ControlState.activate(), which is `accepted()` or, dimmed, `blocked()`. Any other button activates on the press.
        Component {
            id: acceptButtons
            Row {
                id: acceptRow
                property bool release: true
                property alias primary: pb
                property alias secondary: sb
                PrimaryButton {
                    id: pb
                    property int accepts: 0
                    property int blocks: 0
                    text: "Play"
                    acceptOnRelease: acceptRow.release
                    onAccepted: accepts++
                    onBlocked: blocks++
                }
                SecondaryButton {
                    id: sb
                    property int accepts: 0
                    property int blocks: 0
                    text: "Details"
                    acceptOnRelease: acceptRow.release
                    onAccepted: accepts++
                    onBlocked: blocks++
                }
            }
        }

        function test_accept_on_release_button_leaves_the_key_to_its_owner_dimmed_or_not_data() {
            return [{ tag: "primary", which: "primary" }, { tag: "secondary", which: "secondary" }]
        }
        function test_accept_on_release_button_leaves_the_key_to_its_owner_dimmed_or_not(data) {
            const row = createTemporaryObject(acceptButtons, stage)
            const button = row[data.which]
            button.forceActiveFocus()
            tryVerify(() => button.activeFocus)
            keyClick(Qt.Key_Return)
            compare(outer.leaked, [Qt.Key_Return], "the press is the owner's, to act on the release")
            compare(button.accepts + button.blocks, 0, "and the button does nothing itself")
            outer.leaked = []
            button.dimmed = true
            keyClick(Qt.Key_Return)
            keyClick(Qt.Key_Enter)
            compare(outer.leaked, [Qt.Key_Return, Qt.Key_Enter], "dimmed: the owner still gets the key (a long press opens Options)")
            compare(button.accepts + button.blocks, 0, "and the button emits nothing on a press")
            ControlState.activate(button)
            compare(button.blocks, 1, "the owner's tap on a dimmed button is blocked()")
            compare(button.accepts, 0)
            button.dimmed = false
            ControlState.activate(button)
            compare(button.accepts, 1, "and accepted() once it is not dimmed")
            compare(button.blocks, 1)
        }

        // The key repeat of a key held down, which a test key click cannot send.
        function repeatKey(button) {
            const event = { key: Qt.Key_Return, isAutoRepeat: true, accepted: false }
            ControlState.press(button, event)
            verify(event.accepted, "a repeat is taken by the button, not left to its owner")
        }

        function test_a_held_key_gives_one_blocked_or_one_accepted_data() {
            return [{ tag: "primary", which: "primary" }, { tag: "secondary", which: "secondary" }]
        }
        function test_a_held_key_gives_one_blocked_or_one_accepted(data) {
            const row = createTemporaryObject(acceptButtons, stage, { release: false })
            const button = row[data.which]
            button.forceActiveFocus()
            tryVerify(() => button.activeFocus)
            button.dimmed = true
            keyPress(Qt.Key_Return)
            repeatKey(button)
            repeatKey(button)
            keyRelease(Qt.Key_Return)
            compare(button.blocks, 1, "a dimmed key held down is one blocked()")
            compare(button.accepts, 0)
            compare(outer.leaked, [], "the press is the button's")
            button.dimmed = false
            keyPress(Qt.Key_Return)
            repeatKey(button)
            keyRelease(Qt.Key_Return)
            compare(button.accepts, 1, "and one accepted() when it is not dimmed")
            compare(button.blocks, 1)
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
                              { key: "fix", text: tc.romLabels.tr.fix, name: "hdrFix" }, { key: "delete", text: tc.romLabels.tr.del, name: "hdrDelete" }]
            compare(header.actionItems()[0], play, "the same primary button")
            compare(header.actionItems()[1], fix, "the same secondary button")
            compare(play.text, "40 %")
            verify(!play.dimmed)
            compare(fix.text, tc.romLabels.tr.fix)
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
        }

        // RUY-1574: a dimmed secondary action (a non-admin's Fix match and Delete) keeps the focus, shows at
        // `disabledOpacity` like a dimmed primary, says it is unavailable, and Accept does not fire it.
        function dimmedFix() {
            const header = makeHeader()
            header.actions = [{ key: "play", text: "Play", primary: true, name: "hdrPlay" },
                              { key: "fix", text: tc.romLabels.en.fix, dimmed: true, name: "hdrFix" },
                              { key: "delete", text: "Delete…", dimmed: true, name: "hdrDelete" }]
            return header
        }

        function test_secondary_dimmed_keeps_the_focus() {
            const header = dimmedFix()
            const items = header.actionItems()
            verify(items[1].dimmed && items[2].dimmed && !items[0].dimmed, "the header passes dimmed to a secondary action")
            items[1].forceActiveFocus()
            tryVerify(() => items[1].activeFocus)
            compare(focusedSpy.count, 1, "a dimmed secondary takes the focus")
            compare(focusedSpy.signalArguments[0][0], items[1])
            keyClick(Qt.Key_Down)
            compare(outer.leaked.length, 1, "an arrow key is the page's: the button does not eat it")
            items[2].forceActiveFocus()
            verify(items[2].activeFocus, "and so is the second one")
        }

        function test_secondary_dimmed_accept_is_inert() {
            const header = dimmedFix()
            const items = header.actionItems()
            items[1].forceActiveFocus()
            tryVerify(() => items[1].activeFocus)
            keyClick(Qt.Key_Return)
            keyClick(Qt.Key_Enter)
            compare(acceptedSpy.count, 0, "Accept does not fire a dimmed secondary action")
            compare(blockedSpy.count, 2, "the owner hears it was blocked, to say why")
            compare(blockedSpy.signalArguments[0][0], "fix")
            compare(outer.leaked.length, 0, "Accept stays with the button")
            header.actions = header.actions.map(a => Object.assign({}, a, { dimmed: false }))
            keyClick(Qt.Key_Return)
            compare(acceptedSpy.count, 1, "undimmed again, Accept fires")
            compare(blockedSpy.count, 2)
        }

        function test_secondary_dimmed_look() {
            const header = dimmedFix()
            const fix = header.actionItems()[1]
            const face = findChild(fix, "buttonFace")
            const label = findChild(fix, "buttonLabel")
            compare(label.opacity, Theme.disabledOpacity, "the label at disabledOpacity")
            compare(face.color.a, Theme.glass.a * Theme.disabledOpacity, "the glass fades at rest")
            compare(face.border.color.a, Theme.glassBorder.a * Theme.disabledOpacity, "and so does the rim")
            const plain = findChild(header.actionItems()[0], "buttonLabel")
            compare(plain.opacity, 1, "a primary that is not dimmed is at full strength")
            fix.forceActiveFocus()
            tryVerify(() => fix.activeFocus)
            compare(face.color, Theme.focusFill, "focused: the focus fill is not dimmed")
            compare(face.border.color, Theme.focusRing, "and neither is the ring")
            compare(face.border.width, Theme.focusRingWidth * fix.u)
            compare(label.opacity, Theme.disabledOpacity, "the label stays dim while focused")
            header.actions = header.actions.map(a => Object.assign({}, a, { dimmed: false }))
            compare(label.opacity, 1)
            compare(findChild(header.actionItems()[2], "buttonFace").color, Theme.glass)
        }

        function test_dimmed_buttons_say_they_are_unavailable() {
            const header = dimmedFix()
            const items = header.actionItems()
            compare(items[0].Accessible.name, "Play")
            compare(items[1].Accessible.name, tc.romLabels.en.fix + ", unavailable")
            header.actions = header.actions.map(a => Object.assign({}, a, { dimmed: a.key === "play" || a.key === "delete" }))
            compare(items[0].Accessible.name, "Play, unavailable", "a dimmed primary says it too: one rule, ControlState")
            compare(items[1].Accessible.name, tc.romLabels.en.fix)
            compare(items[2].Accessible.name, "Delete…, unavailable")
        }

        function test_gameheader_badges_and_status_lines_keep_their_items() {
            const header = makeHeader()
            const unavailable = findChild(header, "hdrUnavailable")
            verify(unavailable && !unavailable.visible, "a hidden entry keeps its badge")
            verify(findChild(header, "hdrSystem").visible)
            compare(findChild(header, "hdrIdentified").kind, "success")
            compare(findChild(header, "hdrSystem").kind, "neutral", "neutral by default")
            verify(findChild(header, "hdrSystem").properName, "a name's capitals are the badge's to keep")
            verify(!findChild(header, "hdrRegion").properName, "a word of the UI language by default")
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
            verify(header.factsLabel.visible && !header.summaryLabel.visible)
            header.facts = []
            verify(!header.factsLabel.visible, "an empty line hides")
            header.summary = "A <b>tag</b>"
            compare(header.summaryLabel.textFormat, Text.PlainText)
        }

        // RUY-1415: a secondary action with an `icon` is the gear (04 §5.6): the icon-only button, its circle only (no
        // 280 u minimum), `spaceM` after Play, `text` its accessible name; Accept signals its key like any action.
        function test_gameheader_icon_action_is_the_gear_data() {
            return [{ tag: "1080p", u: 1 }, { tag: "720p", u: 2 / 3 }]
        }
        function test_gameheader_icon_action_is_the_gear(data) {
            const u = data.u
            const header = makeHeader({ u: u })
            header.actions = [{ key: "play", text: "Play", primary: true, name: "hdrPlay" },
                              { key: "options", text: "App options", icon: "settings", name: "hdrGear" }]
            const play = header.actionItems()[0]
            const gear = header.actionItems()[1]
            compare(gear.objectName, "hdrGear")
            compare(gear.iconName, "settings")
            fuzzyCompare(gear.width, Theme.rowHeight * u, 0.01, "the circle, not 280 u")
            fuzzyCompare(gear.height, Theme.rowHeight * u, 0.01)
            tryVerify(() => Math.abs(gear.x - (play.width + Theme.spaceM * u)) < 0.01, 2000, "spaceM after Play")
            verify(!findChild(gear, "buttonLabel").visible)
            compare(gear.Accessible.name, "App options")
            gear.forceActiveFocus()
            tryVerify(() => gear.activeFocus)
            verify(findChild(gear, "buttonIcon").filled)
            keyClick(Qt.Key_Return)
            compare(acceptedSpy.count, 1)
            compare(acceptedSpy.signalArguments[0][0], "options")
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

        // ---- SystemTile (RUY-1553) --------------------------------------------------------------

        function makeTile(props) {
            const tile = createTemporaryObject(tileComponent, stage, Object.assign({ systemId: "ps2", name: "PlayStation", count: 214 }, props ?? {}))
            verify(tile)
            return tile
        }

        // A child's box in the tile's own coordinates (the art fills the tile and an unfocused tile is not scaled).
        function inTile(tile, name) {
            const item = findChild(tile, name)
            verify(item, name)
            const at = item.mapToItem(tile, 0, 0)
            return { x: at.x, y: at.y, w: item.width, h: item.height, item: item }
        }

        function test_systemtile_geometry_data() {
            return [{ tag: "1080p", u: 1 }, { tag: "720p", u: 2 / 3 }]
        }
        function test_systemtile_geometry(data) {
            const tile = makeTile({ u: data.u })
            fuzzyCompare(tile.width, 400 * data.u, 0.01)               // DS-1: tileWidth x tileHeight
            fuzzyCompare(tile.height, 260 * data.u, 0.01)
            fuzzyCompare(findChild(tile, "artCaptionFade").height, 150 * data.u, 0.01)
            const fade = inTile(tile, "artCaptionFade")
            fuzzyCompare(fade.y + fade.h, tile.height, 0.01, "the fade sits on the foot")
            const name = inTile(tile, "artCardTitle")
            const count = inTile(tile, "artCardDetail")
            fuzzyCompare(name.x, Theme.spaceM * data.u, 0.01)           // spaceM from the sides
            fuzzyCompare(name.w, tile.width - 2 * Theme.spaceM * data.u, 0.01)
            fuzzyCompare(count.x, Theme.spaceM * data.u, 0.01)
            fuzzyCompare(count.w, name.w, 0.01)
            fuzzyCompare(count.y + count.h, tile.height - 20 * data.u, 0.01, "the count sits 20 u above the foot")
            fuzzyCompare(name.y + name.h, count.y, 0.01, "the name sits right over the count")
            fuzzyCompare(name.item.font.pixelSize, Theme.typeHeadline * data.u, 1, "a font's pixel size is a whole number")
            compare(name.item.font.weight, Theme.weightDemiBold)
            fuzzyCompare(count.item.font.pixelSize, Theme.typeCaption * data.u, 1)
            compare(count.item.font.weight, Theme.weightRegular)
            compare(findChild(tile, "artCardPill").visible, false, "a tile has no state pill (A12.1.7)")
            fuzzyCompare(findChild(tile, "cardRing").radius, Theme.radiusM * data.u, 0.01)
        }

        function test_systemtile_caption_says_name_and_count() {
            const tile = makeTile()
            compare(findChild(tile, "artCardTitle").text, "PlayStation")
            compare(findChild(tile, "artCardDetail").text, "214 games")
            compare(tile.Accessible.name, "PlayStation, 214 games")
            tile.count = 1
            compare(findChild(tile, "artCardDetail").text, "1 game")
            tile.count = 0
            compare(findChild(tile, "artCardDetail").text, "0 games")
            DeviceSettings.language = "tr"
            tile.count = 214
            tryCompare(findChild(tile, "artCardDetail"), "text", "214 oyun")
            tile.count = 1
            tryCompare(findChild(tile, "artCardDetail"), "text", "1 oyun", 2000, "Turkish has one form")
        }

        // The count's colour follows the art's fade, both ways: no jump at either end (RUY-1910).
        function test_systemtile_count_colour_follows_the_fade() {
            const tile = makeTile()
            const line = findChild(tile, "artCardDetail")
            compare(line.color, Theme.text)
            tile.artOpacity = Theme.disabledOpacity
            compare(line.color, Theme.textDim)
            tile.artOpacity = (1 + Theme.disabledOpacity) / 2
            fuzzyCompare(line.color.a, (Theme.text.a + Theme.textDim.a) / 2, 0.01)
            fuzzyCompare(line.color.r, (Theme.text.r + Theme.textDim.r) / 2, 0.01)
            fuzzyCompare(line.color.g, (Theme.text.g + Theme.textDim.g) / 2, 0.01)
            fuzzyCompare(line.color.b, (Theme.text.b + Theme.textDim.b) / 2, 0.01)
            tile.artOpacity = 1
            compare(line.color, Theme.text)
        }

        function test_systemtile_elides_a_long_name_inside_the_tile() {
            const tile = makeTile({ name: "Sega Genesis and Mega Drive Collection, Special Edition" })
            const name = findChild(tile, "artCardTitle")
            verify(name.implicitWidth > name.width, "the name is wider than the tile's caption")
            compare(name.elide, Text.ElideRight)
            verify(name.truncated)
            const count = findChild(tile, "artCardDetail")
            compare(count.elide, Text.ElideRight)
        }

        function test_systemtile_without_art_shows_the_tint_and_the_first_letter() {
            const tile = makeTile({ u: 1 })
            const letter = inTile(tile, "artMonogram")
            compare(letter.item.visible, true)
            compare(letter.item.text, "P", "the system name's first letter")
            compare(letter.item.font.pixelSize, Theme.typeHero)
            compare(letter.item.font.weight, Theme.weightLight)
            fuzzyCompare(letter.y, 34, 0.5, "its top is 34 u from the tile's top, not centred")
            fuzzyCompare(letter.x + letter.w / 2, tile.width / 2, 0.5, "centred across")
            // The tint follows the id hash: another system, another hue; the same id the same one.
            const other = makeTile({ systemId: "snes", name: "Super Nintendo" })
            const same = makeTile({ systemId: "ps2" })
            const art = findChild(tile, "artMonogram").parent
            verify(Math.abs(art.hue - findChild(other, "artMonogram").parent.hue) > 0.001)
            compare(findChild(same, "artMonogram").parent.hue, art.hue)
            compare(findChild(other, "artMonogram").text, "S")
        }

        function test_systemtile_art_gets_its_top_in_scaled_units() {
            const tile = makeTile({ u: 2 / 3 })
            fuzzyCompare(inTile(tile, "artMonogram").y, 34 * 2 / 3, 0.5)
        }

        function test_systemtile_focus_lifts_the_tile_and_rings_it() {
            const tile = makeTile()
            const ring = findChild(tile, "cardRing")
            const shadow = findChild(tile, "cardLiftShadow")
            const layers = findChild(tile, "cardFocusLayers")
            compare(tile.scale, 1)
            compare(ring.border.width, 0, "no ring unfocused")
            compare(shadow.active, false)
            compare(layers.focused, false)
            tile.focused = true
            tryCompare(tile, "scale", Theme.focusScale)
            compare(ring.border.width, Theme.focusRingWidth)
            compare(ring.border.color, Theme.focusRing)
            compare(shadow.active, true)
            compare(layers.focused, true)
            compare(tile.z, 1, "above its neighbours")
            tile.focused = false
            tryCompare(tile, "scale", 1)
            compare(ring.border.width, 0)
            compare(shadow.active, false)
            // An Options menu open on it keeps the lift and drops the ring (the card's rule, unchanged).
            tile.anchored = true
            tryCompare(tile, "scale", Theme.focusScale)
            compare(ring.border.width, 0)
        }

        function test_systemtile_accept_pulse_shrinks_the_art_not_the_tile() {
            const tile = makeTile()
            tile.focused = true
            tryCompare(tile, "scale", Theme.focusScale)
            tile.pulse()
            const pulse = findChild(tile, "pulseAnimation")
            if (!Theme.reducedMotion)
                verify(pulse.running)
            compare(tile.scale, Theme.focusScale)
            tryVerify(() => !pulse.running)
        }

        function test_artcard_keeps_its_own_caption() {
            // The tile's variant is opt-in: a plain card keeps its caption, margins and fade (their users' tests stay as they were).
            const card = createTemporaryObject(artCardComponent, stage, { itemId: "steam:620", title: "Portal 2", detail: "PC" })
            verify(card)
            compare(card.headlineCaption, false)
            const title = inTile(card, "artCardTitle")
            compare(title.item.font.pixelSize, Theme.typeCaption)
            fuzzyCompare(title.x, Theme.spaceS, 0.01)
            fuzzyCompare(inTile(card, "artCardDetail").y + inTile(card, "artCardDetail").h, card.height - Theme.spaceS, 0.01)
            fuzzyCompare(findChild(card, "artCaptionFade").height, card.height / 2, 0.01)
            const letter = inTile(card, "artMonogram")
            fuzzyCompare(letter.y + letter.h / 2, card.height / 2, 1, "the letter stays centred")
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

        // ---- the glide column (RUY-1410) ----------------------------------------------------------

        Component {
            id: glideHost
            Item {
                id: area
                width: 600
                height: 400
                property alias glide: glideColumn
                GlideColumn {
                    id: glideColumn
                    objectName: "galleryGlide"
                    columnName: "galleryGlideColumn"
                    bleedSide: 20
                    bleedBottom: 50
                    Rectangle { objectName: "glideA"; width: parent.width; height: 300; color: "transparent" }
                    Rectangle { objectName: "glideB"; width: parent.width; height: 300; color: "transparent" }
                    Rectangle { objectName: "glideC"; width: parent.width; height: 300; color: "transparent" }
                }
            }
        }

        // The viewport clips and reaches past its parent by the bleeds; the column keeps the parent's width and x.
        function test_glidecolumn_reaches_past_the_content_by_its_bleeds() {
            const area = createTemporaryObject(glideHost, stage, { x: 100, y: 50 })
            verify(area)
            const glide = area.glide
            verify(glide.clip)
            compare(glide.x, -20)
            compare(glide.width, 640)
            compare(glide.height, 450)
            compare(glide.viewHeight, 400, "scrolling uses the room above the bottom bleed")
            const column = findChild(glide, "galleryGlideColumn")
            compare(column.x, 20, "the column is inset by the side bleed: the content stays where the parent puts it")
            compare(column.width, 600)
            compare(column.spacing, Theme.spaceXxl)
            compare(glide.offset, 0)
            compare(column.y, 0)
        }

        // `scrollTo` puts a block's top at the viewport's top and the column glides there; never past its own end; null is the
        // top, moved up by `topOffset`.
        function test_glidecolumn_scrolls_to_a_block_and_never_past_the_end() {
            const area = createTemporaryObject(glideHost, stage)
            const glide = area.glide
            const column = findChild(glide, "galleryGlideColumn")
            const second = findChild(glide, "glideB")
            glide.scrollTo = second
            compare(glide.offset, second.y, "the block's top")
            verify(second.y > 0)
            tryVerify(() => Math.abs(column.y + glide.offset) < 0.5, 2000, "the column glides to the offset")
            glide.scrollTo = findChild(glide, "glideC")
            compare(glide.offset, column.height - glide.viewHeight, "the last block stops at the column's end")
            verify(glide.offset < glide.scrollTo.y)
            glide.scrollTo = null
            glide.topOffset = 12
            compare(glide.offset, 12, "no block: the top, moved up by topOffset")
            tryVerify(() => Math.abs(column.y + 12) < 0.5, 2000)
            glide.topOffset = 0
            tryVerify(() => Math.abs(column.y) < 0.5, 2000, "and back to the top")
        }

        // A view that is the whole screen (RUY-2152): it reaches over the content area too, a heading rests `restAt` under its top,
        // and a block that is wholly above that line has passed.
        function test_glidecolumn_rests_a_block_under_the_top_of_the_screen() {
            const area = createTemporaryObject(glideHost, stage, { y: 200 })
            const glide = area.glide
            const first = findChild(glide, "glideA")
            const second = findChild(glide, "glideB")
            verify(!glide.passed(first), "at rest nothing has passed")
            glide.bleedTop = 200
            glide.restAt = 64
            compare(glide.mapToItem(stage, 0, 0).y, 0)
            compare(glide.viewHeight, 600)
            compare(glide.offset, 0)
            glide.scrollTo = second
            compare(glide.offset, second.y - 64)
            verify(glide.passed(first), "its bottom is at the line")
            verify(!glide.passed(second))
            glide.scrollTo = null
            glide.topOffset = 250
            verify(glide.passed(first), "its last 50 are over the line")
            glide.topOffset = 200
            verify(!glide.passed(first), "its last 100 are not")
            glide.topOffset = 0
            glide.scrollTo = second
            // The item with the focus stays whole in the view, whatever block is asked for.
            glide.focusStop = first
            compare(glide.offset, 0, "the first block has the focus: it does not leave")
            glide.focusStop = null
            glide.shadeBottom = 100
            compare(glide.viewHeight, 500, "the hint shade's part is no room for the end")
            glide.shadeBottom = 0
            glide.restAt = 0
            glide.bleedTop = 0
            glide.scrollTo = first
            compare(glide.offset, 0, "never above the column's top")
        }

        // A whole-screen view with blocks that have a heading and rows (GlideBlock), as a game page has.
        Component {
            id: fadeHost
            Item {
                width: 600
                height: 500
                property alias glide: fading
                property alias info: infoBlock
                GlideColumn {
                    id: fading
                    safeTop: 54
                    Rectangle { objectName: "fadeHeader"; width: parent.width; height: 300; color: "transparent" }
                    GlideBlock {
                        id: infoBlock
                        objectName: "fadeInfo"
                        heading: "Information"
                        headingName: "fadeHeading"
                        rows: [rowA, rowB, rowC]
                        Rectangle { id: rowA; objectName: "fadeRowA"; width: parent.width; height: 200; color: "transparent" }
                        Rectangle { id: rowB; objectName: "fadeRowB"; width: parent.width; height: 200; color: "transparent" }
                        Rectangle { id: rowC; objectName: "fadeRowC"; width: parent.width; height: 200; color: "transparent" }
                    }
                    Rectangle { objectName: "fadeLast"; width: parent.width; height: 400; color: "transparent" }
                }
            }
        }

        // A block: the heading, then the rows, `spaceS` apart, as wide as the column; the column's spacing around it.
        function test_glideblock_puts_its_heading_over_its_rows() {
            const area = createTemporaryObject(fadeHost, stage)
            const heading = findChild(area, "fadeHeading")
            compare(heading.text, "Information")
            compare(heading.font.pixelSize, Theme.typeHeadline)
            compare(heading.Accessible.role, Accessible.Heading)
            compare(area.info.width, 600)
            tryCompare(area.info, "y", 300 + Theme.spaceXxl)
            compare(findChild(area, "fadeRowA").mapToItem(area.info, 0, 0).y, heading.height + Theme.spaceS)
            compare(findChild(area, "fadeRowB").mapToItem(findChild(area, "fadeRowA"), 0, 0).y, 200 + Theme.spaceS)
        }

        function fadeShows(area, names) {
            for (const name of ["fadeHeader", "fadeHeading", "fadeRowA", "fadeRowB", "fadeRowC", "fadeLast"])
                tryCompare(findChild(area, name), "opacity", names.includes(name) ? 1 : 0, 2000, name)
        }

        // Nothing is half cut at the screen's top (04 §5.16): what starts above the safe area fades out, piece by piece, a block
        // over the resting line as a whole; what holds the focus never does; at the column's top all of it shows.
        function test_glidecolumn_fades_what_starts_above_the_safe_area() {
            const area = createTemporaryObject(fadeHost, stage)
            const glide = area.glide
            const part = name => findChild(area, name)
            const shows = names => fadeShows(area, names)
            tryCompare(area.info, "y", 300 + Theme.spaceXxl)
            compare(glide.restAt, 54 + Theme.spaceXxl, "headings rest spaceXxl under the safe area's top")
            shows(["fadeHeader", "fadeHeading", "fadeRowA", "fadeRowB", "fadeRowC", "fadeLast"])

            glide.scrollTo = area.info
            compare(glide.offset, area.info.y - glide.restAt)
            shows(["fadeHeading", "fadeRowA", "fadeRowB", "fadeRowC", "fadeLast"])

            // The last row has the focus: the heading and the rows cut by the edge go, that row and what is under it stay.
            glide.focusStop = part("fadeRowC")
            const top = name => part(name).mapToItem(glide.column, 0, 0).y - glide.offset
            verify(top("fadeHeading") < 54 && top("fadeRowA") < 54 && top("fadeRowC") >= 54)
            shows(["fadeRowC", "fadeLast"].concat(top("fadeRowB") >= 54 ? ["fadeRowB"] : []))

            // A row taller than the room, cut at the top, is what the player reads.
            part("fadeRowC").height = 700
            glide.topOffset = 1000
            glide.scrollTo = null
            verify(top("fadeRowC") < 54)
            shows(["fadeRowC", "fadeLast"])
            glide.focusStop = null
            shows(["fadeLast"])

            glide.topOffset = 0
            shows(["fadeHeader", "fadeHeading", "fadeRowA", "fadeRowB", "fadeRowC", "fadeLast"])
        }

        // RUY-2495: a busy button's action runs; nobody starts it again, also not the owner of an `acceptOnRelease` one.
        function test_a_busy_button_does_not_activate_data() {
            return [{ tag: "on the press", onRelease: false }, { tag: "on release, by its owner", onRelease: true }]
        }
        function test_a_busy_button_does_not_activate(data) {
            const button = createTemporaryObject(primaryComponent, stage, { busy: true, acceptOnRelease: data.onRelease })
            pressedSpy.target = button
            pressedSpy.clear()
            button.forceActiveFocus()
            keyClick(Qt.Key_Return)
            ControlState.activate(button)
            compare(pressedSpy.count, 0)
            button.busy = false
            ControlState.activate(button)
            compare(pressedSpy.count, 1, "and does when the action is over")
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

        // The Systems tab's first row where the ROM Manager puts it (x 96, y 258, `spaceL` apart; DS-1): the first tile
        // focused, a one-game system, a long name, and the second row below at rest; EN and TR, 1080p and 720p.
        function test_zz_systemtile_screenshots() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            const systems = [
                { id: "ps2", names: { en: "PlayStation", tr: "PlayStation" }, count: 214 },
                { id: "snes", names: { en: "Super Nintendo", tr: "Super Nintendo" }, count: 96 },
                { id: "gba", names: { en: "Game Boy Advance", tr: "Game Boy Advance" }, count: 1 },
                { id: "md", names: { en: "Sega Genesis and Mega Drive Collection", tr: "Sega Genesis ve Mega Drive Koleksiyonu" }, count: 38 },
                { id: "n64", names: { en: "Nintendo 64", tr: "Nintendo 64" }, count: 22 },
                { id: "dc", names: { en: "Dreamcast", tr: "Dreamcast" }, count: 17 },
                { id: "psx", names: { en: "Saturn", tr: "Saturn" }, count: 9 },
                { id: "nes", names: { en: "NES", tr: "NES" }, count: 4 }
            ]
            for (const lang of ["en", "tr"]) {
                DeviceSettings.language = lang
                for (const size of [[1920, 1080], [1280, 720]]) {
                    const u = size[1] / 1080
                    stage.width = size[0]
                    stage.height = size[1]
                    const tiles = []
                    for (let i = 0; i < systems.length; ++i) {
                        const col = i % 4
                        const row = Math.floor(i / 4)
                        tiles.push(createTemporaryObject(tileComponent, stage, {
                            u: u, systemId: systems[i].id, name: systems[i].names[lang], count: systems[i].count,
                            x: (96 + col * (Theme.tileWidth + Theme.spaceL)) * u, y: (258 + row * (Theme.tileHeight + Theme.spaceL)) * u,
                            focused: i === 0, opacity: row === 1 ? Theme.peekOpacity : 1
                        }))
                    }
                    tryCompare(tiles[0], "scale", Theme.focusScale)
                    wait(Theme.focusMs + 50)
                    grabImage(stage).save(shotsDir + "/kit-systemtile-" + lang + "-" + size[1] + ".png")
                    for (const tile of tiles)
                        tile.destroy()
                }
            }
            stage.width = host.width
            stage.height = host.height
        }

        // RUY-1912 (04 §5.8 boards 1, 2a to 2c, 3a to 3c, 9a): the filter bar and its sheets over a grid of cards, in
        // English and Turkish, at 1080p and 720p. Each state sets the gallery's filters, then the focus.
        function filterShot(state, bar) {
            const on = {}
            filters.query = ""
            filters.sort = "played"
            filters.size = "m"
            switch (state) {
            case "chips":
                for (const k of ["source:rom", "system:Game Boy", "system:Game Boy Color"])
                    on[k] = true
                break
            case "fold":
                for (const k of ["source:rom", "system:Nintendo Entertainment System", "system:Super Nintendo Entertainment System",
                                 "system:Nintendo 64", "system:Game Boy", "system:Game Boy Color", "system:Game Boy Advance"])
                    on[k] = true
                break
            case "filter-top":
                on["source:steam"] = true
                break
            case "filter-system":
                on["system:Game Boy"] = true
                on["system:Game Boy Color"] = true
                break
            case "sort-view":
                on["source:rom"] = true
                on["system:Game Boy Advance"] = true
                filters.sort = "name"
                filters.size = "l"
                break
            case "search":
                on["source:steam"] = true
                filters.query = "portal"
                break
            }
            filters.on = on
            switch (state) {
            case "default":
                return findChild(bar, "filterButton_0")
            case "chips":
                return findChild(bar, "filterChip_system_Game Boy")
            case "fold":
                return findChild(bar, "filterMore")
            case "search":
                return findChild(bar, "filterSearch")
            }
            return null
        }
        function filterSheetFocus(state, bar) {
            if (state === "filter-top") {
                findChild(bar, "filterButton_0").forceActiveFocus()
                keyClick(Qt.Key_Return)
                keyClick(Qt.Key_Down)
            } else if (state === "filter-system") {
                findChild(bar, "filterButton_0").forceActiveFocus()
                keyClick(Qt.Key_Return)
                const target = 4 + filters.systems.indexOf("Game Boy Color")
                for (let i = 0; i < target; ++i)
                    keyClick(Qt.Key_Down)
            } else if (state === "sort-view") {
                findChild(bar, "filterButton_1").forceActiveFocus()
                keyClick(Qt.Key_Return)
                for (let i = 0; i < 3; ++i)
                    keyClick(Qt.Key_Down)
            }
        }
        function test_zz_screenshots_filterbar() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            const titles = ["Moss Run", "Tin Harbor", "Salt and Sparrow", "Lantern Kid", "Brick Alley", "Mole Mine", "Sky Ferry",
                            "Pocket Meadow", "Bell Garden", "Sprout Smash", "Mini Dungeon", "Coral Kite"]
            for (const lang of ["en", "tr"]) {
                DeviceSettings.language = lang
                filters.lang = lang
                for (const size of [[1920, 1080], [1280, 720]]) {
                    const u = size[1] / 1080
                    stage.width = size[0]
                    stage.height = size[1]
                    const cards = []
                    for (let i = 0; i < titles.length; ++i) {
                        const col = i % 4
                        const rowAt = Math.floor(i / 4)
                        cards.push(createTemporaryObject(artCardComponent, stage, {
                            u: u, itemId: "gallery:" + i, title: titles[i], width: Theme.cardWidthHero * u,
                            height: Theme.cardArtHeight(Theme.cardWidthHero) * u,
                            x: (96 + 28 + col * (Theme.cardWidthHero + Theme.cardGap)) * u,
                            y: (393 + rowAt * (Theme.cardArtHeight(Theme.cardWidthHero) + Theme.cardGap)) * u,
                            opacity: rowAt === 2 ? Theme.peekOpacity : 1
                        }))
                    }
                    for (const state of ["default", "chips", "fold", "search", "filter-top", "filter-system", "sort-view"]) {
                        const bar = createTemporaryObject(filterBarComponent, stage, { u: u, x: 96 * u, y: 277 * u, width: 1728 * u })
                        const target = filterShot(state, bar)
                        bar.forceActiveFocus()
                        if (target)
                            target.forceActiveFocus()
                        else
                            filterSheetFocus(state, bar)
                        const sheet = findChild(stage, "filterSheet")
                        if (sheet && sheet.shown)
                            tryCompare(sheet, "opacity", 1)
                        wait(Theme.glideMs + 50)
                        grabImage(stage).save(shotsDir + "/kit-filterbar-" + state + "-" + lang + "-" + size[1] + ".png")
                        if (sheet && sheet.shown)
                            sheet.close()
                        bar.destroy()
                        wait(0)
                    }
                    for (const card of cards)
                        card.destroy()
                }
            }
            filters.lang = "en"
            filters.on = ({})
            stage.width = host.width
            stage.height = host.height
        }
    }
}
