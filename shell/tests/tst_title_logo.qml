import QtQuick
import QtTest
import RuyaShell

// A logo in the place of a title's name (04 §5.4, RUY-2348), in both places that have one: Home's hero (HeroBlock) and the
// game page's header (GameHeader). Every test holds the load open (`artServer`, "/held/...") and looks at the states between:
// loading, there, failed, slow, and another title meanwhile. In the shell: tst_playlibrary and tst_game_page_screen.
Item {
    id: host
    width: 1920
    height: 1080

    Component {
        id: heroComponent
        HeroBlock {
            readonly property Item nameItem: findName("heroTitle")
            readonly property real wordsEnd: drawn.width
            readonly property real buttonsY: buttonsTop
            width: 960
            primaryText: "Play"
            secondaryText: "Details"
            function findName(name) { return tc.findChild(this, name) }
        }
    }
    Component {
        id: headerComponent
        GameHeader {
            readonly property Item nameItem: titleLabel
            readonly property real wordsEnd: textRight
            readonly property real buttonsY: textTop
            width: 1728
            topEdge: 78
            shadeTop: 950
            itemId: "org.example.Lantern"
            actions: [{ key: "play", text: "Play", primary: true }, { key: "update", text: "Update" }]
        }
    }

    TestCase {
        id: tc
        name: "TitleLogo"
        when: windowShown

        readonly property var places: [{ tag: "Home's hero", make: heroComponent }, { tag: "the game page's header", make: headerComponent }]
        property int count: 0

        function init() { failOnWarning(/Binding loop/) }

        // Its own path for every logo: a picture that was loaded before is there at once.
        function heldPath() { return "/held/" + (++tc.count) + ".png" }
        function make(data, props) {
            const place = createTemporaryObject(data.make, host, props)
            verify(place)
            return place
        }
        // The item, `title` with the logo of `path`, while that loads.
        function makeLoading(data, title, path) {
            const place = make(data, { title: title, logo: artServer.url(path) })
            tryVerify(() => artServer.hits(path) === 1)
            return place
        }
        function change(place, title, logo) {
            place.title = title
            place.logo = logo
        }

        // What is drawn: "name", "logo" or "nothing"; never both. A screen reader has the title in every state, from one item.
        function drawn(place) {
            const name = place.nameItem.visible
            compare(place.nameItem.text, place.title)
            compare(place.logoImage.visible, !name, "one of the two is there for a screen reader")
            compare(place.logoImage.Accessible.name, place.title)
            return name ? "name" : place.logoImage.status === Image.Ready ? "logo" : "nothing"
        }

        function test_nothing_is_drawn_while_the_logo_loads_data() { return places }
        function test_nothing_is_drawn_while_the_logo_loads(data) {
            const path = heldPath()
            const place = makeLoading(data, "Star Hopper", path)
            compare(drawn(place), "nothing")
            const before = [place.height, place.buttonsY]
            const end = place.wordsEnd
            artServer.release(path)
            tryCompare(place, "logoShown", true)
            compare(drawn(place), "logo")
            compare([place.height, place.buttonsY], before, "nothing moves when it arrives")
            verify(place.wordsEnd <= end, "and nothing beside it has to give way")
        }

        // The name's place while it is not known how wide the logo is: what the widest one takes, so that a menu, the shade and
        // the tab bar's cover leave it free at once.
        function test_a_loading_logo_keeps_its_room_data() { return places }
        function test_a_loading_logo_keeps_its_room(data) {
            const path = heldPath()
            const place = makeLoading(data, "A name that is much wider than any logo", path)
            compare(place.logoImage.drawnWidth, 4 * place.logoImage.height)
            artServer.release(path)
            tryCompare(place, "logoShown", true)
            fuzzyCompare(place.logoImage.drawnWidth, 3 * place.logoImage.height, 1, "then its own width")
        }

        function test_the_name_is_there_at_once_without_a_logo_data() { return places }
        function test_the_name_is_there_at_once_without_a_logo(data) {
            const place = make(data, { title: "Tin Harbor" })
            compare(drawn(place), "name")
            compare(place.logoImage.drawnWidth, place.nameItem.contentWidth)
        }

        function test_the_name_is_there_when_the_logo_cannot_load_data() { return places }
        function test_the_name_is_there_when_the_logo_cannot_load(data) {
            const path = heldPath()
            const place = makeLoading(data, "Star Hopper", path)
            compare(drawn(place), "nothing")
            artServer.release(path, false)
            tryVerify(() => place.logoImage.status === Image.Error)
            compare(drawn(place), "name")
            compare(place.logoImage.late, false, "at once, not after the wait")
        }

        function test_the_name_is_there_when_the_logo_has_no_valid_address_data() { return places }
        function test_the_name_is_there_when_the_logo_has_no_valid_address(data) {
            const place = make(data, { title: "Star Hopper", logo: "http://[" })
            compare(place.logoImage.status, Image.Null)
            compare(drawn(place), "name")
            compare(place.logoImage.drawnWidth, place.nameItem.contentWidth)
        }

        // Reduced motion changes nothing: it is a wait, no motion.
        function test_a_slow_logo_lets_the_name_in_and_then_takes_its_place_data() {
            return places.concat(places.map(p => ({ tag: p.tag + ", reduced motion", make: p.make, reduced: true })))
        }
        function test_a_slow_logo_lets_the_name_in_and_then_takes_its_place(data) {
            DeviceSettings.reducedMotion = data.reduced === true
            const path = heldPath()
            const place = makeLoading(data, "Star Hopper", path)
            compare(drawn(place), "nothing")
            tryVerify(() => drawn(place) === "name", 5000)
            compare(place.logoImage.status, Image.Loading)
            compare(place.logoImage.drawnWidth, place.nameItem.contentWidth)
            artServer.release(path)
            tryCompare(place, "logoShown", true)
            compare(drawn(place), "logo")
        }

        // ---- another title ----

        function test_another_title_never_has_the_old_logo_or_name_data() {
            const rows = []
            for (const place of places) {
                for (const from of ["there", "loading", "slow", "failed", "no logo"])
                    rows.push({ tag: place.tag + ", from " + from, make: place.make, from: from })
            }
            return rows
        }
        function test_another_title_never_has_the_old_logo_or_name(data) {
            const first = heldPath()
            const second = heldPath()
            const place = data.from === "no logo" ? make(data, { title: "Star Hopper" }) : makeLoading(data, "Star Hopper", first)
            if (data.from === "there" || data.from === "failed") {
                artServer.release(first, data.from === "there")
                tryVerify(() => drawn(place) === (data.from === "there" ? "logo" : "name"))
            } else if (data.from === "slow") {
                tryVerify(() => drawn(place) === "name", 5000)
            }
            change(place, "Quiet Quest", artServer.url(second))
            compare(drawn(place), "nothing", "the new title's logo loads")
            compare(place.logoImage.drawnWidth, 4 * place.logoImage.height, "and has its room, not the old one's")
            artServer.release(first)        // the old one's late answer is not drawn
            tryVerify(() => artServer.hits(second) === 1)
            verify(drawn(place) !== "logo")
            tryVerify(() => drawn(place) === "name", 5000, "it has a wait of its own")
            artServer.release(second)
            tryVerify(() => drawn(place) === "logo")
            change(place, "Tin Harbor", "")
            compare(drawn(place), "name", "a title without a logo has its name at once")
        }

        // A wait that began for the title before does not end the new one's.
        function test_each_title_waits_its_own_time_data() { return places }
        function test_each_title_waits_its_own_time(data) {
            const place = makeLoading(data, "Star Hopper", heldPath())
            wait(place.logoImage.nameWaitMs * 0.6)
            change(place, "Quiet Quest", artServer.url(heldPath()))
            const start = Date.now()
            tryVerify(() => drawn(place) === "name", 5000)
            verify(Date.now() - start >= place.logoImage.nameWaitMs * 0.9, "after " + (Date.now() - start) + " ms")
        }

        function cleanup() { DeviceSettings.reducedMotion = false }
    }
}
