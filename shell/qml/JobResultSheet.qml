pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// What a finished move or check did, over the page that is open (02 §1.12, 04 §5.18, RUY-2331): the import sheet's result view with
// what every page needs around it. Settings > Storage and the notifications page have one each, in their modal layer (`parent`).
//
//   open(job)   shows the job with this id (JobResult), built on the first opening
//   owner       gets the focus when the sheet closes and what had it before can't take it
//
// The files it names are for the profile that opened it: it goes when another one is there, or none.
Loader {
    id: host

    property real u: 1
    property Item owner: null
    property string job: ""
    property Item returnTo: null
    readonly property ImportSheet sheet: item as ImportSheet

    width: parent ? parent.width : 0
    height: parent ? parent.height : 0
    active: false

    function open(id) {
        active = true
        job = id
        if (!sheet.shown)
            returnTo = Window.activeFocusItem
        sheet.shown = true
        sheet.present()
    }
    function closed() {
        if (!sheet.shown)
            return
        sheet.shown = false
        const back = returnTo
        returnTo = null
        if (back && back.visible && back.enabled)
            back.forceActiveFocus()
        else
            owner.forceActiveFocus()
    }

    sourceComponent: Component {
        ImportSheet {
            objectName: "jobResultSheet"
            u: host.u
            request: ({ request: "job-result", seq: 1, app: "", profile: Profiles.activeProfile, local: true, result: host.job })
            onEnded: host.closed()
        }
    }
    Connections {
        target: Profiles
        enabled: host.sheet !== null && host.sheet.shown
        function onActiveProfileChanged() {
            const had = host.sheet.activeFocus
            host.returnTo = null
            host.sheet.shown = false
            host.sheet.leave("", "")
            if (had && Profiles.activeProfile !== "")       // signed out: the shell shows the picker
                host.owner.forceActiveFocus()
        }
    }
}
