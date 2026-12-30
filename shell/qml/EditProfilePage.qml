pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// Settings -> My profile, or Manage profiles -> a person -> Edit profile (02 §1.13, 04 §5.19): the avatar and colour,
// the name and the player name of one kept profile, opened with params { id }. No PIN: the signed-in person for
// themselves (not a guest role), an admin for everyone. Each change is saved when it is made (ProfileChanges); nothing
// is drawn before the record has it. A refused one leaves the old value and says why under its row, until that row's
// next change. Another person, a lost role or a deleted profile closes the page with what is open over it (PersonPage).
//
// Left stands the card with how the person looks here and in games; content narrower than 1500 has the disc before the
// title instead.
PersonPage {
    id: page

    // Whose page it is was settled when it opened: a switch closes it, and its words do not change on the way out.
    property bool own: false
    Component.onCompleted: own = profileId === Profiles.activeProfile

    allowed: {
        const role = Profiles.active.role ?? ""
        return role === "admin" || (role === "standard" && profileId === Profiles.activeProfile)
    }
    title: own ? qsTr("Edit profile") : qsTr("Edit %1").arg(last.name)
    hints: body.hints
    titleLead: cardShown ? null : titleDisc

    readonly property bool cardShown: width - 2 * marginX >= 1500 * u       // token-ok: component-local, 04 §5.19
    readonly property string playerName: last.playerName !== "" ? last.playerName : qsTr("Player %1").arg(1)

    // ---- saving ----
    property var refusals: ({})             // row -> the sentence under it

    readonly property alias changes: saver
    ProfileChanges {
        id: saver
        profileId: page.profileId
        profile: page.last
        onRefused: (row, status, values) => {
            Sfx.error()
            const sentence = ProfileStatus.describeUpdate(status, values.name)
            page.refusals = Object.assign({}, page.refusals, { [row]: sentence })
            if (row === "look" && page.look?.shown)
                page.look.refusal = sentence
        }
    }
    function change(row, values) {
        const rest = Object.assign({}, refusals)
        delete rest[row]
        refusals = rest
        changes.want(row, values)
    }

    // ---- what opens over it: the keyboard and the look sheet, each built on its first opening ----
    readonly property TextEntry entry: entrySlot.item as TextEntry
    readonly property LookSheet look: lookSlot.item as LookSheet
    property string typedRow

    function typeName() {
        typedRow = "name"
        entrySlot.active = true
        entry.open(qsTr("Name"), last.name, { maxLength: 32, layout: "text" })
    }
    function typePlayerName() {
        typedRow = "player_name"
        entrySlot.active = true
        entry.open(qsTr("Player name"), last.playerName, {
            maxLength: 16, layout: "text", allowEmpty: true,
            note: qsTr("Games see this name. Leave it empty to stay “Player 1”.")
        })
    }
    function openLook() {
        lookSlot.active = true
        look.open()
    }

    onLeaving: {
        changes.abandon()
        if (look?.shown)
            look.close()
        if (entry?.shown)
            entry.close()
    }
    onBackRequested: changes.flush()
    Connections {
        target: Profiles
        function onPersonChanged() { page.leave() }
    }

    Loader {
        id: entrySlot
        parent: page.overlay
        width: parent ? parent.width : 0
        height: parent ? parent.height : 0
        active: false
        sourceComponent: Component {
            TextEntry {
                objectName: "editProfileEntry"
                u: page.u
                onAccepted: text => page.change(page.typedRow, { [page.typedRow]: text.trim() })
            }
        }
    }
    Loader {
        id: lookSlot
        parent: page.overlay
        width: parent ? parent.width : 0
        height: parent ? parent.height : 0
        active: false
        sourceComponent: Component {
            LookSheet {
                objectName: "editProfileLook"
                u: page.u
                personName: page.last.name
                avatar: page.last.avatar
                colorId: page.last.color
                onAvatarChosen: id => page.change("look", { avatar: id })
                onColorChosen: id => page.change("look", { color: id })
            }
        }
    }

    Component {
        id: titleDisc
        PersonDisc {
            objectName: "editProfileTitleDisc"
            width: Theme.iconL * page.u
            name: page.last.name
            fill: page.last.tint
            picture: page.last.picture
        }
    }

    // ---- the card ----
    component CardText: Text {
        width: parent.width
        horizontalAlignment: Text.AlignHCenter
        elide: Text.ElideRight
        textFormat: Text.PlainText
        color: Theme.text
        font.pixelSize: Theme.typeCaption * page.u
    }

    Rectangle {
        id: card
        objectName: "editProfileCard"
        visible: page.cardShown
        width: 480 * page.u         // token-ok: component-local, 04 §5.19
        height: cardColumn.height + 2 * Theme.spaceL * page.u
        radius: Theme.radiusL * page.u
        color: Theme.blurMax > 0 ? Theme.glass : Theme.glassOpaque

        GlassLayers {
            anchors.fill: parent
            u: page.u
            radius: card.radius
            grain: false
        }
        Column {
            id: cardColumn
            x: Theme.spaceL * page.u
            y: x
            width: parent.width - 2 * x
            spacing: Theme.spaceS * page.u

            CardText { text: qsTr("On this console") }
            PersonDisc {
                objectName: "editProfileDisc"
                anchors.horizontalCenter: parent.horizontalCenter
                width: Theme.avatarSize * page.u
                name: page.last.name
                fill: page.last.tint
                picture: page.last.picture
            }
            CardText {
                objectName: "editProfileCardName"
                text: page.last.name
                font.pixelSize: Theme.typeHeadline * page.u
                font.weight: Theme.weightDemiBold
            }
            Item {
                width: parent.width
                height: Theme.spaceS * page.u
                Rectangle {
                    anchors.verticalCenter: parent.verticalCenter
                    width: parent.width
                    height: Theme.hairlineAt(page.u)
                    color: Theme.glassBorder
                }
            }
            CardText { text: qsTr("In games, if allowed") }
            // The disc and the name stand centred together, by what the name draws; the text itself has all the room there is.
            Item {
                width: parent.width
                height: smallDisc.height

                PersonDisc {
                    id: smallDisc
                    x: (parent.width - width - playerText.anchors.leftMargin - Math.ceil(playerText.contentWidth)) / 2
                    width: Theme.statusAvatarSize * page.u
                    name: page.last.name
                    fill: page.last.tint
                    picture: page.last.picture
                }
                CardText {
                    id: playerText
                    objectName: "editProfileCardPlayer"
                    anchors { left: smallDisc.right; leftMargin: Theme.spaceS * page.u; verticalCenter: parent.verticalCenter }
                    width: cardColumn.width - smallDisc.width - anchors.leftMargin
                    horizontalAlignment: Text.AlignLeft
                    text: page.playerName
                    font.pixelSize: Theme.typeBody * page.u
                }
            }
        }
    }

    // ---- the rows ----
    component RowNote: SettingNote {
        u: page.u
        leftPadding: Theme.spaceL * page.u
        textFormat: Text.PlainText
    }
    component Refusal: RowNote {
        required property string row
        objectName: "editProfileRefused_" + row
        visible: text !== ""
        text: page.refusals[row] ?? ""
        alert: true
    }

    SettingsPane {
        id: body
        objectName: "editProfileRows"
        anchors {
            left: parent.left; leftMargin: page.cardShown ? card.width + Theme.spaceXxl * page.u : 0
            right: parent.right; top: parent.top; bottom: parent.bottom
        }
        u: page.u
        focus: true
        onExitRequested: page.backRequested()

        LookRow {
            objectName: "rowEditLook"
            u: page.u
            lookName: page.last.name
            avatar: page.last.avatar
            colorId: page.last.color
            onActivated: page.openLook()
        }
        Refusal { row: "look" }
        SettingRow {
            objectName: "rowEditName"
            kind: "page"
            u: page.u
            label: qsTr("Name")
            value: page.last.name
            onActivated: page.typeName()
        }
        Refusal { row: "name" }
        SettingRow {
            objectName: "rowEditPlayerName"
            kind: "page"
            u: page.u
            label: qsTr("Player name")
            value: page.last.playerName !== "" ? page.last.playerName : qsTr("Not set")
            onActivated: page.typePlayerName()
        }
        Refusal { row: "player_name" }
        RowNote {
            objectName: "editProfileLine"
            text: qsTr("The name stays on this console. Games see the player name.")
        }
    }
}
