pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// What a finished move or check did, over the page that is open (02 §1.12, 04 §5.18, RUY-2331): the import sheet's result view with
// what every page needs around it. Settings > Storage and the notifications page have one each, in their modal layer (`parent`).
//
//   open(job)   shows the job with this id (JobResult), built on the first opening
//   owner       the focus scope that gets the focus back when the sheet closes: it has kept its item
//
// The files it names are for the profile that opened it: it goes when another one is there, or none.
Loader {
    id: host

    property real u: 1
    property Item owner: null
    property string job: ""
    readonly property ImportSheet sheet: item as ImportSheet

    width: parent ? parent.width : 0
    height: parent ? parent.height : 0
    active: false

    function open(id) {
        active = true
        job = id
        sheet.shown = true
        sheet.present()
    }
    function closed() {
        if (!sheet.shown)
            return
        sheet.shown = false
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
            host.sheet.shown = false
            host.sheet.leave("", "")
            if (had && Profiles.activeProfile !== "")       // signed out: the shell shows the picker
                host.owner.forceActiveFocus()
        }
    }
}
