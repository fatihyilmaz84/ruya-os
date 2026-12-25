import QtQuick
import RuyaShell

// The Performance tab's rows (T-452, 02 §1.6): whether the numbers show over games, and how often they change. The numbers are
// drawn over the game by PerformanceReadout (T-469), not here: the Hub freezes the game. The switch is per profile.
HubTab {
    id: tab
    title: qsTr("Performance")
    readonly property bool overlayOn: DeviceSettings.performanceOverlayProfiles[Profiles.activeProfile] === true
    rows: [
        // Only over games (RUY-1856): the row says so, and the tab is not offered over an app.
        { key: "performance:overlay", label: qsTr("Show over games"), kind: "toggle",
          value: () => tab.overlayOn ? qsTr("On") : qsTr("Off"),
          activate: () => DeviceSettings.setPerformanceOverlay(Profiles.activeProfile, !tab.overlayOn) },
        { key: "performance:interval", label: qsTr("Update every"), kind: "choice",
          choices: () => [500, 1000, 2000, 5000].map(ms => ({ id: ms, name: tab.intervalText(ms), current: ms === DeviceSettings.performanceIntervalMs })),
          value: () => tab.intervalText(DeviceSettings.performanceIntervalMs),
          select: ms => { DeviceSettings.performanceIntervalMs = ms } }
    ]
    function intervalText(ms) { return ms === 500 ? qsTr("0.5 s") : qsTr("%1 s").arg(ms / 1000) }
}
