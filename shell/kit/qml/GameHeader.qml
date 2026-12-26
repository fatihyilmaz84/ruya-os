pragma ComponentBehavior: Bound
import QtQuick
import RuyaKit

// Game header (04 §5.16, RUY-2152): the first screen of a game page. The item's 2:3 cover at the left, and beside it, growing
// upwards from the buttons on the cover's bottom edge: status lines, the owner's own items, the summary, the facts line, the
// title and the badges. It draws no background and no artwork: `PageArtwork` goes behind the page and follows `textRight`,
// `textTop` and `coverBottom`.
//
// It is the first block of a page's `GlideColumn` whose view starts at the top of the screen, so its own coordinates are
// the screen's (from the page's left edge) while the column is at rest. The page says where things may stand:
//
//   topEdge     required: nothing rises above this y: the safe area's top + 24 u
//   spareTop    room above `topEdge` (the gap under a top bar) that the words may use when nothing else can give way: "Room".
//               0, as a rule: nothing uses it, and the status line never goes
//   shadeTop    required: the y where the hint shade starts; the cover ends far enough above it for the first block to show
//   coverLeast  the height the cover keeps where there is no room for it and the first block's content (design px, 300): smaller
//               on a page whose focus starts in that block
//   leastStep   the step "Room" starts at (0): a page that needs the room under the header lets that much go anyway. It may follow
//               `coverShown`, not `textTop`
//   width       to be set, the page's content width: whether the cover has room beside the text follows from it
//   overlay     a rectangle of the page that lies over the header now (a tab bar that has the focus), in the header's
//               coordinates; empty for none. While it would lie over the title or the badges, those two fade out over
//               `glideMs`; nothing moves
//
//   logo      a picture of the title (a .play app's), drawn in the title's place; the title stays its accessible name.
//             While it loads the place is empty and keeps its height; the title is drawn when the logo cannot load, and
//             after half a second until it has (TitleLogo). Drawn as it is: a dark logo, or a very tall one (it is made
//             to fit the title's height), is hard to see
//   itemId, title, art, game   the item, as `CoverCard` takes it: `CoverArt.pictureOf` picks the cover, else the icon, else
//             the id's tint and the title's first letter. A picture is an absolute path or a full URL. `game`
//             true lets a game's wide picture stand in for a missing cover
//   badges    [{ text, kind, name, shown, properName }]: the item's states, in order, the red ones (`kind` "error") first;
//             `kind` and `properName` as Badge's, `name` its objectName, `shown` false hides it and keeps its item. Room is made for three short ones, not more
//   facts     the parts of the facts line, joined with " · "; an empty one is left out with its dot
//   summary   up to two lines, "" for none
//   actions   [{ key, text, primary, dimmed, name, icon }]: the buttons, on one line; every action has a `key` of its own.
//             There is room for three with a label and one with an icon, not more. The primary ones (`PrimaryButton`) come
//             first, then the others (`SecondaryButton`), each group in its order. A secondary action with an `icon` (a glyph
//             name) is the icon-only button (04 §5.6 "Gear button"; its `text` is only the accessible name). `dimmed` dims
//             either and keeps its focus; Accept on it fires `actionBlocked(key)`, never `actionAccepted`: wire it and say
//             why in a status line or a toast. It plays no sound: an owner whose reason is a refusal plays Sfx.error().
//             The buttons are keyed: a new text or dimmed state keeps the button (and its focus); a primary button
//             stays while there are as many primary actions, a secondary one while its key stays.
//   status    [{ text, name, tone, bold, shown, reason, keep }]: the lines above the buttons, the latest last; the latest two show. `tone`
//             "" (`text`), "warning" (`warningText`) or "error" (`errorText`), `bold` DemiBold, `shown` false hides the line,
//             `reason` true: it says why the dimmed primary button is dimmed (`unseenReason`). `keep` true, only for the latest: it says
//             what nothing else can (there is no button to press), so "Room" never takes it (a red badge or an item of the owner beside it is not counted yet); where it has no room the buttons go lower
//             An entry of `badges` or `status` with `leaving` true fades out by `leavingOpacity`; the owner drops it at 0 (AwayFade)
//   (default) items between the summary and the status lines (a progress bar, a trust row, a note in place of the buttons):
//             they stack in a column as wide as the text (`textWidth`). They are never dropped for want of room: keep them low
//
// `cover`, `titleLabel`, `factsLabel` and `summaryLabel` are internal, for the tests.
//
//   coverBottom   the cover's and the buttons' bottom edge, and the header's height
//   coverTop      the cover's top edge; without a cover, `coverBottom`
//   coverPicture  the picture the cover draws, "" for none: what goes behind the page when there is no wide artwork
//   textRight     the right end of the widest line, the buttons too: an x of the header, so add where the page puts the header
//   textTop       the top of the highest line: a y of the screen, as all of the header's
//   textWidth     how wide a line may be
//
//   lostStatus    the entry of `status` that went for want of room ("Room", 7), else null: the page says it another way
//   unseenReason  the `reason` entry of `status` while "Room" leaves it out, else null: Accept on the dimmed button has to say it
//
//   coverAway     the cover is drawn somewhere else for the moment (the shell's CoverMove): its place stays, nothing is drawn
//   glideParts    what fades out one by one at the top of a scrolled GlideColumn
//
//   actionAccepted(key)   Accept on a button that is not dimmed
//   actionBlocked(key)    Accept on a dimmed button, primary or secondary
//   actionFocused(item)   a button took the active focus (the page scrolls to the header, picks its hints)
//   actionItems()         the buttons in focus order, for the page's focus grid
//
// The header is an Item, not a focus scope: the page owns the focus grid, and a button it gives the focus to
// (`focus = true` or forceActiveFocus()) is the page's focus item directly.
Item {
    id: header

    property real u: 1
    required property real topEdge
    property real spareTop: 0
    property real coverLeast: 300 // token-ok: component-local, 04 §5.16
    property int leastStep: 0
    required property real shadeTop
    property rect overlay

    property string itemId
    property string title
    property string logo
    property var art: null
    property bool game: false
    property var badges: []
    property var facts: []
    property string summary
    property var actions: []
    property var status: []
    property real leavingOpacity: 1

    default property alias extras: extrasSlot.data
    property bool coverAway: false
    readonly property string coverPicture: coverArt.picture
    readonly property alias cover: coverArt
    readonly property alias titleLabel: titleText
    readonly property alias factsLabel: factsText
    readonly property alias summaryLabel: summaryText
    readonly property alias logoImage: logoPicture
    readonly property var glideParts: [coverArt, lines, buttons]

    signal actionAccepted(string key)
    signal actionBlocked(string key)
    signal actionFocused(Item item)

    // ---- the cover (04 §5.16 "Cover", "Larger UI") ----

    // Up to UI size 150 % there is room under it for the first block's heading and 75 of its content; above that it keeps `coverLeast`
    // as long as the buttons stay clear of the shade. Whether it shows is decided by this size. Without it
    // the buttons stand lower where that heading (88 with the gap over it) does not fit above the shade anyway.
    readonly property real coverFoot: Math.max(shadeTop - 196 * u, Math.min(topEdge + coverLeast * u, shadeTop - 28 * u)) // token-ok: component-local, 04 §5.16
    readonly property real coverHeight: Math.min(Theme.cardCoverHeight(Theme.cardWidthCover) * u, Math.round(coverFoot) - topEdge)
    readonly property real coverWidth: Math.round(coverHeight * 2 / 3)
    readonly property bool coverShown: width - coverWidth - Theme.spaceXl * u >= 840 * u // token-ok: component-local, 04 §5.16 (the whole text column: the longest row of buttons needs it)
    readonly property real coverBottom: Math.round((coverShown || coverFoot + 88 * u <= shadeTop ? coverFoot : shadeTop - 28 * u) + keptDrop) // token-ok: component-local, 04 §5.16
    // How much lower the buttons stand for a `keep` line that has no room beside the title in one line: into the shade's clear top.
    readonly property real keptDrop: {
        const kept = status.findIndex(s => s.keep === true && s.shown !== false)
        if (coverShown || kept < 0 || actions.length === 0)
            return 0
        const needed = smallTitleLine + statusHeight([kept]) + Theme.spaceM * u + buttons.height
        return Math.max(0, needed - (shadeTop - 28 * u - topEdge + spareTop)) // token-ok: component-local, 04 §5.16
    }
    readonly property real coverTop: coverShown ? coverBottom - coverHeight : coverBottom

    readonly property real textX: coverShown ? coverWidth + Theme.spaceXl * u : 0
    readonly property real textWidth: Math.min(840 * u, width - textX) // token-ok: component-local, 04 §5.16 (the text column)

    readonly property real textTop: lines.y
    readonly property bool logoShown: logoPicture.logoShown
    readonly property real titleWidth: logoPicture.drawnWidth
    readonly property real textRight: textX + Math.max(badgeRow.visible ? badgeRow.width : 0, titleWidth,
        factsText.visible ? factsText.contentWidth : 0, summaryText.visible ? summaryText.contentWidth : 0,
        extrasSlot.implicitHeight > 0 ? extrasSlot.implicitWidth : 0, actions.length > 0 ? buttons.width : 0,
        ...latest.map(i => (statusLines.itemAt(i) as LineBox)?.line.contentWidth ?? 0))

    // ---- room (04 §5.16 "Room"): what gives way when the lines would rise above `topEdge` ----

    // 1 the summary, 2 the title takes one line of its small step, 3 the facts line, 4 the older status line, 5 the badges that
    // are not red. A page with `spareTop` goes on: 6 that room is used, 7 the last status line goes (`lostStatus`).
    // A page whose lost facts matter says them in a block too.
    // Heights, not implicit heights: the first read of a Text's implicit size lays it out and announces it, inside this binding.
    readonly property int roomStep: {
        const lineRoom = (actions.length > 0 ? buttons.y - Theme.spaceM * u : coverBottom) - topEdge
        const needed = step => (badges.some(b => badgeShows(b, step)) ? badgeRow.height : 0)
            + (step >= 2 ? smallTitleLine : titleLines * titleLine)
            + (step < 3 && factsText.text !== "" ? factsBox.height : 0)
            + (step < 1 && summary !== "" ? summaryBox.height : 0)
            + extrasBox.height + statusHeight(latestLines(step))
        for (let step = leastStep; step < 5; ++step) {
            if (needed(step) <= lineRoom + 0.5)
                return step
        }
        return spareTop <= 0 || needed(5) <= lineRoom + 0.5 ? 5 : needed(5) <= lineRoom + spareTop + 0.5 ? 6 : 7
    }

    function badgeShows(entry, step) {
        return entry.shown !== false && (step < 5 || entry.kind === "error")
    }
    // The badges' order: the red ones first.
    readonly property var badgeOrder: badges.map((b, i) => i).sort((a, b) => (badges[b].kind === "error") - (badges[a].kind === "error") || a - b)

    // The status lines that show, by index: the latest two, or one, or none.
    function latestLines(step) {
        return step < 7 ? status.map((s, i) => i).filter(i => status[i].shown !== false).slice(step < 4 ? -2 : -1) : []
    }
    readonly property var lostStatus: roomStep < 7 ? null : status.filter(s => s.shown !== false).pop() ?? null
    readonly property var latest: latestLines(roomStep)
    readonly property var unseenReason: status.find((s, i) => s.reason === true && s.shown !== false && !latest.includes(i)) ?? null
    function statusHeight(indexes) {
        let sum = 0
        for (const i of indexes)
            sum += (statusLines.count > i ? statusLines.itemAt(i)?.height ?? 0 : 0) + (sum > 0 ? Theme.spaceXs * u : 0)
        return sum > 0 ? sum + Theme.spaceS * u : 0
    }

    // The title's two steps: `typeHero` on one line, or `typeDisplay` on up to two; nothing between them.
    readonly property bool heroTitle: heroMetrics.advanceWidth <= textWidth
    readonly property int titleLines: heroTitle ? 1 : smallMetrics.lineCount
    readonly property real smallTitleLine: 77 * u // token-ok: component-local, 04 §5.16 "Title" (line box)
    readonly property real titleLine: heroTitle ? 110 * u : smallTitleLine // token-ok: component-local, 04 §5.16 "Title" (line box)

    // Whether `overlay` lies over the title or a badge, by where their words stand.
    readonly property bool titleCovered: {
        if (overlay.width <= 0 || overlay.height <= 0 || overlay.x >= textX + Math.max(titleWidth, badgeRow.visible ? badgeRow.width : 0)
            || overlay.x + overlay.width <= textX)
            return false
        const top = badgeRow.visible ? lines.y : lines.y + titleBox.y
        return overlay.y < lines.y + titleBox.y + titleBox.height && overlay.y + overlay.height > top
    }
    property real titleOpacity: titleCovered ? 0 : 1
    Behavior on titleOpacity { NumberAnimation { duration: Theme.glideMs } }

    // ---- the buttons ----

    function actionItems() {
        return buttons.items()
    }

    implicitHeight: coverBottom

    GlassShadow {
        anchors.fill: coverArt
        visible: coverArt.visible
        opacity: coverArt.opacity
        u: header.u
        radius: coverArt.radius
        kind: "lift"
    }

    AppArt {
        id: coverArt
        objectName: "gameHeaderCover"
        visible: header.coverShown && !header.coverAway
        y: header.coverBottom - height
        width: header.coverWidth
        height: header.coverHeight
        radius: Theme.radiusM * header.u
        u: header.u
        appId: header.itemId
        appName: header.title
        picture: CoverArt.pictureOf(header.art, header.game)
        icon: header.art?.icon ?? ""
        iconShare: CoverArt.iconShare
        cropKeep: 0
        decodeSize: CoverArt.decodeSize(width, height, Screen.devicePixelRatio)
    }

    TextMetrics {
        id: heroMetrics
        font.family: titleText.font.family
        font.pixelSize: Theme.typeHero * header.u
        font.weight: Theme.weightBold
        font.letterSpacing: -0.02 * Theme.typeHero * header.u
        text: header.title
    }
    // Never drawn: how many lines the title takes in its small step.
    Text {
        id: smallMetrics
        visible: false
        width: header.textWidth
        textFormat: Text.PlainText
        wrapMode: Text.Wrap
        maximumLineCount: 2
        elide: Text.ElideRight
        text: header.title
        font.pixelSize: Theme.typeDisplay * header.u
        font.weight: Theme.weightBold
        font.letterSpacing: -0.02 * Theme.typeDisplay * header.u
    }

    Column {
        id: lines
        objectName: "gameHeaderLines"
        x: header.textX
        y: (header.actions.length > 0 ? buttons.y - Theme.spaceM * header.u : header.coverBottom) - height
        width: header.textWidth

        Row {
            id: badgeRow
            objectName: "gameHeaderBadges"
            opacity: header.titleOpacity
            spacing: Theme.spaceXs * header.u
            height: 36 * header.u + bottomPadding // token-ok: component-local, 04 §5 "Game header" (badge row)
            bottomPadding: Theme.spaceS * header.u
            visible: header.badges.some(b => header.badgeShows(b, header.roomStep))

            Repeater {
                model: header.badges.length
                delegate: Badge {
                    required property int index
                    readonly property var entry: header.badges[header.badgeOrder[index]] ?? ({})
                    objectName: entry.name ?? ""
                    visible: header.badgeShows(entry, header.roomStep)
                    opacity: entry.leaving === true ? header.leavingOpacity : 1
                    u: header.u
                    solid: true             // on artwork
                    text: entry.text ?? ""
                    kind: entry.kind ?? "neutral"
                    properName: entry.properName === true
                }
            }
        }

        // The box is the design's; the font's own line is a little higher, and a Text with a height would elide by it.
        Item {
            id: titleBox
            objectName: "gameHeaderTitleBox"
            opacity: header.titleOpacity
            width: parent.width
            height: titleText.oneLine ? titleText.lineHeight : header.titleLines * titleText.lineHeight

            TitleLogo {
                id: logoPicture
                objectName: "gameHeaderLogo"
                anchors.fill: parent
                u: header.u
                logo: header.logo
                title: header.title
                nameWidth: titleText.contentWidth
            }
            Text {
                id: titleText
                objectName: "gameHeaderTitle"
                visible: logoPicture.nameShown
                readonly property bool large: header.heroTitle && header.roomStep < 2
                readonly property bool oneLine: large || header.roomStep >= 2
                anchors.verticalCenter: parent.verticalCenter
                width: parent.width
                textFormat: Text.PlainText
                wrapMode: Text.Wrap
                maximumLineCount: oneLine ? 1 : 2
                elide: Text.ElideRight
                lineHeightMode: Text.FixedHeight
                lineHeight: large ? header.titleLine : header.smallTitleLine
                text: header.title
                color: Theme.text
                font.pixelSize: (large ? Theme.typeHero : Theme.typeDisplay) * header.u
                font.weight: Theme.weightBold
                font.letterSpacing: -0.02 * (large ? Theme.typeHero : Theme.typeDisplay) * header.u
            }
        }

        LineBox {
            id: factsBox
            line: factsText
            width: parent.width
            visible: factsText.text !== "" && header.roomStep < 3

            Text {
                id: factsText
                objectName: "gameHeaderFacts"
                width: parent.width
                topPadding: Theme.spaceXs * header.u
                textFormat: Text.PlainText
                elide: Text.ElideRight
                maximumLineCount: 1
                lineHeightMode: Text.FixedHeight
                lineHeight: 36 * header.u // token-ok: component-local, 04 §5.16 "Facts line" (line box)
                text: header.facts.filter(f => (f ?? "") !== "").join(" · ")
                color: Theme.text
                font.pixelSize: Theme.typeBody * header.u
            }
        }

        LineBox {
            id: summaryBox
            line: summaryText
            width: parent.width
            visible: summaryText.text !== "" && header.roomStep < 1

            Text {
                id: summaryText
                objectName: "gameHeaderSummary"
                width: parent.width
                topPadding: Theme.spaceS * header.u
                textFormat: Text.PlainText
                wrapMode: Text.Wrap
                maximumLineCount: 2
                elide: Text.ElideRight
                lineHeightMode: Text.FixedHeight
                lineHeight: 40 * header.u // token-ok: component-local, 04 §5 "Game header" (summary lines)
                text: header.summary
                color: Theme.text
                font.pixelSize: Theme.typeBody * header.u
            }
        }

        Item {
            id: extrasBox
            width: parent.width
            height: extrasSlot.implicitHeight > 0 ? extrasSlot.y + extrasSlot.implicitHeight : 0

            Column {
                id: extrasSlot
                objectName: "gameHeaderExtras"
                y: Theme.spaceM * header.u
                width: parent.width
            }
        }

        Column {
            objectName: "gameHeaderStatus"
            visible: header.latest.length > 0
            width: parent.width
            topPadding: Theme.spaceS * header.u
            spacing: Theme.spaceXs * header.u

            Repeater {
                id: statusLines
                model: header.status.length
                delegate: LineBox {
                    id: statusBox
                    required property int index
                    readonly property var entry: header.status[index] ?? ({})
                    line: statusText
                    visible: header.latest.includes(index)
                    width: header.textWidth

                    Text {
                        id: statusText
                        objectName: statusBox.entry.name ?? ""
                        opacity: statusBox.entry.leaving === true ? header.leavingOpacity : 1
                        width: parent.width
                        textFormat: Text.PlainText
                        wrapMode: Text.Wrap
                        maximumLineCount: 3
                        elide: Text.ElideRight
                        lineHeightMode: Text.FixedHeight
                        lineHeight: 30 * header.u // token-ok: component-local, 04 §5.16 "Status lines" (line box)
                        text: statusBox.entry.text ?? ""
                        color: statusBox.entry.tone === "error" ? Theme.errorText : statusBox.entry.tone === "warning" ? Theme.warningText : Theme.text
                        font.pixelSize: Theme.typeCaption * header.u
                        font.weight: statusBox.entry.bold === true ? Theme.weightDemiBold : Theme.weightRegular
                    }
                }
            }
        }
    }

    GameHeaderButtons {
        id: buttons
        objectName: "gameHeaderButtons"
        x: header.textX
        y: header.coverBottom - height
        u: header.u
        room: header.width - x
        actions: header.actions
        answers: header.unseenReason !== null
        onActionAccepted: key => header.actionAccepted(key)
        onActionBlocked: key => header.actionBlocked(key)
        onActionFocused: item => header.actionFocused(item)
    }
}
