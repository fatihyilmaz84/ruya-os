import QtQuick
import QtTest
import RuyaShell
import "Discs.js" as Discs
import "SettingsNav.js" as SettingsNav

// The one disc of a person (04 §5.19, RUY-2481): the picture, else the letter, a temporary guest as the grey
// person, never an empty disc; the colours and avatars a person can choose; the rows; and the focus, which stays
// on the same person when the list is told again.
Item {
    id: host
    width: 1280
    height: 720

    Component { id: discComponent; PersonDisc { width: 200; name: "Ada"; fill: "#c8372b" } }
    Component { id: rowComponent; SettingRow { kind: "item"; width: 900; label: "Ada"; personName: "Ada"; personColor: "#c8372b" } }
    Component { id: shellComponent; Shell { anchors.fill: parent; version: "test"; focus: true } }
    Component { id: boundName; QtObject { readonly property string name: Profiles.avatars[0].name } }
    Component { id: pickerComponent; ProfilePicker { anchors.fill: parent; u: host.height / 1080; focus: true } }

    // Every size of 04 §5.19 with each thing a disc can hold, for the screenshots.
    Component {
        id: galleryComponent
        Item {
            id: gallery
            property real u: 1
            anchors.fill: parent
            Backdrop { anchors.fill: parent }
            Column {
                anchors.centerIn: parent
                spacing: Theme.spaceS * gallery.u
                Repeater {
                    model: [200, 160, 120, 96, 64, 48]
                    Row {
                        id: line
                        required property int modelData
                        spacing: Theme.spaceM * gallery.u
                        Text {
                            anchors.verticalCenter: parent.verticalCenter
                            width: 80 * gallery.u
                            text: line.modelData
                            color: Theme.text
                            font.pixelSize: Theme.typeCaption * gallery.u
                        }
                        Repeater {
                            model: [{ avatar: "rocket", color: "#3a5bd9" }, { avatar: "fox", color: "#c8372b" },
                                    { avatar: "tea_glass", color: "#0f7a76" }, { avatar: "snowflake", color: "#8a6a00" },
                                    { avatar: "", color: "#8a4ccf" }, { avatar: "", color: "", guest: true }]
                            PersonDisc {
                                required property var modelData
                                width: line.modelData * gallery.u
                                name: "Sam"
                                guest: modelData.guest ?? false
                                fill: modelData.color || "transparent"
                                picture: Profiles.avatars.find(a => a.id === modelData.avatar)?.picture ?? ""
                            }
                        }
                    }
                }
            }
        }
    }

    // The PIN pad's list of admins, on the theme's ground with its hints, for the screenshots.
    Component {
        id: padComponent
        Rectangle {
            id: screen
            property real u: 1
            property alias pad: pinPad
            anchors.fill: parent
            color: Theme.background
            HintBar {
                x: screen.width * Theme.safeArea
                y: screen.height * (1 - Theme.safeArea) - height
                z: 1
                u: screen.u
                hints: pinPad.modalHints
            }
            PinPad { id: pinPad; anchors.fill: parent; u: screen.u }
        }
    }

    SignalSpy { id: joined; target: Input; signalName: "joinFinished" }
    SignalSpy { id: guests; target: Profiles; signalName: "guestCreated" }

    TestCase {
        id: tc
        property Shell shell: null
        name: "PersonDisc"
        when: windowShown

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            DeviceSettings.language = "en"
            DeviceSettings.theme = "dreamglass"
            Profiles.resetMockForTests("seeded")
            tryVerify(() => Profiles.profiles.length === 3 && Profiles.profiles.every(p => p.avatar === ""))
        }
        function cleanupTestCase() {
            DeviceSettings.language = "en"
            DeviceSettings.theme = "dreamglass"
            Profiles.resetMockForTests("seeded")
        }

        function pictureOf(id) { return Profiles.avatars.find(a => a.id === id).picture }
        function part(disc, name) { return findChild(disc, name) }

        function test_a_picture_fills_the_disc() {
            const disc = createTemporaryObject(discComponent, host, { picture: pictureOf("fox") })
            const picture = part(disc, "personPicture")
            tryCompare(picture, "status", Image.Ready)
            verify(picture.visible && picture.asynchronous)
            compare([picture.x, picture.y, picture.width, picture.height], [0, 0, 200, 200])
            verify(picture.sourceSize.width >= 200 && picture.sourceSize.width < 512, "decoded at the drawn size: " + picture.sourceSize.width)
            verify(!part(disc, "personInitial").visible && !part(disc, "personGlyph").visible)
        }

        // The same picture at the same size is in Qt's pixmap cache: it is there when the disc is, with no
        // letter or bare colour first, so a picker or a tray that opens again does not flicker.
        function test_a_second_disc_shows_the_picture_at_once() {
            const first = createTemporaryObject(discComponent, host, { picture: pictureOf("dog"), width: 130 })
            tryCompare(part(first, "personPicture"), "status", Image.Ready)
            const second = createTemporaryObject(discComponent, host, { picture: pictureOf("dog"), width: 130 })
            compare(part(second, "personPicture").status, Image.Ready)
        }

        // Whether the middle of the disc, which is inside the circle at every size, shows more than its colour.
        function showsAPicture(disc) {
            const image = grabImage(disc)
            for (let x = 3; x <= 7; ++x)
                for (let y = 3; y <= 7; ++y)
                    if (!Qt.colorEqual(image.pixel(Math.round(image.width * x / 10), Math.round(image.height * y / 10)), disc.fill))
                        return true
            return false
        }

        // Sizes no other test uses, so the new picture is not in the cache yet.
        function test_another_persons_picture_is_never_shown() {
            const disc = createTemporaryObject(discComponent, host, { picture: pictureOf("fox"), width: 212 })
            const picture = part(disc, "personPicture")
            tryCompare(picture, "status", Image.Ready)
            verify(showsAPicture(disc))
            disc.fill = "#3a5bd9"
            disc.name = "Sam"
            disc.picture = pictureOf("whale")
            compare(picture.status, Image.Loading)
            verify(!showsAPicture(disc), "the colour alone: no letter, no old picture")
            compare(picture.status, Image.Loading)
            tryCompare(picture, "status", Image.Ready)
        }

        function test_the_same_picture_stays_while_it_is_decoded_at_another_size() {
            const disc = createTemporaryObject(discComponent, host, { picture: pictureOf("fox"), width: 214 })
            const picture = part(disc, "personPicture")
            tryCompare(picture, "status", Image.Ready)
            disc.width = 302
            compare(picture.status, Image.Loading)
            verify(showsAPicture(disc), "the old picture is still there")
            compare(picture.status, Image.Loading)
            tryCompare(picture, "status", Image.Ready)
        }

        // No name yet (Add profile, RUY-2360): the person glyph on the person's own colour, not an empty disc and not the guest.
        function test_no_name_and_no_picture_draw_the_glyph() {
            const disc = createTemporaryObject(discComponent, host, { name: "" })
            const glyph = part(disc, "personGlyph")
            for (const name of ["", "  "]) {
                disc.name = name
                verify(glyph.visible && !part(disc, "personInitial").visible)
                verify(Qt.colorEqual(disc.color, "#c8372b"))
                verify(!Qt.colorEqual(disc.color, Theme.guestGrey))
            }
            disc.name = " Ada"
            verify(!glyph.visible && part(disc, "personInitial").visible)
            compare(part(disc, "personInitial").text, "A")
        }

        function test_no_picture_and_a_broken_one_draw_the_letter() {
            const disc = createTemporaryObject(discComponent, host)
            const letter = part(disc, "personInitial")
            verify(letter.visible)
            compare(letter.text, "A")
            compare(letter.font.pixelSize, 96)
            ignoreWarning(/Cannot open/)
            disc.picture = Qt.resolvedUrl("no-such-picture.png")
            tryCompare(part(disc, "personPicture"), "status", Image.Error)
            verify(letter.visible, "the letter, not an empty disc")
            verify(!part(disc, "personPicture").visible)
            disc.picture = pictureOf("cat")
            tryCompare(part(disc, "personPicture"), "status", Image.Ready)
            verify(!letter.visible && part(disc, "personPicture").visible)
            disc.picture = ""
            tryCompare(letter, "visible", true)
            compare(part(disc, "personPicture").status, Image.Null, "the old picture is gone")
        }

        function test_a_guest_is_the_grey_person_on_every_theme_data() {
            return ["dreamglass", "midnight", "aurora", "ember", "daylight"].map(t => ({ tag: t }))
        }
        function test_a_guest_is_the_grey_person_on_every_theme(data) {
            DeviceSettings.theme = data.tag
            tryCompare(Theme, "mix", 1, 3000)
            const disc = createTemporaryObject(discComponent, host, { guest: true, picture: pictureOf("fox") })
            verify(Qt.colorEqual(disc.color, "#5a6478"))
            const glyph = part(disc, "personGlyph")
            verify(glyph.visible)
            compare(glyph.name, "person")
            compare(glyph.size, 120)
            verify(Qt.colorEqual(glyph.color, "#f2f4f8"))
            verify(!part(disc, "personInitial").visible && !part(disc, "personPicture").visible)
            compare(String(part(disc, "personPicture").source), "")
        }

        function test_the_lists_of_colours_and_avatars() {
            compare(Profiles.colors.length, 10)
            compare([Profiles.colors[0].id, Profiles.colors[0].value].join(), "red,#c8372b")
            compare(Profiles.avatars.length, 33)
            compare([Profiles.avatars[0].id, Profiles.avatars[0].name].join(), "fox,Fox")
            const bound = createTemporaryObject(boundName, host)
            DeviceSettings.language = "tr"
            tryCompare(bound, "name", "Tilki", 2000, "a binding follows the language")
            for (const avatar of Profiles.avatars) {
                const disc = createTemporaryObject(discComponent, host, { picture: avatar.picture, width: 48 })
                tryCompare(part(disc, "personPicture"), "status", Image.Ready, 5000, avatar.id + ": " + avatar.picture)
            }
        }

        function test_a_record_has_the_picture_of_a_known_avatar_only() {
            const record = () => Profiles.profiles.find(p => p.id === "p2")
            compare(record().picture, "")
            Profiles.mockSetAvatar("p2", "robot")
            tryVerify(() => record().avatar === "robot")
            compare(record().picture, pictureOf("robot"))
            verify(record().picture.endsWith("/avatars/robot.png"), record().picture)
            Profiles.mockSetAvatar("p2", "dragon")
            tryVerify(() => record().avatar === "dragon")
            compare(record().picture, "", "an avatar the shell does not know is the letter")
        }

        function test_a_row_has_the_person_at_48() {
            const row = createTemporaryObject(rowComponent, host, { u: 1 })
            const disc = findChild(row, "rowPerson")
            verify(disc !== null, "the row's disc")
            verify(disc.visible)
            compare(disc.width, Theme.statusAvatarSize)
            compare(part(disc, "personInitial").text, "A")
            row.personPicture = pictureOf("bee")
            tryCompare(part(disc, "personPicture"), "status", Image.Ready)
            verify(row.labelLeft >= disc.x + disc.width, "the label is clear of the disc")
            row.personColor = "transparent"
            verify(!disc.visible)
        }

        // A save makes the service tell the whole list again: the focus stays on the same person, and the cards
        // are the same ones, so no picture is loaded again.
        function test_the_picker_keeps_the_focus_on_the_same_person() {
            const picker = createTemporaryObject(pickerComponent, host)
            picker.reset()
            const list = findChild(picker, "profileList")
            tryCompare(list, "count", 3)
            tryVerify(() => list.activeFocus)
            compare(list.currentIndex, 0, "the first card at first")
            keyClick(Qt.Key_Right)
            compare(list.currentIndex, 1)
            const card = list.currentItem
            compare(card.person.id, "p2")
            Profiles.mockSetAvatar("p2", "rocket")
            const disc = findChild(card, "profileCardDisc")
            tryCompare(part(disc, "personPicture"), "status", Image.Ready)
            compare(list.currentItem, card, "the same card")
            Profiles.mockSetName("p2", "Adele")
            tryVerify(() => card.shownName === "Adele")
            compare(list.currentIndex, 1)
            verify(list.activeFocus)
            // The one before the focused card goes: the focus stays with the person, not with the place.
            keyClick(Qt.Key_Right)
            compare(list.currentItem.person.id, "p3")
            Profiles.deleteProfile("p1", "1234", "p2")
            tryCompare(list, "count", 2)
            tryCompare(list, "currentIndex", 1)
            compare(list.currentItem.person.id, "p3")
            verify(list.activeFocus)
        }

        // Accept in the frame the list changed, before the view has laid itself out again: the card with the
        // focus is chosen, never whoever its old index names now, and nothing when that person is the one gone.
        function test_accept_right_after_the_list_changed_data() {
            return [{ tag: "another person goes", gone: "p2", signedIn: "p3" },
                    { tag: "the focused person goes", gone: "p3", signedIn: "" }]
        }
        function test_accept_right_after_the_list_changed(data) {
            Profiles.lock()
            tryCompare(Profiles, "activeProfile", "")
            const picker = createTemporaryObject(pickerComponent, host)
            picker.reset()
            const list = findChild(picker, "profileList")
            tryCompare(list, "count", 3)
            tryVerify(() => list.activeFocus)
            keyClick(Qt.Key_Right)
            keyClick(Qt.Key_Right)
            compare(list.currentItem.person.id, "p3")
            let accepted = 0
            const accept = () => { ++accepted; picker.accept({}) }
            failOnWarning(/TypeError/)
            Profiles.profilesChanged.connect(accept)
            try {
                Profiles.deleteProfile("p1", "1234", data.gone)
                tryVerify(() => accepted > 0)
            } finally {
                Profiles.profilesChanged.disconnect(accept)
            }
            tryCompare(list, "count", 2)
            tryCompare(Profiles, "activeProfile", data.signedIn)
        }

        // A focused disc with a picture is a ring on art (04 §4): the inner edge is there for the picture only.
        function test_the_focused_card_edges_its_ring_on_a_picture_only() {
            Profiles.mockSetAvatar("p1", "fox")
            tryVerify(() => Profiles.profiles[0].avatar === "fox")
            const picker = createTemporaryObject(pickerComponent, host)
            picker.reset()
            const list = findChild(picker, "profileList")
            tryCompare(list, "count", 3)
            tryVerify(() => list.activeFocus)
            const ring = () => findChild(list.currentItem, "profileCardRing")
            const edge = () => findChild(ring(), "artRingEdge")
            compare(ring().border.width, 6 * picker.u)
            verify(edge().visible, "inside the ring on the picture")
            compare(edge().border.width, (3 + Theme.focusRingEdgeWidth) * picker.u)
            verify(Qt.colorEqual(edge().border.color, Theme.focusRingEdge))
            keyClick(Qt.Key_Right)                                  // Ada has no picture
            compare(ring().border.width, 6 * picker.u)
            verify(!edge().visible, "a letter needs none")
        }

        // What keeps an empty disc out of the screenshots (Discs.js).
        function test_the_shots_name_a_disc_without_its_picture() {
            const disc = createTemporaryObject(discComponent, host, { picture: pictureOf("fox"), width: 216 })
            compare(Discs.missing(disc, []).join(), "Ada, 216 px, fox.png, status " + Image.Loading)
            Discs.settle(tc, disc, "the test")
            compare(Discs.missing(disc, []).length, 0)
            ignoreWarning(/Cannot open/)
            disc.picture = Qt.resolvedUrl("no-such-picture.png")
            tryCompare(part(disc, "personPicture"), "status", Image.Error)
            compare(Discs.missing(disc, []).join(), "Ada, 216 px, no-such-picture.png, status " + Image.Error)
            disc.visible = false
            compare(Discs.missing(disc, []).length, 0, "a disc that is not shown is not waited for")
        }

        function test_zz_screenshots() {
            if (!shotsDir)
                skip("set RUYA_SHOTS_DIR to save screenshots")
            const sizes = [[1280, 720, "720"], [1920, 1080, "1080"]]
            const window = [host.width, host.height]
            for (const theme of ["dreamglass", "midnight", "aurora", "ember", "daylight"]) {
                DeviceSettings.theme = theme
                tryCompare(Theme, "mix", 1, 3000)
                for (const [w, h, tag] of sizes) {
                    host.width = w
                    host.height = h
                    const gallery = createTemporaryObject(galleryComponent, host, { u: h / 1080 })
                    wait(500)
                    Discs.settle(tc, gallery, "person-disc-" + theme + "-" + tag)
                    grabImage(gallery).save(shotsDir + "/person-disc-" + theme + "-" + tag + ".png")
                    gallery.destroy()
                    wait(50)
                }
            }
            DeviceSettings.theme = "dreamglass"
            tryCompare(Theme, "mix", 1, 3000)
            screens(sizes)
            heldChips(sizes)
            host.width = window[0]
            host.height = window[1]
        }

        function shoot(name) {
            wait(600)
            Discs.settle(tc, tc.shell, "person-" + name)
            grabImage(tc.shell).save(shotsDir + "/person-" + name + ".png")
        }

        // The list of admins: one with a picture, one with the letter.
        function adminList(tag, u) {
            Profiles.createProfile("p1", "1234", { name: "Grace", role: "admin" }, "5678")
            tryVerify(() => Profiles.profiles.some(p => p.name === "Grace"))
            Profiles.lock()                             // an admin who is signed in approves without the list
            tryCompare(Profiles, "activeProfile", "")
            const screen = createTemporaryObject(padComponent, host, { u: u })
            screen.pad.approve()
            tryVerify(() => findChild(screen, "pinAdmins").visible)
            wait(600)
            Discs.settle(tc, screen, "person-admins-" + tag)
            grabImage(screen).save(shotsDir + "/person-admins-" + tag + ".png")
            screen.destroy()
            wait(50)
        }

        // "Who's playing?": the Guest card without and with the focus, and the confirm step.
        function whosPlaying(tag) {
            const prompt = findChild(tc.shell, "whosPlaying")
            const pad = Input.devices.find(d => d.id !== Input.players[0].device_id).id
            Input.mockPadButton(pad, "south")
            tryVerify(() => prompt.shown && prompt.pad === pad, 2000)
            const cards = findChild(tc.shell, "whosPlayingCards")
            tryVerify(() => cards.activeFocus)
            shoot("whos-guest-unfocused-" + tag)
            keyClick(Qt.Key_Return)
            tryVerify(() => findChild(tc.shell, "whosPlayingJoin").activeFocus, 2000)
            shoot("whos-confirm-" + tag)
            keyClick(Qt.Key_Escape)
            tryVerify(() => cards.activeFocus, 2000)
            for (let i = 0; i < 10 && cards.currentIndex < cards.count - 1; i++)
                keyClick(Qt.Key_Right)
            compare(cards.currentIndex, cards.count - 1, "on the Guest card")
            // At 200 % the row is wider than the screen: it glides to the card before the picture is taken.
            const card = cards.currentItem
            tryVerify(() => card.x + card.width - cards.contentX <= cards.width + 1, 6000)
            shoot("whos-guest-focused-" + tag)
            keyClick(Qt.Key_Escape)
            tryVerify(() => !prompt.shown, 2000)
        }

        // Three seats held at once (a picture, a letter, a guest), over Home and over the Hub, on every theme.
        function heldChips(sizes) {
            for (const [w, h, size] of sizes) {
                init()
                Input.mockResetDevices()
                Profiles.mockSetAvatar("p1", "fox")
                Profiles.mockSetAvatar("p2", "rocket")
                host.width = w
                host.height = h
                Profiles.lock()
                tc.shell = createTemporaryObject(shellComponent, host)
                tc.shell.forceActiveFocus()
                tryVerify(() => findChild(tc.shell, "profileList").activeFocus, 2000)
                tryVerify(() => Input.devices.length >= 3, 2000)
                const pads = Input.devices.map(d => d.id)
                Input.mockPadButton(pads[0], "dpad_left")
                Profiles.switchTo("p1", "1234")
                tryCompare(Profiles, "activeProfile", "p1")
                tryVerify(() => Input.players.length === 1 && Input.players[0].device_id === pads[0], 2000)
                guests.clear()
                Profiles.createGuest()
                tryCompare(guests, "count", 1)
                Input.mockAddDevice({ id: "usb-2dc8-3106-0a1b2c3d4e5f", family: "generic" })
                const seats = [[pads[1], "p2"], [pads[2], "p3"], ["usb-2dc8-3106-0a1b2c3d4e5f", guests.signalArguments[0][1]]]
                joined.clear()
                for (const [pad, profile] of seats)
                    Input.joinPlayer(pad, profile)
                tryCompare(joined, "count", 3)
                Input.mockSeatHoldMs(60000)
                for (const [pad] of seats)
                    Input.mockRemoveDevice(pad)
                tryVerify(() => Input.players.filter(p => p.held).length === 3, 2000, JSON.stringify(Input.players))
                for (const theme of ["dreamglass", "midnight", "aurora", "ember", "daylight"]) {
                    DeviceSettings.theme = theme
                    tryCompare(Theme, "mix", 1, 3000)
                    shoot("held-" + theme + "-" + size + "-home")
                    keyClick(Qt.Key_HomePage)
                    tryVerify(() => findChild(tc.shell, "systemActions").activeFocus, 2000)
                    shoot("held-" + theme + "-" + size + "-hub")
                    keyClick(Qt.Key_Escape)
                    tryVerify(() => findChild(tc.shell, "homePlay").activeFocus, 2000)
                }
                tc.shell.destroy()
                wait(50)
            }
            DeviceSettings.theme = "dreamglass"
        }

        // The picker, the rows of Settings, "Who's playing?", the chips over the Hub and the PIN pad's admin list,
        // with pictures, a letter and a guest.
        function screens(sizes) {
            for (const lang of ["en", "tr"]) {
                for (const [w, h, size] of sizes) {
                    for (const scale of [100, 200]) {
                        const tag = lang + "-" + size + "-" + scale
                        init()
                        Input.mockResetDevices()
                        DeviceSettings.language = lang
                        Display.setUiScale(scale)
                        tryCompare(Theme, "uiScale", scale / 100)
                        Profiles.mockSetAvatar("p1", "fox")
                        Profiles.mockSetAvatar("p2", "rocket")
                        host.width = w
                        host.height = h
                        Profiles.lock()
                        tc.shell = createTemporaryObject(shellComponent, host)
                        tc.shell.forceActiveFocus()
                        tryVerify(() => findChild(tc.shell, "profileList").activeFocus, 2000)
                        shoot("picker-" + tag)
                        // Signed in with a pad in use, so that "Who's playing?" below asks another one.
                        tryVerify(() => Input.devices.length >= 2, 2000)
                        Input.mockPadButton(Input.devices[0].id, "dpad_left")
                        Profiles.switchTo("p1", "1234")
                        tryCompare(Profiles, "activeProfile", "p1")
                        tryVerify(() => findChild(tc.shell, "homePlay").activeFocus, 2000)
                        SettingsNav.openPane(tc, "myprofile")
                        shoot("my-profile-" + tag)
                        tc.shell.openPage("settings", { category: "profiles" })
                        shoot("profiles-" + tag)
                        whosPlaying(tag)
                        tryVerify(() => Input.devices.length >= 2 && Input.players.length === 1, 2000)
                        joined.clear()
                        Input.joinPlayer(Input.devices.find(d => d.id !== Input.players[0].device_id).id, "p2")
                        tryCompare(joined, "count", 1)
                        guests.clear()
                        Profiles.createGuest()
                        tryCompare(guests, "count", 1)
                        Input.mockAddDevice({ id: "usb-2dc8-3106-0a1b2c3d4e5f", family: "generic" })
                        Input.joinPlayer("usb-2dc8-3106-0a1b2c3d4e5f", guests.signalArguments[0][1])
                        tryCompare(joined, "count", 2)
                        keyClick(Qt.Key_HomePage)
                        tryVerify(() => findChild(tc.shell, "systemActions").activeFocus, 2000)
                        shoot("hub-" + tag)
                        tc.shell.destroy()
                        wait(50)
                        adminList(tag, h / 1080 * scale / 100)
                    }
                }
            }
            Display.setUiScale(100)
            tryCompare(Theme, "uiScale", 1)
        }
    }
}
