import QtQuick
import RuyaKit

// Label plus a switch. Only Accept toggles it; Left/Right are left to the pane.
// `checked` is changed by the control itself; toggled() reports a change made by the user.
SettingControl {
    id: row

    property bool checked: false
    // From the row's right end to the switch: more in a row with something of its own after it (HomePane's Move chip).
    property real trackInset: Theme.spaceL * u
    // False: the switch gives its room to the label for now (a narrow row that is being moved).
    property bool trackShown: true

    signal toggled(bool checked)

    Accessible.role: Accessible.CheckBox
    Accessible.checkable: true
    Accessible.checked: checked

    hintKind: "toggle"
    trailingWidth: (trackShown ? track.width + Theme.spaceS * u : 0) + trackInset - Theme.spaceL * u       // a long label (an app's name) ends before the switch

    // The outline carries the state in both positions (RUY-512): `text` on the row is 3.6:1 or better on every
    // theme (04 §7), where the old glass track was 1.0 to 1.3:1. Off: empty; on: `primaryFill`, the knob `onPrimary`.
    Rectangle {
        id: track
        objectName: "switchTrack"
        visible: row.trackShown
        anchors { right: parent.right; rightMargin: row.trackInset; verticalCenter: parent.verticalCenter }
        width: 96 * row.u           // token-ok: switch track, 04 §5 Setting row kinds
        height: 48 * row.u          // token-ok: switch track
        radius: height / 2
        opacity: row.dimmed ? Theme.disabledOpacity : 1
        color: row.checked ? Theme.primaryFill : Qt.alpha(Theme.primaryFill, 0)
        border.width: 3 * row.u     // token-ok: switch outline
        border.color: Theme.text
        Behavior on color { ColorAnimation { duration: Theme.focusMs } }

        Rectangle {
            objectName: "switchKnob"
            width: 32 * row.u       // token-ok: switch knob
            height: width
            radius: width / 2
            y: (parent.height - height) / 2
            x: row.checked ? parent.width - width - 8 * row.u : 8 * row.u     // token-ok: knob inset
            color: row.checked ? Theme.onPrimary : Theme.text
            Behavior on x { NumberAnimation { duration: Theme.focusMs; easing.type: Easing.OutCubic } }
            Behavior on color { ColorAnimation { duration: Theme.focusMs } }
        }
    }

    function toggle() {
        checked = !checked
        Sfx.toggled(checked)          // the cue says which way the switch went
        toggled(checked)
    }
    // Once per press: a held key flips the switch once, not back and forth (ControlState.once, RUY-1592).
    Keys.onReturnPressed: event => ControlState.once(event, row.toggle)
    Keys.onEnterPressed: event => ControlState.once(event, row.toggle)
}
