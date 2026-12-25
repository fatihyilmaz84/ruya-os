import QtQuick
import QtTest
import RuyaShell

// The notification row by itself (RUY-2137, 04 §5.5 "Notification row"), at 1080p in its two widths: the Hub's 688 and the
// page's 1251. The page around it is tst_notifications.
Item {
    id: host
    width: 1300
    height: 400

    Component {
        id: rowComponent
        NotificationRow { u: 1; width: 688; timeText: "14 dk önce" }
    }

    // The rows on their two grounds (screenshots): a page's at the left, a panel's at the right.
    Component {
        id: sheetComponent
        Item {
            id: sheet
            property real u: 1
            property var items: []
            property int focusAt: 0
            property string minutes
            anchors.fill: parent
            Backdrop { anchors.fill: parent }
            Rectangle {
                x: 1100 * sheet.u; width: parent.width - x; height: parent.height
                color: Theme.glassOpaque
            }
            Repeater {
                model: 2
                Column {
                    id: side
                    required property int index
                    readonly property bool panel: index === 1
                    x: (panel ? 1160 : 48) * sheet.u
                    y: 48 * sheet.u
                    spacing: Theme.spaceS * sheet.u
                    Repeater {
                        model: sheet.items
                        NotificationRow {
                            required property var modelData
                            required property int index
                            u: sheet.u
                            width: (side.panel ? 688 : 1000) * sheet.u
                            item: modelData
                            fresh: modelData.fresh === true
                            timeText: sheet.minutes
                            hasOptions: !pinned
                            onPanel: side.panel
                            focused: index === sheet.focusAt
                        }
                    }
                }
            }
        }
    }

    TestCase {
        id: tc
        name: "NotificationRow"
        when: windowShown

        readonly property string hopper: "play.com.example.starhopper"
        // The board's long texts (Notes-long-tr).
        readonly property var longTr: ({ id: 1, kind: "warning", icon: "sports_esports",
            title: "DualSense yanıt vermeyi bıraktı ve bağlantısı kesildi",
            body: "Yeniden bağlamak için PS düğmesine basılı tutun veya USB kablosuyla takın." })

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            Library.resetMockForTests("play")
            tryVerify(() => Library.item("flatpak:" + tc.hopper).id !== undefined)
        }
        function cleanup() {
            Library.resetMockForTests("")
            DeviceSettings.theme = "dreamglass"
            DeviceSettings.language = "en"
            host.width = 1300
            host.height = 400
        }

        function rowOf(item, props) {
            const row = createTemporaryObject(rowComponent, host, Object.assign({ item: item }, props ?? {}))
            verify(row)
            waitForRendering(row)
            return row
        }
        // The rectangle of a part in the row.
        function placeOf(row, name) {
            const part = findChild(row, name)
            return part.mapToItem(row, Qt.rect(0, 0, part.width, part.height))
        }

        function test_two_lines_and_what_stands_where() {
            const row = rowOf({ id: 1, kind: "success", title: "Tide Runner is ready", body: "Installed" }, { fresh: true, width: 1251 })
            compare(row.implicitHeight, 112)
            const title = findChild(row, "notificationTitle"), body = findChild(row, "notificationBody")
            compare(title.font.weight, Theme.weightDemiBold, "new: DemiBold")
            compare(body.color, Theme.text)
            compare(placeOf(row, "notificationTitle").x, 24 + 64 + 24, "the texts start after the slot")
            const time = placeOf(row, "notificationTime"), dot = placeOf(row, "notificationDot")
            compare(time.x + time.width, 1251 - 24)
            compare(time.y, placeOf(row, "notificationTitle").y, "the time is on the first line")
            compare(dot.x + dot.width, 1251 - 24)
            const line = placeOf(row, "notificationBody")
            fuzzyCompare(dot.y + dot.height / 2, line.y + row.detailLine / 2, 1, "the dot is on the detail's line")
            verify(!findChild(row, "notificationFailure").visible)
            row.fresh = false
            compare(title.font.weight, Theme.weightRegular, "read: Regular")
            verify(!findChild(row, "notificationDot").visible, "and no dot")
        }

        function test_without_a_detail_the_title_is_in_the_middle() {
            const row = rowOf({ id: 1, kind: "info", title: "Wallpaper added" })
            compare(row.implicitHeight, 112)
            const title = placeOf(row, "notificationTitle")
            compare(title.y + row.lineStep / 2, 56)
        }

        // A long title and detail are whole while the row has the focus, in the narrow width too, and cut at rest.
        function test_the_focused_row_shows_its_whole_text_data() {
            return [{ tag: "688", width: 688 }, { tag: "688 new", width: 688, fresh: true, hasOptions: true }, { tag: "1251", width: 1251 }]
        }
        function test_the_focused_row_shows_its_whole_text(data) {
            const row = rowOf(tc.longTr, { width: data.width, fresh: data.fresh === true, hasOptions: data.hasOptions === true })
            compare(placeOf(row, "notificationBadge").y, 24, "in the middle of a row of two lines")
            const title = findChild(row, "notificationTitle"), body = findChild(row, "notificationBody")
            compare(row.implicitHeight, 112)
            compare([title.lineCount, body.lineCount], [1, 1])
            const cut = title.truncated || body.truncated
            compare(cut, data.width === 688, "cut at rest only where there is no room")
            const top = placeOf(row, "notificationTitle").y
            row.focused = true
            verify(!title.truncated && !body.truncated, "both are whole: " + title.lineCount + " and " + body.lineCount + " lines")
            tryCompare(row, "implicitHeight", 112 + (title.lineCount + body.lineCount - 2) * 36)
            if (cut)
                compare(row.implicitHeight, 184, "two lines of each")
            compare(placeOf(row, "notificationTitle").y, top, "the first line stays where it was")
            compare(placeOf(row, "notificationBadge").y, 24, "and so does the badge")
            const foot = placeOf(row, "notificationBody").y + body.lineCount * row.detailLine
            verify(foot <= row.implicitHeight - top, "inside the row: " + foot)
            verify(placeOf(row, "notificationTitle").x + title.width <= placeOf(row, "notificationTime").x, "clear of the time")
            row.focused = false
            tryCompare(row, "implicitHeight", 112)
            compare([title.lineCount, body.lineCount], [1, 1])
        }

        // More than two lines of the title and three of the detail do not fit: the rest is cut, as nothing a row can hold is endless.
        function test_the_growth_has_an_end() {
            const words = "Bağlantı kesildi ve yeniden kurulamadı. ".repeat(12)
            const row = rowOf({ id: 1, kind: "info", title: words, body: words }, { focused: true })
            compare(findChild(row, "notificationTitle").lineCount, 2)
            compare(findChild(row, "notificationBody").lineCount, 3)
            tryCompare(row, "implicitHeight", 112 + 3 * 36)
        }

        function test_a_pinned_item_is_never_cut() {
            const words = "Güncellemeyi bitirmek için konsol iki dakika içinde yeniden başlatılacak. ".repeat(4)
            const row = rowOf({ id: 1, kind: "warning", pinned: true, title: words, body: words }, { fresh: true })
            const title = findChild(row, "notificationTitle"), body = findChild(row, "notificationBody")
            verify(title.lineCount > 2 && body.lineCount > 3, title.lineCount + " and " + body.lineCount)
            verify(!title.truncated && !body.truncated)
            compare(row.implicitHeight, 112 + (title.lineCount + body.lineCount - 2) * 36, "at once, without the focus")
            verify(findChild(row, "notificationPin").visible, "the pin")
            verify(!findChild(row, "notificationDot").visible, "in place of the dot")
        }

        function test_the_mark_and_its_place() {
            const row = rowOf(tc.longTr, { hasOptions: true })
            const mark = findChild(row, "notificationOptionsMark"), body = findChild(row, "notificationBody")
            verify(!mark.visible, "at rest there is no mark")
            const width = body.width
            row.focused = true
            waitForRendering(row)       // the marks are laid out with the frame
            verify(mark.visible)
            compare(body.width, width, "but its place is kept: the line ends at the same letter")
            verify(body.x + body.width <= mark.mapToItem(row, 0, 0).x)
            row.anchored = true
            verify(!mark.visible, "nor is there one while the menu is open")
            const card = findChild(row, "notificationCard")
            compare(card.border.width, 0, "and no ring")
            tryCompare(card, "color", Theme.selectedFill)
            row.anchored = false
            row.hasOptions = false
            verify(!mark.visible, "nothing to open: no mark")
        }

        // The badge has the toast's ground, which its status colours are measured on (tst_theme_contrast).
        function test_the_badge_has_the_toasts_ground() {
            const row = rowOf({ id: 1, kind: "error", title: "Too hot" }, { focused: true })
            compare(findChild(row, "notificationBadge").color, Theme.toastBackground)
        }

        function test_a_failure_says_so() {
            const row = rowOf({ id: 1, kind: "error", title: "Rook & Ember failed", body: "Not enough space. Free up 1.2 GB." })
            const glyph = placeOf(row, "notificationFailure"), body = placeOf(row, "notificationBody")
            verify(findChild(row, "notificationFailure").visible)
            compare(glyph.x + glyph.width + Theme.spaceXs, body.x)
            compare(findChild(row, "notificationBody").color, Theme.text, "in a colour that reads on the focus fill too")
        }

        // A game's or an app's item has its cover, by the rule of every cover card; anything else has the badge.
        function test_the_cover_of_a_game_or_an_app() {
            const row = rowOf({ id: 1, kind: "success", title: "Star Hopper is ready", body: "Installed", appId: tc.hopper })
            const cover = findChild(row, "notificationCover")
            verify(cover)
            verify(!findChild(row, "notificationBadge").visible, "no badge beside it")
            compare(cover.picture, Library.item("flatpak:" + tc.hopper).art.cover)
            compare([cover.width, cover.height], [56, 84])
            const place = placeOf(row, "notificationCover")
            compare(place.x + place.width / 2, 24 + 32, "in the middle of the slot")
            compare(place.y + place.height / 2, 56)
            row.item = Object.assign({}, row.item, { body: Array(40).fill("Installed").join(" ") })
            row.focused = true
            tryCompare(row, "height", 112 + 2 * row.lineStep)
            compare(placeOf(row, "notificationCover"), place, "and it stays there in a row that grows")
        }

        function test_an_item_whose_app_is_gone_has_the_badge() {
            const row = rowOf({ id: 1, kind: "success", title: "Star Hopper is ready", appId: tc.hopper })
            verify(row.hasCover)
            Library.mockRemoveItem("flatpak:" + tc.hopper)
            tryVerify(() => !row.hasCover)
            verify(findChild(row, "notificationBadge").visible)
            compare(findChild(row, "notificationGlyph").name, "check_circle", "its kind's glyph")
            row.item = { id: 1, kind: "success", icon: "usb", title: "Drive inserted" }
            compare(findChild(row, "notificationGlyph").name, "usb", "its own glyph")
        }

        function test_it_is_read_out_whole() {
            const row = rowOf({ id: 1, kind: "info", title: "Drive inserted", body: "STICK" }, { fresh: true })
            compare(row.Accessible.name, "Drive inserted, STICK, 14 dk önce, New")
            row.item = { id: 1, kind: "info", title: "Drive inserted", body: "", pinned: true }
            compare(row.Accessible.name, "Drive inserted, 14 dk önce, Pinned")
        }

        // ---- screenshots (dev.ps1 shots) ----

        function test_zz_rows_data() {
            const out = []
            for (const lang of ["en", "tr"]) {
                for (const theme of ["dreamglass", "daylight"]) {
                    for (const height of [1080, 720])
                        out.push({ tag: theme + "-" + height + "-" + lang, theme: theme, height: height, tr: lang === "tr" })
                }
            }
            out.push({ tag: "aurora-1080-tr", theme: "aurora", height: 1080, tr: true })
            return out
        }
        function test_zz_rows(data) {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            const say = (en, tr) => data.tr ? tr : en
            host.width = data.height * 16 / 9
            host.height = data.height
            DeviceSettings.theme = data.theme
            DeviceSettings.language = data.tr ? "tr" : "en"
            const items = [
                { id: 1, kind: "warning", icon: "system_update", pinned: true, fresh: true, title: say("Restart to finish the update", "Güncelleme için yeniden başlatın"), body: say("RuyaOS 0.0.107 is ready", "RuyaOS 0.0.107 hazır") },
                { id: 2, kind: "success", appId: tc.hopper, fresh: true, title: say("Star Hopper is ready", "Star Hopper hazır"), body: say("Installed", "Yüklendi") },
                data.tr ? Object.assign({ fresh: true }, tc.longTr)
                        : { id: 3, kind: "warning", icon: "sports_esports", fresh: true, title: "DualSense lost its connection unexpectedly",
                            body: "Hold the PS button to connect it again, or plug it in with a USB cable." },
                { id: 4, kind: "error", appId: "org.example.Racer", fresh: true, title: say("Turbo Racer failed", "Turbo Racer indirilemedi"), body: say("Not enough space. Free up 1.2 GB.", "Yeterli alan yok. 1,2 GB yer açın.") },
                { id: 5, kind: "info", icon: "usb", title: say("Drive inserted", "Sürücü takıldı"), body: "KINGSTON" },
                { id: 6, kind: "success", title: say("Wallpaper added", "Duvar kağıdı eklendi") }
            ]
            const sheet = createTemporaryObject(sheetComponent, host, { u: data.height / 1080, items: items, focusAt: 2, minutes: say("14 min ago", "14 dk önce") })
            verify(sheet)
            wait(900)
            grabImage(sheet).save(shotsDir + "/" + "notification-row-" + data.tag + ".png")
        }
    }
}
