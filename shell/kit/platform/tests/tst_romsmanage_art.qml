import QtQuick
import QtTest
import RuyaKit
import RuyaPlatform

// The box art of the manager door as an app draws it (RUY-1800, ADR-048 A33.8): CoverCards with
// RomsManage.artUrl() on the mock door. The loader's rules are tst_boxart's.
TestCase {
    id: root
    name: "RomsManageArt"
    width: 1200
    height: 600
    visible: true
    when: windowShown

    readonly property string alpha: "a1000000000000000000000000000001"
    // Another one for each test: Qt Quick keeps the pictures of a URL for a while itself.
    property string token
    property int runs: 0
    readonly property string beta: "b2000000000000000000000000000002"

    Component {
        id: card
        CoverCard {
            property string entryId
            property string token
            title: "Alpha Quest"
            picture: RomsManage.artUrl(entryId, token)
        }
    }

    ListModel { id: rows }
    Component {
        id: grid
        GridView {
            width: 1200
            height: 600
            cellWidth: 200
            cellHeight: 300
            model: rows
            delegate: CoverCard {
                required property string entryId
                width: 180
                title: entryId
                picture: RomsManage.artUrl(entryId, root.token)
            }
        }
    }

    function init() {
        token = "t" + ++runs
        RomsManage.mockReset()
        RomsManage.mockPut([{ id: alpha, art: root.token }, { id: beta, art: root.token }])
        RomsManage.deleteArtwork()   // empties the kit's cache, whatever a test before left there
        tryCompare(deleted, "count", 1)
        RomsManage.mockPut([{ id: alpha, art: root.token }, { id: beta, art: root.token }])
    }
    function cleanup() {
        deleted.clear()
        tryVerify(() => RomsManage.mockArtState().files === 0, 2000, "every file is closed")
    }

    SignalSpy {
        id: deleted
        target: RomsManage
        signalName: "deleteArtworkFinished"
    }

    function calls() {
        return RomsManage.mockArtState().calls
    }
    function image(item) {
        return findChild(item, "artImage")
    }

    function test_art_url() {
        verify(RomsManage.artUrl(alpha, "t1").length > 0)
        verify(RomsManage.artUrl(alpha, "t1") !== RomsManage.artUrl(alpha, "t2"))
        for (const [id, token] of [["", "t1"], [alpha, ""], [alpha.toUpperCase(), "t1"], [alpha + "0", "t1"], [alpha, "../x"], [alpha, "T1"],
                                   [alpha, "12345678901234567"]])
            compare(RomsManage.artUrl(id, token), "", id + " " + token)
    }

    // The tint and the initial until the cover is there; it is decoded no larger than the card draws it.
    function test_a_card_shows_its_cover() {
        RomsManage.mockHold("OpenArt", true)
        const c = createTemporaryObject(card, root, { entryId: alpha, token: root.token, width: 100 })
        tryVerify(() => calls().length === 1)
        compare(calls()[0], [alpha])
        verify(findChild(c, "artMonogram").visible, "the initial while it loads")
        RomsManage.mockHold("OpenArt", false)
        tryCompare(image(c), "status", Image.Ready)
        verify(!findChild(c, "artMonogram").visible)
        verify(image(c).implicitWidth < 200, "a 200 px file on a 100 px card")
    }

    // The glow's colours come from the same bytes, without another call.
    function test_the_glow_reads_the_cover() {
        const source = RomsManage.artUrl(beta, root.token)
        const c = createTemporaryObject(card, root, { entryId: beta, token: root.token })
        tryCompare(image(c), "status", Image.Ready)
        ArtPalette.colorsOf(source)
        tryVerify(() => ArtPalette.colorsOf(source).color !== undefined, 5000, "sampled")
        compare(calls().length, 1)
    }

    function test_a_second_card_makes_no_call() {
        const a = createTemporaryObject(card, root, { entryId: alpha, token: root.token })
        tryCompare(image(a), "status", Image.Ready)
        const b = createTemporaryObject(card, root, { entryId: alpha, token: root.token, width: 90 })
        tryCompare(image(b), "status", Image.Ready)
        compare(calls().length, 1)
    }

    function test_no_cover_keeps_the_initial_data() {
        return [{ tag: "left-out", log: "" }, { tag: "broken", log: "it is no png picture" }, { tag: "huge", log: "it is 1025 x 8 pixels, over 1024" }]
    }
    function test_no_cover_keeps_the_initial(data) {
        RomsManage.mockArt(alpha, data.tag)
        if (data.log)
            ignoreWarning("ruya-platform-binding: the box art of " + alpha + ": " + data.log)
        const c = createTemporaryObject(card, root, { entryId: alpha, token: root.token })
        tryCompare(image(c), "status", Image.Error)
        verify(findChild(c, "artMonogram").visible)
    }

    // A page opened anew lists its entry again: a cover that could not be had then comes.
    function test_a_page_opened_anew_asks_again() {
        RomsManage.mockArt(alpha, "left-out")
        const c = createTemporaryObject(card, root, { entryId: alpha, token: root.token })
        tryCompare(image(c), "status", Image.Error)
        RomsManage.mockArt(alpha, "")
        RomsManage.listEntries({ ids: [alpha] }, 0, 1)
        const again = createTemporaryObject(card, root, { entryId: alpha, token: root.token, width: 90 })
        tryCompare(image(again), "status", Image.Ready)
    }

    // The same card does too, once its page has read its list again (an Image never loads one URL twice); a card whose
    // cover is there keeps its URL, and nothing asks before the read.
    function test_a_list_read_again_in_place_asks_again_data() {
        return [{ tag: "the list", read: () => RomsManage.listEntries({}, 0, 500) },
                { tag: "the entry", read: () => RomsManage.listEntries({ ids: [alpha] }, 0, 1) }]
    }
    function test_a_list_read_again_in_place_asks_again(data) {
        RomsManage.mockArt(alpha, "left-out")
        const c = createTemporaryObject(card, root, { entryId: alpha, token: root.token })
        const other = createTemporaryObject(card, root, { entryId: beta, token: root.token })
        tryCompare(image(c), "status", Image.Error)
        tryCompare(image(other), "status", Image.Ready)
        const before = [c.picture, other.picture]
        const asked = calls().length
        compare(RomsManage.artUrl(alpha, root.token), before[0], "nothing was read yet")
        RomsManage.mockArt(alpha, "")
        data.read()
        tryVerify(() => RomsManage.artUrl(alpha, root.token) !== before[0])
        compare(RomsManage.artUrl(beta, root.token), before[1], "a cover that is there keeps its URL")
        c.picture = RomsManage.artUrl(alpha, root.token)
        tryCompare(image(c), "status", Image.Ready)
        compare(calls().length, asked + 1)
        compare(calls()[asked], [alpha])
    }

    // A cover of another shape fills the card.
    function test_a_cover_of_any_shape() {
        RomsManage.mockArt(alpha, "300x200")
        const c = createTemporaryObject(card, root, { entryId: alpha, token: root.token })
        tryCompare(image(c), "status", Image.Ready)
        compare(Math.round(100 * image(c).implicitWidth / image(c).implicitHeight), 150)
    }

    function test_delete_artwork_drops_the_covers() {
        const c = createTemporaryObject(card, root, { entryId: alpha, token: root.token })
        tryCompare(image(c), "status", Image.Ready)
        deleted.clear()
        RomsManage.deleteArtwork()
        tryCompare(deleted, "count", 1)
        c.token = ""
        tryVerify(() => findChild(c, "artMonogram").visible)
        const again = createTemporaryObject(card, root, { entryId: alpha, token: root.token, width: 90 })
        tryCompare(image(again), "status", Image.Error)
        compare(calls().length, 2, "it is not in memory any more: the door was asked")
    }

    // 500 games: only the cards that are there ask, and a fast scroll leaves the app's other calls their share. No number
    // here depends on how fast the cards come (RUY-2183): the first answer is held until all of them have asked.
    function test_a_grid_of_500_asks_for_what_is_there() {
        const records = []
        for (let i = 0; i < 500; ++i) {
            const id = i.toString(16).padStart(32, "0")
            records.push({ id: id, art: root.token })
            rows.append({ entryId: id })
        }
        RomsManage.mockPut(records)
        RomsManage.mockHold("OpenArt", true)
        const start = Date.now()
        const g = createTemporaryObject(grid, root)
        const cards = 24   // two rows on screen, two in the view's cacheBuffer
        tryVerify(() => RomsManage.mockArtState().waiting === cards, 20000)
        RomsManage.mockHold("OpenArt", false)
        tryVerify(() => {
            for (let i = 0; i < cards; ++i) {
                const c = g.itemAtIndex(i)
                if (c === null || image(c).status !== Image.Ready)
                    return false
            }
            return true
        }, 20000)
        const first = calls()[0].length
        compare(calls().length, 1 + Math.ceil((cards - first) / 16), "calls of " + calls().map(ids => ids.length))
        const asked = calls().reduce((all, ids) => all.concat(ids), [])
        compare(asked.length, cards, "no cover is asked for twice")
        compare(new Set(asked).size, cards)
        for (let i = 0; i < 20; ++i) {
            g.contentY += 600
            wait(20)
        }
        const last = g.indexAt(10, g.contentY + 10)
        tryVerify(() => { const c = g.itemAtIndex(last); return c !== null && image(c).status === Image.Ready }, 20000)
        // Five of the burst's ten calls, then the door's two a second.
        const most = 5 + Math.ceil((Date.now() - start) / 500)
        verify(calls().length <= most, calls().length + " calls, at most " + most)
        verify(calls().every(ids => ids.length <= 16))
        rows.clear()
    }
}
