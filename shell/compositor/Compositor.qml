import QtQuick
import QtWayland.Compositor
import QtWayland.Compositor.XdgShell
import RuyaShell

// ruya-shell as the Wayland compositor (ADR-002 option A, T-130). The output's window is the
// ordinary Main window, so the shell is the same as on the Windows host; every xdg toplevel
// becomes a fullscreen ShellSurfaceItem handed to Shell.addApp, which puts it in the app layer
// (above home and pages, below toasts, modals and the Guide overlay) and gives it the focus.
// KeyRouter (src/input) takes the Guide keys before the focused surface item forwards a key to
// its client; every other key reaches the client.
//
// Linux only: the module RuyaCompositor is built when RUYA_COMPOSITOR is on (the image build);
// the Windows Qt kit has no QtWaylandCompositor. The shell's own clients (VM test clients)
// connect to $XDG_RUNTIME_DIR/ruya-0; a profile's apps to /run/ruya-wayland/ruya-<id>, a socket
// only that profile's Unix user can open (ProfileSockets, ADR-023, T-164). Each client is mapped
// to a profile by its peer uid (AppGate.verdict): the signed-in profile's clients and the shell's
// own are accepted, every other client is closed before it can show anything.
WaylandCompositor {
    id: compositor
    socketName: "ruya-0"

    // Set by main.cpp, as for Main.
    required property string version
    property bool windowed: false

    // One socket per profile, made when the profile list is known and kept in step with it.
    ProfileSockets {
        id: profileSockets
        compositor: compositor
        directory: AppGate.socketDir
    }
    // The profile users ("ruya-<id>"): one list for the sockets and the ui.json folders.
    function profileUsers() {
        return Profiles.profiles.map(p => AppGate.unixUser(p.id)).filter(u => u !== "")
    }
    function syncSockets() {
        profileSockets.sync(profileUsers())
    }

    // The kit's settings for each profile's apps, /run/ruya-ui/<user>/ui.json (ADR-015 A2.3, RUY-1782);
    // the binding follows Profiles.profiles as the sockets do.
    // Its directory is the default, RuyaKit::UiJson::Directory (/run/ruya-ui).
    KitUiWriter {
        users: compositor.profileUsers()
    }
    Connections {
        target: Profiles
        function onProfilesChanged() { compositor.syncSockets() }
    }

    // Whose client this is, decided again for every surface and window.
    function verdictOf(client) {
        const active = Profiles.activeProfile
        const activeUid = active !== "" ? AppGate.uidOf(AppGate.unixUser(active)) : -1
        return AppGate.verdict(client ? client.userId : -1, AppGate.shellUid, active, activeUid)
    }
    // Closed on the next turn of the event loop: never inside the client's own request.
    function refuse(client, verdict, what) {
        console.info("ruya-compositor: refused", what, "of uid", client ? client.userId : -1,
                     "pid", client ? client.processId : -1, "(" + verdict.reason + ")")
        Qt.callLater(() => { if (client) client.close() })
    }
    onSurfaceCreated: surface => {
        const verdict = verdictOf(surface.client)
        if (!verdict.accepted)
            refuse(surface.client, verdict, "surface")
    }

    WaylandOutput {
        id: output
        sizeFollowsWindow: true
        window: Main {
            id: win
            version: compositor.version
            windowed: compositor.windowed
        }
    }

    Component.onCompleted: {
        console.info("ruya-compositor: up, socket", socketName)
        syncSockets()
    }

    // The client went away: dropping the item makes the shell take the screen and the focus back
    // (Shell's guard on each app item). Connected from here, not as a handler inside the delegate:
    // there it ran with a dead context in the T-123 spike and the last frame stayed on screen.
    //
    // One call is one surface (one toplevel item), not one client: a Proton game opens and closes
    // several windows (launcher, splash, the game). The line says `surface gone` while the client
    // still has others and `app gone` for its last one; `surfaceCount` is the live items per pid.
    property var surfaceCount: ({})
    function surfaceAdded(item) {
        surfaceCount[item.pid] = (surfaceCount[item.pid] || 0) + 1
    }
    function appClosed(item) {
        const left = (surfaceCount[item.pid] || 1) - 1
        if (left > 0)
            surfaceCount[item.pid] = left
        else
            delete surfaceCount[item.pid]
        console.info("ruya-compositor:", left > 0 ? "surface gone" : "app gone", item.objectName,
                     "title", item.toplevel ? item.toplevel.title : "", "pid", item.pid,
                     "others", left)
        item.destroy()
    }

    // The FPS and frame time of the app in front (T-451, Performance): the meter counts the front
    // app surface's commits and this window's presented frames, and is connected to them only
    // while a Performance view is open.
    Binding {
        target: Performance
        property: "frameWindow"
        value: win
    }
    // With RUYA_FRAME_PACER=1 a frame starts just before the vblank while an app is in front (ADR-075, RUY-2559).
    FramePacer {
        window: win
        appInFront: win.shell.appInFront
        clock: DrmVblankClock {}
    }
    function frontChanged(item) {
        if (item.inFront)
            Performance.frameSource = item.surface
        else if (Performance.frameSource === item.surface)
            Performance.frameSource = null
    }

    Component {
        id: surfaceComponent
        ShellSurfaceItem {
            id: appSurface
            property XdgToplevel toplevel: null
            // The client's process id from its Wayland credentials (T-459): the shell asks
            // Session1.InstanceOfPid which running app the window belongs to, since the app id a
            // window gives itself is not always its Flatpak id ("python3.12" for a pygame game).
            property int pid: 0
            // The app the shell shows in front (Shell.focusedApp while an app is open, also under
            // the quick menu): the one the Performance meter counts.
            readonly property bool inFront: win.shell.appOpen && win.shell.focusedApp === appSurface
            onInFrontChanged: compositor.frontChanged(appSurface)
            // The application id the window gives itself: usually its Flatpak id, but only a fallback
            // for the shell, which goes by the instance of `pid` first (T-147, T-459).
            readonly property string appId: toplevel ? toplevel.appId : ""
            objectName: "app:" + (toplevel ? toplevel.appId : "")
            onActiveFocusChanged: console.info("ruya-compositor: app focus", objectName, activeFocus)
        }
    }

    // Where the keys go while an app is open (the overlay's list, or the app), for the VM log.
    Connections {
        target: win
        function onActiveFocusItemChanged() {
            if (win.shell.appOpen && win.activeFocusItem)
                console.info("ruya-compositor: focus", win.activeFocusItem.objectName)
        }
    }

    // Apps that ask for the screen to stay on (video players, games): each inhibitor is a reason
    // the idle clock does not count down (T-202; the shell's debug row lists them, the log has +/-).
    // It counts only while its surface's app is the front app (RUY-561): Shell.heldInhibitors decides.
    IdleInhibitManager {
        onInhibitorAdded: (id, surface) => win.shell.addInhibitor(id, surface)
        onInhibitorRemoved: id => win.shell.removeInhibitor(id)
    }

    // RUY-494: a console shows apps fullscreen without title bars, so server-side means none drawn. Offering the
    // global keeps xwayland-satellite from drawing its own 25 px bar (a growing shm pool that trips libwayland).
    XdgDecorationManagerV1 {
        preferredMode: XdgToplevel.ServerSideDecoration
    }

    XdgShell {
        onToplevelCreated: (toplevel, xdgSurface) => {
            const client = xdgSurface.surface.client
            const verdict = compositor.verdictOf(client)
            if (!verdict.accepted) {
                compositor.refuse(client, verdict, "window")
                return
            }
            // Parented to the shell so it is never garbage-collected; addApp moves it into the app layer.
            const item = surfaceComponent.createObject(win.shell, { shellSurface: xdgSurface, toplevel: toplevel,
                                                                        pid: client.processId })
            compositor.surfaceAdded(item)
            item.surfaceDestroyed.connect(() => compositor.appClosed(item))
            toplevel.sendFullscreen(Qt.size(win.width, win.height))
            // The app is shown only to its profile ("" = the shell's own: to whoever is signed in).
            win.shell.addApp(item, verdict.profile)
            console.info("ruya-compositor: app", toplevel.appId, toplevel.title, "uid", client.userId,
                         "pid", client.processId,
                         "profile", verdict.profile !== "" ? verdict.profile : "(shell)")
        }
    }
}
