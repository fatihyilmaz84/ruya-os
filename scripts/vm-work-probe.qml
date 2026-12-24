// Run by vm-session-check.sh services-lost as ruya-shell (`ruya-shell --load`, offscreen): what the shell says runs, from its
// own singletons with their D-Bus backends, a line for every change. RUY-2118.
import QtQuick
import RuyaShell

QtObject {
    readonly property string state: "mock=" + Session.mock
        + " session=" + (Session.known ? "known" : "unknown") + " update=" + (Update.known ? "known" : "unknown")
        + " jobs=" + (RunningWork.jobsKnown ? "known" : "unknown")
        + " apps=" + RunningWork.apps.map(r => r.appId).join(",") + " count=" + RunningWork.jobs.length
        + " restart=" + (RunningWork.asks("restart") ? "asks" : "acts") + " sleep=" + (RunningWork.asks("suspend") ? "asks" : "acts")
    onStateChanged: console.warn("work-probe: " + state)
    Component.onCompleted: console.warn("work-probe: " + state)
}
