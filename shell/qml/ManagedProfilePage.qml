pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// Settings -> Manage profiles -> a profile (RUY-715, 02 §1.2): what an admin can do with one other
// profile. Opened with params { id } (the profile's id) from ManageProfilesPane. Rows only: the profile's
// role and PIN state as a fact (the title is the name), then Edit profile (focus first; it opens EditProfilePage)
// and "Delete <name>". The deletion goes through the flow of ProfilePaneBase (delete confirmation, PIN pad); its modals
// sit on the overlay under the "managedProfile" names. A delete closes the page (ManageProfilesPane then puts the
// focus on the next row). The page also closes when the profile is gone for any other reason, or when the signed-in
// profile is no longer an admin (PersonPage). Your own profile is never opened here (its row says it is under My
// profile); the last admin is not offered Delete. Back (or Left) closes the page.
PersonPage {
    id: page

    allowed: body.isAdmin
    Component.onCompleted: Qt.callLater(page.focusFirstAction)
    // Edit profile is the first row to hold the focus (the pane's own start is the fact row above it, which
    // can still be reached with Up). Only the page's own focus item moves unless the pane is active.
    function focusFirstAction() {
        const first = editRow.visible ? editRow : deleteRow
        if (body.activeFocus)
            first.forceActiveFocus()
        else
            first.focus = true
    }

    title: last.name
    hints: body.hints

    readonly property bool other: profile !== undefined && profileId !== Profiles.activeProfile
    readonly property int adminCount: Profiles.profiles.filter(p => p.role === "admin").length
    // The same rules as before the page: another profile, an admin signed in, and never the last admin.
    readonly property bool canEdit: other && body.isAdmin
    // The service's rule. For an admin viewing another admin it is never true today (that makes two admins),
    // so it is a guard, not a visible state.
    readonly property bool isLastAdmin: profile !== undefined && profile.role === "admin" && adminCount <= 1
    readonly property bool canDelete: other && body.isAdmin && !isLastAdmin

    ProfilePaneBase {
        id: body
        objectName: "managedProfileBody"
        namePrefix: "managedProfile"
        anchors { left: parent.left; top: parent.top; bottom: parent.bottom }
        width: Math.min(parent.width, 760 * page.u)
        u: page.u
        overlay: page.overlay
        focus: true
        fallbackRow: editRow
        onExitRequested: page.backRequested()

        Connections {
            target: body.manageFlow
            function onFinished(id, status, attemptsLeft, retryAfterSecs) {
                if (status === "ok") {
                    // No id: the person is in no list any more, and the toast shows how they looked.
                    Notifications.showNamed(NamedToasts.profileDeleted, body.manageFlow.targetName, "success", "", "", "",
                                            { person: { tint: page.last.tint, picture: page.last.picture } })
                } else {
                    Sfx.back()
                    body.report(body.describe(status, attemptsLeft, retryAfterSecs), true)
                    body.restoreFocus()
                }
            }
        }

        // Who it is: the person's disc, the role and whether a PIN is set (the title is the name). Read-only.
        SettingRow {
            id: whoRow
            objectName: "rowManagedWho"
            kind: "info"
            u: page.u
            personName: page.last.name ?? ""
            personColor: page.last.tint ?? "transparent"
            personPicture: page.last.picture ?? ""
            label: body.roleText(page.last.role)
            value: page.last.hasPin ? qsTr("PIN set") : qsTr("No PIN")
        }
        SettingRow {
            id: editRow
            objectName: "rowManagedEdit"
            kind: "page"
            u: page.u
            visible: page.canEdit
            label: qsTr("Edit profile")
            onActivated: {
                body.report("", false)
                page.openRequested("editProfile", { id: page.profileId })
            }
        }
        SettingRow {
            id: deleteRow
            objectName: "rowDelete"
            kind: "action"
            u: page.u
            visible: page.canDelete
            label: qsTr("Delete %1").arg(page.last.name)
            onActivated: body.startDelete(page.profileId, page.last.name)
        }

        Text {
            objectName: "managedProfileMessage"
            width: parent ? parent.width : 0
            visible: body.message.length > 0
            textFormat: Text.PlainText
            text: body.message
            color: body.messageIsError ? Theme.errorText : Theme.toastSuccess
            font.pixelSize: Theme.typeBody * page.u
            wrapMode: Text.Wrap
        }
    }
}
