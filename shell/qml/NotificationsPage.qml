import QtQuick
import RuyaShell

// The bell's section (RUY-1136, RUY-2138, 04 §5.5 "Notifications page"): the last key of the section nav opens the notification
// centre as a page (NotificationCentreView, the items and the rows of the Hub's tab) with the focused item's cover beside it. Up
// from the top goes to the nav, LB/RB step the section, Back goes Home as from any section. A picked action or an app to open
// goes to the Shell (`actionRequested`, `appRequested`), and so does an item's Options menu (`surfaceOptions`). The Shell opens the
// result of a move or a check over the page (`showResult`); opened with `params.item` the focus is on that item.
Page {
    id: page

    shadeOnBand: true

    signal actionRequested(var item, string action)
    signal appRequested(var item)       // Open, on an item whose app is all it has

    function showResult(job) {
        resultSheet.open(job)
    }

    title: qsTr("Notifications")
    // Like every section page: the section switch after the centre's own (RUY-1159).
    hints: centre.hints.concat([{ actions: ["tabPrev", "tabNext"], text: qsTr("Sections") }])
    surfaceOptions: centre.surfaceOptions

    // The Downloads page's numbers (04 §5.5), so that both pages stand the same: the cover is 2:3 and as high as the whole
    // download rows (140, 16 apart) that fit, and is there only where the place is wide enough. Where fewer than two rows fit
    // under the title, the title goes and the list starts `spaceS` under the top bar.
    readonly property real rowStep: 156 * u                                     // token-ok: 04 §5.5 (Download row)
    readonly property real place: Math.max(0, width - 2 * marginX)
    readonly property bool coverOn: place >= 1700 * u                           // token-ok: 04 §5.5
    readonly property real coverHeight: Math.max(1, Math.floor((content.height + Theme.spaceS * u) / rowStep)) * rowStep - Theme.spaceS * u
    readonly property real coverWidth: Math.round(coverHeight * 2 / 3)
    readonly property bool titleGone: content.height > 0 && content.height < 2 * rowStep - Theme.spaceS * u
    headOpacity: titleGone ? 0 : 1

    Item {
        id: content
        anchors.fill: parent

        NotificationCentreView {
            id: centre
            objectName: "centreView"
            focus: true
            anchors { fill: parent; topMargin: page.titleGone ? Theme.spaceS * page.u - page.headRoom : 0
                      rightMargin: page.coverOn ? page.coverWidth + 2 * Theme.spaceL * page.u
                                                : Math.max(0, page.place - 1200 * page.u) } // token-ok: a full page's list width, 04 §5.5
            u: page.u
            // Shown while it is the page on top and no app covers it: items that arrive then are new and seen.
            active: page.enabled
            placeWidth: page.place
            optionsOpenFor: page.optionsOpenFor
            onActionRequested: (item, action) => page.actionRequested(item, action)
            onOpenRequested: item => page.appRequested(item)
            onOptionsRequested: (id, anchor) => page.optionsRequested("notification", id, anchor, "listRow")
        }

        SideCover {
            objectName: "notificationsCover"
            visible: page.coverOn
            anchors { right: parent.right; top: parent.top }
            width: page.coverWidth
            height: page.coverHeight
            u: page.u
            face: centre.currentRow && page.coverOn ? centre.currentRow.face : null
        }
    }

    JobResultSheet {
        id: resultSheet
        parent: page.overlay
        u: page.u
        owner: centre
    }

    Component.onCompleted: centre.begin(page.params.item ?? "")
}
