import QtQuick
import RuyaKit

Item {
    id: card

    required property int index
    required property var person   // {kind?, name, tint, picture, hasPin}
    property real u: 1
    property int playerSlot: 0
    // The tight card of "Who's playing?" at large text (04 §5.21, RUY-2506): a smaller disc, the name smaller under it,
    // the owner giving the height. `discSize` is in design units.
    property bool tight: false
    property real discSize: Theme.avatarSize

    // The Guest card of "Who's playing?" (RUY-631): `person.kind === "guest"`, the grey person (04 §5.19).
    readonly property bool isGuest: (person.kind ?? "") === "guest"
    // The name shown. The Guest card's is translated here, not stored in the model, so a language change
    // never replaces the model (which would reset the list's current index, RUY-664).
    readonly property string shownName: isGuest ? qsTr("Guest") : person.name
    readonly property bool focused: ListView.isCurrentItem && ListView.view.activeFocus

    Accessible.role: Accessible.ListItem
    Accessible.name: person.hasPin ? qsTr("%1, PIN protected").arg(shownName) : shownName
    Accessible.selected: focused

    width: (tight ? Math.max(Theme.avatarSize, discSize + Theme.spaceS + Theme.spaceXxs) : Theme.cardProfileWidth) * u
    height: Theme.cardProfileHeight * u
    scale: focused ? Theme.focusScale : 1.0
    Behavior on scale { NumberAnimation { duration: Theme.focusMs; easing.type: Easing.Bezier; easing.bezierCurve: Theme.easeGlide } }

    PersonDisc {
        id: avatar
        objectName: "profileCardDisc"
        anchors.horizontalCenter: parent.horizontalCenter
        width: card.discSize * card.u
        name: card.shownName
        fill: card.isGuest ? "transparent" : card.person.tint
        picture: card.person.picture ?? ""
        guest: card.isGuest
    }

    // The focus ring; on a picture it has the inner edge of a ring on art (04 §4).
    ArtRing {
        objectName: "profileCardRing"
        anchors.fill: avatar
        radius: avatar.radius
        u: card.u
        ringWidth: 6 // token-ok: the focus ring of the profile card, 04 §5
        shown: card.focused
        edge: !avatar.guest && avatar.picture.toString() !== ""
    }

    // A name from outside: one line, no wider than the card, cut with an ellipsis (the full name is in
    // the accessible name above, T-312).
    Text {
        id: cardName
        objectName: "profileCardName"
        anchors { horizontalCenter: parent.horizontalCenter; top: avatar.bottom; topMargin: (card.tight ? Theme.spaceXs : Theme.spaceM) * card.u }
        // Tight: a line box of its own, and 16 u narrower than the card, so the focus scale stays in the safe area.
        width: card.width - (card.tight ? Theme.spaceS * card.u : 0)
        lineHeight: card.tight ? Math.round(Theme.typeBody * Theme.lineFactor) * card.u : 1
        lineHeightMode: card.tight ? Text.FixedHeight : Text.ProportionalHeight
        horizontalAlignment: Text.AlignHCenter
        elide: Text.ElideRight
        textFormat: Text.PlainText
        text: card.shownName
        color: Theme.text
        font.pixelSize: (card.tight ? Theme.typeBody : Theme.typeHeadline) * card.u
        font.weight: card.focused ? Theme.weightDemiBold : Theme.weightRegular   // de-emphasis by weight, not by a dimmer colour
    }

    // "Who's playing?" (RUY-122, 04 proposal 4): the seat of a profile that plays now, `spaceXs` under
    // its name. 0 (the picker): none.
    Badge {
        objectName: "profileCardPlayer"
        visible: card.playerSlot > 0
        anchors { horizontalCenter: parent.horizontalCenter; top: cardName.bottom; topMargin: (card.tight ? Theme.spaceXxs : Theme.spaceXs) * card.u }
        u: card.u
        text: qsTr("Player %1").arg(card.playerSlot)
    }

    Badge {
        visible: card.person.hasPin
        anchors { right: avatar.right; rightMargin: card.tight ? -Theme.spaceM * card.u : 0; bottom: avatar.bottom }
        u: card.u
        text: qsTr("PIN")
    }
}
