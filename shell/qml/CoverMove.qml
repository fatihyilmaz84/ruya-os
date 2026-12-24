pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// The cover that moves from a card to its place on the game page, and back (04 §5.16 "Way in", RUY-2155). One for the whole
// shell, over Home and the pages: while it flies the card's own art and the header's cover are not drawn, so there is always
// exactly one cover. It is the card's picture at the card's size, decoded already, and only moved and scaled.
//
//   blocked            nothing may fly now (an app, the splash, the Hub, a sign-out); a flight ends at once when it turns true
//   cardOf(holder, params)   the cover card that `holder`, the item with the focus, is on, when it is the card of the page with
//                      `params`; else null
//   open(card, page)   the page came in over that card; without a card or a cover on the page it just fades
//   back(card, page)   the page went, and that card has the focus again
//   finish()           ends the flight: both covers are drawn where they belong
//   flying             from the press until the cover has landed
//   opacityOf(page)    how much of the page's words, buttons and blocks shows: they come in the second half of the way
//
// `phase` is the way: 0 on the card, 1 on the page. The flight goes from where the cover is drawn now to where its goal is
// now, so a page that moves is met and a flight that turns round does not jump.
Item {
    id: mover

    property bool blocked: false

    property bool flying: false
    property bool toPage: false
    property CardBase card: null
    property Page page: null
    property real phase: 0
    property real reveal: 0
    property real from: 0               // the phase and the place this leg started at
    property var start: null
    property var place: null            // where the cover is drawn: { x, y, width, height, opacity }
    property bool setting: false        // `begin` is not through yet
    property var look: ({})             // the card as it was at the start: what is drawn
    property int flightMs: Theme.glideMs     // overridable, for tests
    readonly property alias clock: clock

    readonly property AppArt pageCover: page?.coverHeader?.cover ?? null
    // On the page, until the page's own picture, which may be a larger one, is there.
    readonly property bool held: flying && toPage && phase === 1
    // While it waits there it stays on the page's cover, wherever that goes.
    readonly property string heldAt: {
        if (!held || !pageCover)
            return ""
        const at = ItemOffset.of(pageCover, page)
        return at ? [at.x, at.y, pageCover.width, pageCover.height, pageCover.opacity, page.coverHeader.coverShown].join() : ""
    }

    function cardOf(holder, params) {
        const column = holder as HomeColumn
        const found = column ? (column.onTitle ? null : column.currentCard())
            : (holder as CoverCard) ?? (holder as GridView)?.currentItem ?? (holder as ListView)?.currentItem ?? null     // its menu leaves the focus on the card itself
        const it = found as CoverCard
        return it && it.itemId !== "" && [params.id, params.appId].includes(it.itemId) ? it : null
    }

    function open(card, page) {
        if (!card || !page.coverHeader || !page.coverHeader.coverShown || !mayFly()) {
            finish()
            return
        }
        begin(card, page, true)
    }
    function back(card, page) {
        if (!card || !page.coverHeader || !page.coverHeader.coverShown || !mayFly() || page.coverHeader.cover.opacity === 0 || !whole(card.artItem)) {
            finish()
            return
        }
        begin(card, page, false)
    }
    function mayFly() {
        return !blocked && Theme.motionScale > 0
    }

    function begin(nextCard, nextPage, forward) {
        const turns = flying && card === nextCard
        if (!turns) {
            finish()
            setting = true
            phase = forward ? 0 : 1
            reveal = phase
            const art = nextCard.artItem
            look = { itemId: nextCard.itemId, title: nextCard.title, picture: nextCard.picture, icon: nextCard.icon,
                     width: art.width, height: art.height, radius: art.radius, decodeSize: nextCard.decodeSize, u: nextCard.u }
        } else {
            clock.stop()
            setting = true
        }
        const now = turns ? place : forward ? placeOf(nextCard.artItem, nextCard.opacity) : placeOf(nextPage.coverHeader.cover, nextPage.coverHeader.cover.opacity)
        if (page !== nextPage) {
            hideGone()
            page = nextPage
            reveal = forward ? 0 : 1
        }
        card = nextCard
        toPage = forward
        from = phase
        start = now
        place = now
        card.away = true
        page.coverHeader.coverAway = true
        flying = true
        setting = false
        if (phase === (toPage ? 1 : 0))
            finish()                    // turned round before the first frame
        else
            clock.restart()
    }

    function finish() {
        if (!flying)
            return
        flying = false
        clock.stop()
        hideGone()
        if (card)
            card.away = false
        if (page?.coverHeader)
            page.coverHeader.coverAway = false
        card = null
        page = null
        start = null
        place = null
    }
    // A page that is on its way out does not show its words again.
    function hideGone() {
        if (page && !toPage)
            page.opacity = 0
    }

    function placeOf(item, opacity) {
        const r = item.mapToItem(mover, Qt.rect(0, 0, item.width, item.height))
        return { x: r.x, y: r.y, width: r.width, height: r.height, opacity: opacity }
    }
    // All of `item` is on the screen, and no view cuts it.
    function whole(item) {
        for (let view = item.parent; view; view = view.parent) {
            if (!view.clip && view !== mover.parent)
                continue
            const r = item.mapToItem(view, Qt.rect(0, 0, item.width, item.height))
            if (r.x < -1 || r.y < -1 || r.x + r.width > view.width + 1 || r.y + r.height > view.height + 1)
                return false
            if (view === mover.parent)
                return true
        }
        return false
    }

    function step() {
        if (!flying)
            return
        if (toPage ? !pageCover || !page.coverHeader.coverShown : !card) {
            finish()
            return
        }
        const goal = toPage ? placeOf(pageCover, pageCover.opacity) : placeOf(card.artItem, card.opacity)
        const share = (phase - from) / ((toPage ? 1 : 0) - from)
        const mix = key => start[key] + (goal[key] - start[key]) * share
        place = { x: mix("x"), y: mix("y"), width: mix("width"), height: mix("height"), opacity: mix("opacity") }
    }

    function opacityOf(page) {
        return flying && page === mover.page ? reveal : 1
    }

    // It has landed: on the card, or on the page with the page's own picture there to take over.
    function land() {
        if (flying && !setting && (toPage ? phase === 1 && (pageCover?.ready ?? true) : phase === 0))
            finish()
    }

    onPhaseChanged: {
        step()
        land()
    }
    onHeldAtChanged: if (held) step()
    onBlockedChanged: if (blocked) finish()
    onCardChanged: if (!card && !toPage) finish()       // it left with its row
    onPageChanged: if (!page && toPage) finish()

    Connections {
        target: mover.held ? mover.pageCover : null
        function onReadyChanged() { mover.land() }
    }
    Connections {
        target: DeviceSettings
        enabled: mover.flying
        function onThemeChanged() { mover.finish() }
        function onLanguageChanged() { mover.finish() }
        function onReducedMotionChanged() { mover.finish() }
    }

    ParallelAnimation {
        id: clock
        NumberAnimation {
            target: mover
            property: "phase"
            to: mover.toPage ? 1 : 0
            duration: mover.flightMs
            easing.type: Easing.Bezier
            easing.bezierCurve: Theme.easeGlide
        }
        SequentialAnimation {
            PauseAnimation { duration: mover.toPage ? mover.flightMs / 2 : 0 }
            NumberAnimation { target: mover; property: "reveal"; to: mover.toPage ? 1 : 0; duration: mover.flightMs / 2 }
        }
    }

    Loader {
        active: mover.flying
        x: mover.place?.x ?? 0
        y: mover.place?.y ?? 0
        opacity: mover.place?.opacity ?? 0
        transform: Scale {
            xScale: (mover.place?.width ?? 0) / Math.max(1, mover.look.width ?? 1)
            yScale: (mover.place?.height ?? 0) / Math.max(1, mover.look.height ?? 1)
        }
        sourceComponent: Item {
            objectName: "movingCover"

            GlassShadow {
                anchors.fill: art
                u: art.u
                radius: art.radius
                kind: "lift"
            }
            AppArt {
                id: art
                objectName: "movingCoverArt"
                width: mover.look.width
                height: mover.look.height
                u: mover.look.u
                radius: mover.look.radius
                appId: mover.look.itemId
                appName: mover.look.title
                picture: mover.look.picture
                icon: mover.look.icon
                iconShare: CoverArt.iconShare
                cropKeep: 0
                decodeSize: mover.look.decodeSize
            }
        }
    }
}
