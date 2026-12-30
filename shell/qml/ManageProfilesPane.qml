pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// Settings -> Manage profiles (T-315, admins only): who exists, a page for each other profile with
// Edit profile / Delete (RUY-715), Add profile. Everything goes through org.ruyaos.Profiles1. Your own profile is in
// MyProfilePane.qml; the shared parts (PIN pad, delete flow, focus return) in ProfilePaneBase.qml.
//
// Accept on another profile's row (a page row) opens its page, ManagedProfilePage (profileRequested);
// Back there returns to this row. Accept on your own row opens nothing: it says it is under My profile.
// A profile deleted on its page is gone from the list: the focus goes to the row at its place.
//
// Adding: "Add profile" opens a popup, ProfileAddSheet.qml (04 §5.15).
//
// Where later work lands: a profile's role (T-211) and parental controls (T-212) are set with
// further rows on the profile's page, beside Edit profile / Delete.
ProfilePaneBase {
    id: pane

    fallbackRow: addRow

    // A new result is brought into view with the focused row.
    onMessageChanged: Qt.callLater(ensureFocusedVisible)

    // A profile row was accepted: the Settings page opens that profile's page (ManagedProfilePage).
    signal profileRequested(string id)

    // The profile whose page was opened last: kept up to date while it exists, so that when it is gone
    // (deleted on its page) the focus lands on the row now at its place.
    property string openedId: ""
    property string openedName: ""
    property int openedIndex: 0

    function openProfile(profile) {
        report("", false)
        openedId = profile.id
        openedName = profile.name
        openedIndex = Profiles.profiles.findIndex(p => p.id === profile.id)
        profileRequested(profile.id)
    }

    // A profile's row, also while Settings is covered by a page (then the rows read as hidden and disabled,
    // so focusableRows() has none).
    function rowFor(id) {
        for (let i = 0; i < rows.length; ++i) {
            if (rows[i].objectName === "profileRow_" + id)
                return rows[i]
        }
        return null
    }

    // The opened profile is gone: say so, and focus the row at its place (the one before it at the end of
    // the list, Add profile when none is left). The pane is covered by the page while this runs, or has
    // just got the focus back: only its own focus item moves while covered (T-356).
    function runPendingFocus() {
        if (openedId === "")
            return
        const list = Profiles.profiles
        const at = list.findIndex(p => p.id === openedId)
        if (at >= 0) {
            openedIndex = at
            openedName = list[at].name
            return
        }
        const next = list[Math.min(openedIndex, list.length - 1)]
        const target = (next ? rowFor(next.id) : null) ?? addRow
        report(qsTr("Profile “%1” deleted.").arg(openedName), false)
        openedId = ""
        takeFocus(target)
        ensureFocusedVisible()
    }

    Connections {
        target: Profiles
        function onProfilesChanged() {
            pane.syncRows()
            Qt.callLater(pane.runPendingFocus)
        }
    }

    // Ids only: a row keeps its focus when the list is told again (over D-Bus after every change of a profile and Add profile).
    IdModel { id: profileIds }
    function syncRows() {
        profileIds.sync(Profiles.profiles.map(p => p.id))
        reflow()
    }
    Component.onCompleted: {
        syncRows()
        const first = settingRows()[0]
        if (first)
            first.focus = true
    }

    // Built when it first opens (T-349), then kept: it holds what was typed until Settings closes.
    Loader {
        id: addSlot
        parent: pane.overlay
        width: parent ? parent.width : 0
        height: parent ? parent.height : 0
        active: false
        sourceComponent: Component {
            ProfileAddSheet {
                objectName: "profileAddSheet"
                u: pane.u
            }
        }
    }
    readonly property ProfileAddSheet addSheet: addSlot.item as ProfileAddSheet

    // The profiles that exist.
    Repeater {
        model: profileIds

        SettingRow {
            id: profileRow
            required property string itemId
            readonly property var person: Profiles.profiles.find(p => p.id === itemId) ?? ({ name: "", role: "", hasPin: false, tint: "transparent", picture: "" })
            readonly property bool own: itemId === Profiles.activeProfile
            objectName: "profileRow_" + itemId
            // Another profile opens its page; your own is under My profile (so this row opens nothing).
            kind: own ? "item" : "page"
            u: pane.u
            personName: person.name
            personColor: person.tint
            personPicture: person.picture
            label: person.name
            onActivated: {
                if (own)
                    pane.report(qsTr("Your own profile is under My profile."), false)
                else
                    pane.openProfile(person)
            }
            value: pane.roleText(person.role) + (person.hasPin ? " · " + qsTr("PIN") : "") + (own ? " · " + qsTr("You") : "")
        }
    }
    // The result of the last action sits right under the list (RUY-52).
    Text {
        objectName: "profilesMessage"
        width: parent ? parent.width : 0
        visible: pane.message.length > 0
        textFormat: Text.PlainText
        text: pane.message
        color: pane.messageIsError ? Theme.errorText : Theme.toastSuccess
        font.pixelSize: Theme.typeBody * pane.u
        wrapMode: Text.Wrap
    }

    SettingRow {
        id: addRow
        objectName: "rowAdd"
        kind: "action"
        u: pane.u
        visible: pane.isAdmin
        label: qsTr("Add profile")
        onActivated: {
            pane.report("", false)
            addSlot.active = true
            pane.addSheet.open()
        }
    }
}
