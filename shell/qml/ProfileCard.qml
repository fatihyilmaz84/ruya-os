import QtQuick
import RuyaKit

Item {
    id: card

    required property int index
    required property var modelData
    property real u: 1
    property int playerSlot: 0

    // The Guest card of "Who's playing?" (RUY-631): `modelData.kind === "guest"`, a plain glass circle.
    readonly property bool isGuest: (modelData.kind ?? "") === "guest"
    // The name shown. The Guest card's is translated here, not stored in the model, so a language change
    // never replaces the model (which would reset the list's current index, RUY-664).
    readonly property string shownName: isGuest ? qsTr("Guest") : modelData.name
    readonly property bool focused: ListView.isCurrentItem && ListView.view.activeFocus

    Accessible.role: Accessible.ListItem
    Accessible.name: modelData.hasPin ? qsTr("%1, PIN protected").arg(shownName) : shownName
    Accessible.selected: focused

    width: Theme.cardProfileWidth * u
    height: Theme.cardProfileHeight * u
    scale: focused ? Theme.focusScale : 1.0
    Behavior on scale { NumberAnimation { duration: Theme.focusMs; easing.type: Easing.Bezier; easing.bezierCurve: Theme.easeGlide } }

    Rectangle {
        id: avatar
        anchors.horizontalCenter: parent.horizontalCenter
        width: Theme.avatarSize * card.u
        height: width
        radius: width / 2
        color: card.isGuest ? Theme.glass : card.modelData.avatar
        border.width: card.focused ? 6 * card.u : card.isGuest ? 1 : 0 // token-ok: 1 px hairline, 04 §5
        border.color: card.focused ? Theme.focusRing : Theme.glassBorder

        Text {
            objectName: "profileCardInitial"
            anchors.centerIn: parent
            textFormat: Text.PlainText
            text: CapsText.initial(card.shownName)
            color: Theme.text
            font.pixelSize: Theme.typeHero * card.u
            font.weight: Theme.weightLight
        }
    }

    // A name from outside: one line, no wider than the card, cut with an ellipsis (the full name is in
    // the accessible name above, T-312).
    Text {
        id: cardName
        objectName: "profileCardName"
        anchors { horizontalCenter: parent.horizontalCenter; top: avatar.bottom; topMargin: Theme.spaceM * card.u }
        width: card.width
        horizontalAlignment: Text.AlignHCenter
        elide: Text.ElideRight
        textFormat: Text.PlainText
        text: card.shownName
        color: Theme.text
        font.pixelSize: Theme.typeHeadline * card.u
        font.weight: card.focused ? Theme.weightDemiBold : Theme.weightRegular   // de-emphasis by weight, not by a dimmer colour
    }

    // "Who's playing?" (RUY-122, 04 proposal 4): the seat of a profile that plays now, `spaceXs` under
    // its name. 0 (the picker): none.
    Badge {
        objectName: "profileCardPlayer"
        visible: card.playerSlot > 0
        anchors { horizontalCenter: parent.horizontalCenter; top: cardName.bottom; topMargin: Theme.spaceXs * card.u }
        u: card.u
        text: qsTr("Player %1").arg(card.playerSlot)
    }

    Badge {
        visible: card.modelData.hasPin
        anchors { right: avatar.right; bottom: avatar.bottom }
        u: card.u
        text: qsTr("PIN")
    }
}
