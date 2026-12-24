pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// The large cover beside a list (04 §5.5 "Downloads page", "Notifications page"): what the focused row is about. The owner sets
// `face`, null for nothing:
//
//   { key, itemId, title, art, game }     an item of the Library, by the rule of every cover card (`CoverArt`)
//   { key, glyph, accent }                anything else: a plate in `Theme.tileAccent(accent)` with the glyph large
//
// A face with another `key` cross-fades in over `focusMs`. Decoration: no focus, not read out (the row says it).
Item {
    id: cover

    property real u: 1
    property var face: null

    // Two layers: the one in front shows `face`, the other one what it takes over from.
    property var faces: [null, null]
    property int front: 0

    onFaceChanged: show()
    Component.onCompleted: show()

    function show() {
        if (!face)
            return              // both fade out with what they show
        if (faces[front] !== null && faces[front].key !== face.key)
            front = 1 - front
        faces = front === 0 ? [face, faces[1]] : [faces[0], face]
    }

    Accessible.ignored: true

    Repeater {
        model: 2
        delegate: Item {
            id: layer
            required property int index
            readonly property var face: cover.faces[index]
            readonly property bool plate: face !== null && face.glyph !== undefined

            objectName: "sideCover_" + index
            anchors.fill: parent
            visible: opacity > 0
            opacity: cover.face !== null && cover.front === index ? 1 : 0
            Behavior on opacity { NumberAnimation { duration: Theme.focusMs } }

            AppArt {
                objectName: "sideCoverArt"
                anchors.fill: parent
                visible: layer.face !== null && !layer.plate
                u: cover.u
                appId: layer.face?.itemId ?? ""
                appName: layer.face?.title ?? ""
                picture: visible ? CoverArt.pictureOf(layer.face.art, layer.face.game) : ""
                icon: visible ? layer.face.art?.icon ?? "" : ""
                iconShare: CoverArt.iconShare
                cropKeep: 0
                decodeSize: CoverArt.decodeSize(width, height, Screen.devicePixelRatio)
            }
            Rectangle {
                id: ground
                objectName: "sideCoverPlate"
                readonly property color accent: Theme.tileAccent(layer.face?.accent ?? "settings")
                anchors.fill: parent
                visible: layer.plate
                radius: Theme.radiusM * cover.u
                gradient: Gradient {
                    GradientStop { position: 0.0; color: Qt.darker(ground.accent, 1.1) }
                    GradientStop { position: 1.0; color: Qt.darker(ground.accent, 2.2) }
                }
                Icon {
                    objectName: "sideCoverGlyph"
                    anchors.centerIn: parent
                    u: cover.u
                    size: 160               // token-ok: component-local, 04 §5.5
                    name: layer.plate ? layer.face.glyph : ""
                    color: Theme.inkLight   // the middle of the plate is dark enough on every theme
                }
            }
        }
    }
}
