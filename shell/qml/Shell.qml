pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// The whole console UI as one Item, so tests can host it in their own window.
// Flow: profile picker -> home shelf; Guide/Menu opens the system overlay from home.
FocusScope {
    id: root

    required property string version

    readonly property real u: height / 1080 * Theme.uiScale     // the UI size (Theme.uiScale) scales the 1080p unit
    readonly property real marginX: width * Theme.safeArea
    readonly property real marginY: height * Theme.safeArea
    readonly property bool signedIn: Profiles.activeProfile !== ""

    // Open pages, oldest first, as {key, params}; only the last one is shown. Every entry
    // keeps its own live page item (in `slots`), so a page below keeps its state.
    // Reassign, never mutate (QML change notification).
    property var pageStack: []
    readonly property string currentPage: pageStack.length > 0 ? pageStack[pageStack.length - 1].key : ""
    readonly property var currentParams: pageStack.length > 0 ? pageStack[pageStack.length - 1].params : ({})
    readonly property bool pageOpen: currentPage !== ""
    // Pages a test or a later module registers without editing this file: key -> Component.
    property var extraPages: ({})
    // Slot items of the live stack entries (same order as pageStack), and how many slot
    // items exist including those still fading out after a pop.
    property var slots: []
    property int slotCount: 0

    // The page on top, and its artwork (04 §5.16; null for a page without): it covers the console's own background once the page
    // has settled, and until a block has the focus it is raw art, on which no glass may carry text (04 §3.6).
    readonly property Page topPage: slots.length > 0 ? slots[slots.length - 1].page as Page : null
    readonly property PageArtwork pageArt: topPage?.artwork ?? null
    readonly property bool pageArtCovers: pageArt !== null && pageArt.covering && slots[slots.length - 1].settled
    readonly property bool pageArtRaw: pageArt !== null && pageArt.has && !pageArt.blockFocused
    // Something over the pages has the focus: a menu, a dialog, the Hub, an app. Not the page or the section bar beside it.
    readonly property bool focusOverPages: activeItem !== null && !hasAncestor(activeItem, pageHost) && !hasAncestor(activeItem, sectionNav)

    function openPage(key, params) {
        const component = pageComponents[key]
        if (!signedIn || !component || systemPanel.open) {
            pageProbe.cancel()
            return
        }
        if (!pageProbe.waiting || pageProbe.pendingKey !== key)
            pageProbe.begin(key)            // else openSection began it, before closing the pages
        const below = slots.length > 0 ? slots[slots.length - 1] : null
        const card = coverMove.cardOf(playersItem(), params ?? ({}))
        if (below)
            below.rememberFocus()
        else if (home.shown)
            rememberHomeFocus()
        const entry = { key: key, params: params ?? ({}) }
        const slot = pageSlot.createObject(pageHost, { key: key })
        if (!slot) {
            console.warn("ruya-shell: could not create the slot for page", key)
            pageProbe.cancel()
            return
        }
        const page = component.createObject(slot, {
            objectName: "page_" + key,
            params: entry.params,
            overlay: modalLayer
        }) as Page
        if (!page) {
            console.warn("ruya-shell: could not create page", key)
            slot.destroy()
            pageProbe.cancel()
            return
        }
        pageProbe.created(key)
        page.u = Qt.binding(() => root.u)
        page.version = Qt.binding(() => root.version)
        page.marginX = Qt.binding(() => root.marginX)
        page.marginY = Qt.binding(() => root.marginY)
        page.topBarFoot = Qt.binding(() => sectionNav.y + sectionNav.height)
        page.ground = slot.ground
        page.moving = Qt.binding(() => !slot.settled || coverMove.flying)
        page.covered = Qt.binding(() => !slot.shown || root.focusOverPages)
        page.anchors.fill = slot
        page.opacity = Qt.binding(() => coverMove.opacityOf(page, slot.kept))
        page.backRequested.connect(root.closePage)
        page.openRequested.connect(root.openPage)
        page.optionRows = root.optionRows
        page.itemRunState = root.itemRunState
        page.appRunPads = root.appRunPads
        page.uninstallConfirm = uninstallConfirm
        page.runOption = (itemId, action) => root.runOption("page", itemId, action)
        page.playGame = (itemId, playWith, openPicker) => root.playGame(itemId, playWith, openPicker)
        page.acceptItem = itemId => root.acceptItem(itemId)
        page.optionsOpenFor = Qt.binding(() => root.optionsOn && root.optionsPage === page ? root.optionsItemId : "")
        page.optionsRequested.connect((surface, itemId, anchor, kind) => root.openOptions(surface, itemId, anchor, kind, page))
        page.upFromTop.connect(root.focusNav)
        page.stepRequested.connect(root.stepSection)
        slot.page = page
        slotCount += 1
        if (below)
            below.shown = false
        slots = slots.concat([slot])
        pageStack = pageStack.concat([entry])
        slot.shown = true
        coverMove.open(card, page)
        for (const layer of [slot, below ?? home])
            layer.standing = coverMove.flying
        slot.withCover = coverMove.flying
        focusCurrent()
    }

    function closePage() {
        if (!pageOpen)
            return
        if (pageProbe.pendingKey !== "")
            pageProbe.cancel()          // closed before it settled: stop measuring (and counting frames)
        const gone = slots[slots.length - 1]
        slots = slots.slice(0, -1)
        pageStack = pageStack.slice(0, -1)
        closingSlots = closingSlots.concat([gone])
        gone.closing = true          // destroyed once its fade-out has ended and the page on top has settled
        gone.shown = false
        if (slots.length > 0)
            slots[slots.length - 1].shown = true
        focusCurrent()
        const seen = gone.opacity > 0           // else it is one of several that close at once: no cover flies from it
        const layers = [gone, slots[slots.length - 1] ?? home]
        for (const layer of layers)
            layer.standing = true           // measured where they stand
        coverMove.back(seen ? coverMove.cardOf(playersItem(), gone.page.params) : null, gone.page)
        for (const layer of layers)
            layer.standing = coverMove.flying
    }

    function dropAllPages() {
        coverMove.finish()
        const all = Array.from(pageHost.children)
        slots = []
        pageStack = []
        slotCount = 0
        closingSlots = []
        for (const s of all)
            s.destroy()
    }

    // App items (a compositor's windows, T-130) live in `appLayer`: above home and pages, below
    // toasts, modals and the Guide overlay. The shell API for a compositor: addApp(item, profile),
    // focusApp(item), removeApp(item) (also run when the item is destroyed).
    // One record {item, id, profile} per app item. A destroyed item must not be touched (QML
    // throws), so the list holds records and a guard child of each item removes its record on
    // destruction.
    // Whose app it is (T-164): `profile` is the profile the app runs as, "" for the shell's own
    // (a test client). An app is shown only while someone is signed in, and only to its own
    // profile; the others wait hidden, without focus, and frozen: ruya-session freezes the apps of a
    // profile that leaves (T-165), and HubPause's sweep thaws them when it signs in again.
    property var apps: []
    property Item focusedApp: null
    // The user sent the running apps behind Home (quick menu -> Home, T-147): they keep running and
    // keep their records (so `appRunning` stays true), but Home is in front until one is resumed
    // (Accept on its Running card) or a new window appears.
    property bool appsBehindHome: false
    readonly property var shownApps: apps.filter(r => appShownTo(r.profile))
    readonly property bool appOpen: shownApps.length > 0 && !appsBehindHome
    // One app has the screen, also under the Hub: the input route and the frame pacer (Compositor.qml) go by it.
    readonly property bool appInFront: appOpen && focusedApp !== null

    function appShownTo(profile) {
        return signedIn && (profile === "" || profile === Profiles.activeProfile)
    }

    // Shows and hides the app items as the signed-in profile changes, and moves the app focus
    // off an app that is hidden now (to the newest shown one, else none).
    onShownAppsChanged: {
        noteWindows()
        for (const r of apps)
            r.item.visible = appShownTo(r.profile)
        if (shownApps.length === 0)
            appsBehindHome = false
        if (shownApps.some(r => r.item === focusedApp))
            return
        const next = appsBehindHome ? null : fallbackFront()
        if (next === null && shownApps.length > 0)
            appsBehindHome = true               // only frozen apps left: Home, their Running cards bring them back (T-464)
        if (next !== focusedApp) {
            focusedApp = next
            focusCurrent()
        }
    }
    // The update service restarts the console only when no app runs, also one left behind Home
    // or hidden from the signed-in profile (T-164 review: a game of a locked or switched-away
    // profile still runs). Input is reported by KeyRouter.onActivity.
    readonly property bool appRunning: apps.length > 0
    onAppRunningChanged: Update.noteActivity(appRunning)

    property int appSerial: 0
    property int appRaise: 0

    function recordOf(item) {
        return apps.find(r => r.item === item)
    }
    // The window the player last had in front, per application id (RUY-1089): a record id. A game
    // with two toplevels (Steam: Big Picture, then the game) comes back as the one that was in front,
    // not as the first. Set in focusApp, dropped with the window.
    property var lastFrontOf: ({})

    // The window of a running app of the signed-in profile, by its application id (appIdOf): the one
    // last in front, else the instance's first (none was focused yet, or it is gone), or undefined.
    function windowOf(appId) {
        if (appId === "")
            return undefined
        const mine = apps.filter(r => appIdOf(r) === appId && appShownTo(r.profile))
        return mine.find(r => r.id === lastFrontOf[appId]) ?? mine[0]
    }

    // The running instance (Session1 record) a window belongs to, or undefined (T-467): the one its
    // process belongs to (Session.instanceOfPid, T-459), else the one running the application id the
    // window gives itself in the window's profile, else the only running app of the signed-in profile
    // that no other window claims (`unclaimedInstance`: the Hub's pygame or SDL game whose window
    // names neither its Flatpak id nor a process Session1 can map). Everything about "the game behind
    // this window" (its app id, whether it is frozen, its Hub header, Resume, Play, Switch to) goes
    // through it, so they cannot disagree.
    function instanceOfWindow(record) {
        if (!record)
            return undefined
        if (record.instance !== "")
            return Session.running.find(r => r.instance === record.instance)
        const profile = record.profile !== "" ? record.profile : Profiles.activeProfile
        if (record.appId !== "") {
            const mine = Session.running.filter(r => r.appId === record.appId && r.profile === profile)
            const own = mine.find(r => r.state !== "stopping") ?? mine[0]
            if (own)
                return own
        }
        if (record.pending || !appShownTo(record.profile))
            return undefined                // the answer may still come; a hidden window is not guessed at
        const instance = unclaimedInstance(record)
        return instance !== "" ? Session.running.find(r => r.instance === instance) : undefined
    }

    // The application id of a window's app (T-459): that of the running instance it belongs to, else
    // the one the window gives itself, which is not always its Flatpak id ("python3.12" for a pygame game).
    function appIdOf(record) {
        if (!record)
            return ""
        const run = instanceOfWindow(record)
        return run ? run.appId : record.appId
    }

    // What the app in front is (RUY-1856): "game" or "app", "" while that cannot be said (nothing in front; Session1 has not
    // named the window's instance or not listed it; the Library is not there). One property, so that nobody sees the step from
    // one to another in halves. The Library item of what its instance runs says it: the instance's own `item` first (also the
    // "steam:<appid>" of a Steam child, which the cards show as Steam), else the item it is shown as (`itemOfRun`). An
    // instance no Library item names, or a window with no instance, is an app: nothing is shown over what the shell cannot
    // name. The Library kind is the only test, no application id is listed here. Reads `Library.items`, so it follows the list.
    readonly property string frontKind: {
        const record = focusedApp ? recordOf(focusedApp) : undefined
        if (!record || !Library.available)
            return ""
        const run = instanceOfWindow(record)
        if (!run)
            return record.pending || record.instance !== "" ? "" : "app"
        if (Library.items.length === 0)
            return "app"
        const own = Library.item(run.item)
        return (own.id !== undefined ? own : itemOfRun(run)).kind === "game" ? "game" : "app"
    }
    readonly property bool frontIsGame: frontKind === "game"

    // What is in front, for the toasts (`Notifications.front`, 02 §5.1): "app" a game or an app, which they keep away from,
    // and the launch or closing splash of one; "own" one of the console's own apps (RUY-1877, `Library.consoleApps`: the ROM
    // Manager), where they show as over the shell; "" the shell. An own app that plays a ROM is that game. Until Session1 has
    // named a window's instance it goes by the app id the window gives itself (`instanceOfWindow`): enough for toasts, no
    // rule for a permission. One expression, so that no step of a change shows a state in between.
    readonly property string toastFront: {
        const kind = own => own ? "own" : "app"
        if (launchState !== null)
            return kind(launchState.item === "" && Library.consoleApps.includes("flatpak:" + launchState.appId))
        if (closeState !== null)
            return kind(closeState.own)
        const run = focusedApp ? instanceOfWindow(recordOf(focusedApp)) : undefined
        return appOpen ? kind(run !== undefined && Library.consoleApps.includes(run.item)) : ""
    }

    // An app the Hub froze stays frozen until the player resumes it (T-464): it is never the front app
    // by itself, or HubPause would thaw it behind the window that took the screen. A frozen app the Hub
    // did not freeze (its profile left and ruya-session froze it, T-165; a shell restart) is thawed by
    // HubPause's sweep as soon as its profile is signed in, so it may be the front app: signing in again
    // brings the game back in front. A game the sleep froze (ADR-051) is adopted into `asked`: frozen here too.
    function appFrozen(record) {
        const run = instanceOfWindow(record)
        return run ? hubPause.holds(run.instance) : false
    }

    // The app that takes the screen when the front one goes away: the newest shown app that is not
    // frozen, else none (Home).
    function fallbackFront() {
        for (let i = shownApps.length - 1; i >= 0; --i) {
            if (!appFrozen(shownApps[i]))
                return shownApps[i].item
        }
        return null
    }

    // Wayland idle inhibitors (RUY-561): `idle-inhibit-unstable-v1` says an inhibitor applies only while
    // its surface is visible, so an app holds the console awake only while it is the front app: shown to
    // the signed-in profile (a lock or a switch hides it), not behind Home or the picker, not under the open Hub, and not
    // frozen. "Frozen" is the Session1 record's (ruya-session also freezes a profile's apps when it
    // leaves), not `appFrozen`, which counts only what the Hub froze. The compositor reports each
    // inhibitor {id, surface}; `heldInhibitors` is the decision, one function for every state.
    property var inhibitors: []
    property var inhibitorsHeld: []
    function addInhibitor(id, surface) {
        inhibitors = inhibitors.filter(i => i.id !== id).concat([{ id: id, surface: surface }])
    }
    function removeInhibitor(id) {
        inhibitors = inhibitors.filter(i => i.id !== id)
    }
    function inhibitorHolds(inhibitor) {
        if (!inhibitor.surface || !appOpen || systemPanel.open || powerCard.shown)    // under the Hub or the card: not in front
            return false
        // The window's own surface first; else a surface of the same Wayland client (a video app draws in
        // a wl_subsurface and the inhibitor sits on that one, RUY-578): only the FRONT app counts, so the
        // window of a two-window client that is in front, not the client's first. A client-less surface never matches.
        const client = inhibitor.surface.client
        const record = apps.find(r => r.item.surface === inhibitor.surface)
                       ?? (client ? apps.find(r => r.item === focusedApp && r.item.surface
                                                       && r.item.surface.client === client) : undefined)
        if (!record || record.item !== focusedApp || !appShownTo(record.profile))
            return false
        const run = instanceOfWindow(record)
        return !(run && run.frozen)
    }
    readonly property var heldInhibitors: inhibitors.filter(i => inhibitorHolds(i)).map(i => i.id)
    // Takes and lets go of "wayland:<id>" so that each is acquired and released once.
    onHeldInhibitorsChanged: syncInhibitors()
    onInhibitorsChanged: syncInhibitors()
    function syncInhibitors() {
        const now = heldInhibitors
        for (const id of inhibitorsHeld) {
            if (!now.includes(id))
                IdleInhibit.release("wayland:" + id)
        }
        for (const id of now) {
            if (!inhibitorsHeld.includes(id))
                IdleInhibit.acquire("wayland:" + id)
        }
        inhibitorsHeld = now
    }

    function addApp(item, profile) {
        if (!item || recordOf(item))
            return
        item.parent = appLayer
        item.anchors.fill = appLayer
        // The application id the window gives itself, when the compositor knows it (Compositor.qml),
        // and the running instance its client's process belongs to, asked of Session1 by the pid
        // (T-459; "" until the answer, and for a process of no instance; `pending` until it comes).
        // A window of a client that already has one (xwayland-satellite: each X window of a game has its own
        // surface, RUY-814) takes its sibling's instance at once, with no lookup, so the Input route never
        // sees a window without an instance.
        const pid = item.pid ?? 0
        const sibling = pid > 0 ? apps.find(r => r.pid === pid && r.instance !== "" && r.profile === (profile ?? "")) : undefined
        // The window of the app being launched ends the splash (T-147); any other window is added
        // behind it and takes the screen when the splash is gone.
        // A ROM's launch has no app before PlayWith answered: no window is its yet.
        const st = launchState
        const endsLaunch = st !== null && st.appId !== "" && appShownTo(profile ?? "")
                           && ((item.appId ?? "") === "" || item.appId === st.appId)
        // `launched`: the ROM door's app in front of the launch this window ends (RUY-1940), which stays the app in
        // front while the window's own instance is asked (`pending`), so a card over the splash is not dropped.
        const record = { item: item, id: ++appSerial, profile: profile ?? "", appId: item.appId ?? "",
                         pid: pid, instance: sibling ? sibling.instance : "", pending: pid > 0 && !sibling,
                         launched: endsLaunch ? romDoorRun : null }
        item.visible = appShownTo(record.profile)
        appGuard.createObject(item, { recordId: record.id, appItem: item })
        apps = apps.concat([record])
        // In front first, then the splash ends: the app in front never passes through none (RUY-1940).
        focusApp(item)
        if (endsLaunch)
            endLaunch(false)
        if (record.pending)
            Session.instanceOfPid(record.pid)
    }

    // Session1 answered for a window's process (T-459): on "ok" the record takes the instance (unless
    // the instance is known to run as another profile than the window's), and a window that is the
    // app being launched after all (its own app id did not say so) ends the splash. A Close app that
    // waited for this answer goes on.
    function instanceArrived(pid, status, instance) {
        const record = apps.find(r => r.pid === pid && r.pending)
        if (!record)
            return
        const run = Session.running.find(r => r.instance === instance)
        const ok = status === "ok" && instance !== "" && !(run && record.profile !== "" && run.profile !== record.profile)
        if (status !== "ok")
            console.warn("ruya-shell: InstanceOfPid", pid, "answered", status, "(the window goes by its app id)")
        else if (!ok)
            console.warn("ruya-shell: InstanceOfPid", pid, "named", instance, "of another profile: ignored")
        apps = apps.map(r => r.id === record.id ? Object.assign({}, r, { instance: ok ? instance : "", pending: false }) : r)
        if (closeWaitsFor === record.id) {
            closeWaitsFor = -1
            closeWaitTimer.stop()
            if (systemPanel.open && focusedApp === record.item)
                closeFrontGame(true)
        }
        if (!ok)
            return
        const st = launchState
        if (st && st.appId !== "" && appShownTo(record.profile)
                && (st.instance === instance || appIdOf(recordOf(record.item)) === st.appId)) {
            focusApp(record.item)
            endLaunch(false)
        }
    }

    function focusApp(item) {
        const record = recordOf(item)
        if (!record || !appShownTo(record.profile))
            return
        if (!hubOptionsOn)
            optionsMenu.dismiss()       // a menu belongs to the page the window now covers; the Hub's lies over the window
        appsBehindHome = false
        item.z = ++appRaise             // the newest on top: "Switch to" and Resume bring one to the front
        focusedApp = item
        const appId = appIdOf(record)
        if (appId !== "")
            lastFrontOf[appId] = record.id
        focusCurrent()
    }

    function removeApp(item) {
        const record = recordOf(item)
        if (record)
            dropRecord(record.id)
    }

    function dropRecord(id) {
        const record = apps.find(r => r.id === id)
        if (!record)
            return
        // (A destroyed item has already cleared focusedApp; null means "none" unless the apps are behind Home.)
        const wasFront = focusedApp === record.item || (!focusedApp && !appsBehindHome)
        const gone = runningFor(record)     // as the route finds it, a window still waiting for its pid included (RUY-1040)
        apps = apps.filter(r => r.id !== id)
        for (const k of Object.keys(lastFrontOf)) {
            if (lastFrontOf[k] === id)
                delete lastFrontOf[k]
        }
        if (!focusedApp || wasFront)
            focusedApp = appsBehindHome ? null : fallbackFront()
        // The last window of a running instance went and nothing else is in front (RUY-814, item 3).
        if (wasFront && gone && !focusedApp && !appsBehindHome && signedIn && gone.state !== "stopping"
                && gone.profile === Profiles.activeProfile && !closingInstances.includes(gone.instance)
                && !apps.some(r => { const o = runningFor(r); return o && o.instance === gone.instance })) {
            gapInstance = gone.instance
            windowGapTimer.restart()
        }
        // An app that was behind Home going away leaves the focus where the user put it.
        if (wasFront || focusedApp !== null)
            focusCurrent()              // the next app, else the page or Home
    }

    // The window named its application id after it was added (T-435): Electron sets the xdg
    // toplevel's app_id right after the toplevel exists, so the compositor hands the window over
    // with an empty one. The record takes the id, so Resume, "Switch to" and the quick menu find it.
    function appIdArrived(id, appId) {
        const record = apps.find(r => r.id === id)
        if (!record || appId === "" || record.appId === appId)
            return
        apps = apps.map(r => r.id === id ? Object.assign({}, r, { appId: appId }) : r)
    }

    Component {
        id: appGuard
        QtObject {
            id: guard
            property int recordId
            property var appItem: null
            property Connections follow: Connections {
                target: guard.appItem
                ignoreUnknownSignals: true          // a test stand-in may have no appId
                function onAppIdChanged() { root.appIdArrived(guard.recordId, guard.appItem.appId ?? "") }
            }
            Component.onDestruction: root.dropRecord(recordId)
        }
    }

    // What pauses the game is up: the Hub, the power card, "Who's playing?" (its hand-over between two pads included) or a held
    // Guide (GuideHold), which leaves the focus where it is. A function, not a property: the overlays' own signal handlers ask it
    // before a binding would have followed.
    function overlayUp() {
        return systemPanel.open || powerCard.shown || whosPlaying.pausing || guideHold.active
    }

    // The dialogs that come by themselves and lie over everything: the heat notice, "Keep this resolution?" and "Do you
    // hear the sound?".
    readonly property var notices: [thermalPolicy.notice, modeConfirm, outputConfirm]
    // A change on trial asks (TrialConfirm). A function for the reason `overlayUp` is one.
    function trialAsks() { return modeConfirm.shown || outputConfirm.shown }

    // What keeps the focus over the player's place and gives it back there (its `returnTo`): the power card, "Who's playing?",
    // or one of the `notices`; null when none is up. With two up it is the one that opened first: the other
    // one gives the focus back to that dialog.
    function focusKeeper() {
        if (powerCard.shown)
            return powerCard
        if (whosPlaying.pausing)
            return whosPlaying
        const up = notices.filter(d => d.shown)
        return up.find(d => !up.some(o => o !== d && hasAncestor(d.returnTo, o))) ?? null
    }

    // The item the player is on: what has the focus, or what the dialog over it gives it back to.
    function playersItem() {
        const keeper = focusKeeper()
        return keeper ? keeper.returnTo : Window.activeFocusItem
    }

    // Gives focus to `target` if it can take it, else to whatever is on top: the focused app, else the open page, else
    // Home. The one rule for who may take it (RUY-2096): under an overlay nothing does, whatever opens, closes or comes to
    // the front there. The Hub asks again when it closes; the power card or a dialog that keeps the focus (`focusKeeper`) then
    // goes to `target`, or to what is on top by then, and no longer to the item it opened over.
    function focusCurrent(target) {
        if (!signedIn || systemPanel.open)
            return
        const keeper = focusKeeper()
        if (keeper) {
            if (keeper !== powerCard || !cardOverDialog(target))
                keeper.returnTo = target ?? null
            return
        }
        if (target && target.visible && target.enabled)
            target.forceActiveFocus()
        else if (closeOffersForceQuit)
            launchSplash.focusForceQuit()           // back from the Hub to a stuck close (RUY-736)
        else if (frontCard())
            frontCard().focusCard()                 // a card over what is in front has the keys (RUY-1736, RUY-1940, RUY-2297)
        else if (launchState || closeState)
            launchSplash.forceActiveFocus()         // input to the shell is locked while an app starts or closes
        else if (focusedApp)
            focusedApp.forceActiveFocus()
        else if (pageOpen)
            slots[slots.length - 1].restoreFocus()
        else
            focusHome()
    }

    // `target`, or when a part of a dialog has closed over it (the PIN pad of a popup, whose key it is) the nearest part of that
    // dialog that still shows: that knows where its focus is.
    function stillOpen(target) {
        if (!target || (target.visible && target.enabled))
            return target
        for (let p = target.parent; p && inDialog(p); p = p.parent) {
            if ((p as FocusScope) && p.visible && p.enabled)
                return p
        }
        return target
    }

    // A dialog that kept the focus closed: back to `target` if that can still take it; with the Hub open it stays in the Hub
    // or in what lies over it (the power dialog, the notifications); else to what is on top (an app that came to the front
    // meanwhile). A dialog that closed under another one leaves the keys there and hands its `target` on.
    function giveBack(before) {
        const target = stillOpen(before)
        const usable = target && target.visible && target.enabled
        const under = [whosPlaying, ...notices].find(d => d.shown && hasAncestor(target, d))
        if (under) {                                        // it lay over that dialog
            const back = usable ? target : under
            const above = notices.find(d => d.shown && hasAncestor(Window.activeFocusItem, d))
            if (above)
                above.returnTo = back
            else
                back.forceActiveFocus()
            return
        }
        if (powerCard.shown) {                              // it lay over the card, or over the card's question
            topOverCard().forceActiveFocus()
            return
        }
        if (!signedIn) {
            focusSignedOut(target)
            return
        }
        if (!systemPanel.open) {
            focusCurrent(target)
            return
        }
        const inHub = target !== systemPanel && [systemPanel, powerConfirm, ...(hubOptionsOn ? [optionsMenu] : [])].some(o => hasAncestor(target, o))
        const to = usable && inHub ? target : powerConfirm.shown ? powerConfirm : systemPanel
        const keeper = focusKeeper()
        if (keeper)
            keeper.returnTo = to
        else if (to === systemPanel)
            systemPanel.takeFocus()                         // its own row, whichever that is by now
        else
            to.forceActiveFocus()
    }

    // With nobody signed in: `target` if it can take the focus, else the setup's step or the profile picker. Under a notice
    // nothing takes it; the notice gives it back there when it closes (as `focusCurrent`).
    function focusSignedOut(target) {
        const keeper = focusKeeper()
        if (keeper)
            keeper.returnTo = target ?? null
        else if (target && target.visible && target.enabled)
            target.forceActiveFocus()
        else if (setupActive)
            setup.focusStep()
        else
            picker.reset()
    }

    // The power card lies over an open dialog: that stays the player's place, whatever comes to the front behind it. Not when
    // `next`, the item that would be the place now, is in a dialog itself.
    function cardOverDialog(next) {
        const place = powerCard.returnTo
        return place !== null && place.visible && place.enabled && inDialog(place) && !inDialog(next)
    }

    // The one of the `notices` that opened last, or null.
    function topNotice() {
        const up = notices.filter(d => d.shown)
        return up.find(d => !up.some(o => o !== d && hasAncestor(o.returnTo, d))) ?? null
    }
    // What has the keys while the power card is up: a notice over it, else its question, else the card.
    function topOverCard() {
        return topNotice() ?? (powerConfirm.shown ? powerConfirm : powerCard)
    }

    // While the power card is up the keys belong to what is on top of it (`topOverCard`), not to what is under that: a question
    // that closes under a notice hands them to the card, which is no more to be heard than the page below it. What lies under it can still take
    // the focus by itself (a dialog that closes, the PIN pad, the setup's answer): that item is then where the card gives the
    // focus back to, and the card takes it. The one place for this; no dialog has to know the card.
    function keepCardFocus() {
        if (!powerCard.shown)
            return
        const f = Window.activeFocusItem
        const top = topOverCard()
        if (hasAncestor(f, top))
            return
        const stack = [...notices, powerConfirm, powerCard]
        if (!stack.some(o => hasAncestor(f, o)) && f !== null && f !== root && f !== Window.contentItem && !cardOverDialog(f))
            powerCard.returnTo = f
        top.forceActiveFocus()
    }

    // Home: the place the game that was in front was started from, else the item that had focus before a page or the
    // overlay, else Play.
    function focusHome() {
        const saved = homeSavedFocus
        const place = gameReturn
        if ((saved || place) && !home.shown)
            return              // asked while the last app's window goes: dropRecord asks again once Home takes the focus
        homeSavedFocus = null
        if (place) {
            // Between two windows of the game (`gapInstance`) it is not over: the place counts for its next one too.
            gameReturn = gapInstance !== "" ? Object.assign({}, place, { used: true }) : null
            if (place.row !== "" && homeColumn.comeBack(place.item, place.row)) {
                homeColumn.forceActiveFocus()
                return
            }
            if (place.button && place.button.visible)
                place.button.forceActiveFocus()
            else
                heroBlock.focusFirst()
            if (place.row === "")
                homeColumn.comeBack(place.item, "")     // the hero still shows that game
            return
        }
        if (saved && saved.enabled && saved.visible)
            saved.forceActiveFocus()
        else
            heroBlock.forceActiveFocus()
    }

    // First boot: no profile exists, so the setup wizard replaces the picker. It stays up
    // until its Done step (setupActive), even though the list is no longer empty by then.
    readonly property bool setupNeeded: Profiles.available && Profiles.profiles.length === 0
    property bool setupActive: false

    // The single place that decides where focus goes after a state change.
    function routeFocus() {
        closePowerCard()
        if (powerConfirm.shown)
            powerConfirm.close()                // the Hub's question goes with the Hub
        systemPanel.open = false
        if (signedIn && !setupActive)
            focusCurrent()
        else
            focusSignedOut()
        topNotice()?.forceActiveFocus()         // the question that closed gave the focus back under it
    }

    onSetupNeededChanged: {
        if (setupNeeded && !setupActive) {
            setupActive = true
            setup.start()
        } else if (!setupNeeded && setupActive && !setup.committed) {
            setupActive = false      // a profile appeared some other way: nothing left to set up
        } else {
            return                   // the setup's own profile: its next step comes with the service's answer
        }
        routeFocus()
    }
    onSignedInChanged: {
        actedSinceSignIn = false
        guideHold.cancel()          // what was held over is gone
        if (!signedIn) {
            optionsMenu.dismiss()
            uninstallConfirm.dismiss()
            endWindowGap()
            stopPadHold = ""    // Lock and a switch take a stopping game's pads too (06 §5.2)
            endLaunch(false)    // nobody to start it for; the app, if it starts, waits hidden (T-164)
            dropCloseScreen()
            dropAllPages()       // the next sign-in starts at home
            homeSavedFocus = null
            gameReturn = null
            homeColumn.reset()
        } else {
            heroArt.clear()      // never the last player's game while this one's Home is read
        }
        routeFocus()
    }
    Component.onCompleted: {
        Power.refresh()          // creates the singleton early, so the rows know what is allowed
        // Settings -> Network is the one pane whose service is not created at start by something
        // else: create it now, not in the frame that builds the pane (T-349). Its first list arrives
        // asynchronously, so the pane has it when it is first shown.
        Network.state
        Platform.manageRequests  // creates the singleton now, so a manager request is heard (RUY-1724)
        if (setupNeeded) {
            setupActive = true
            setup.start()
        }
        showHeroArt()            // the change handler misses a first value
        routeFocus()
    }

    // The Guide button (02 §1.4b): the press pauses the game, the release opens or closes the Hub, and a hold of
    // Theme.guideHoldMs opens the power card. The router reports the button whatever has the focus (`guideFree`).
    GuideHold {
        id: guideHold
        objectName: "guideHold"
        onTapped: {
            if (powerCard.shown) {
                if (!powerConfirm.shown)
                    powerCard.back()
            } else if (!root.dialogHasKeys()) {
                if (systemPanel.open)
                    systemPanel.open = false
                else if (root.signedIn && !root.setupActive)
                    root.openHubByGuide()
            }
        }
        onHeld: {
            if (root.holdOpensCard)
                root.openPowerCard()
            else if (root.closingScreen && !systemPanel.open)
                root.openHubByGuide()
        }
        onActiveChanged: {
            if (active)
                ControlState.cancelHold()           // an Accept held before it acts on nothing
            else
                root.forgetPausingOverlay()
        }
    }
    function openHubByGuide() {
        pageProbe.begin("hub")          // the Hub's open time goes to the journal like a page's (T-455)
        pageProbe.created("hub")
        systemPanel.open = true
        if (guideOverRomDoor)
            romDoor.hubOpened()
    }
    // Guide acts on what is on the screen, but where something keeps it for itself: "Who's playing?" (it means Not now), the
    // `notices` (nothing may open over them).
    readonly property bool guideFree: !whosPlaying.shown && !thermalPolicy.noticeShown && !trialAsks()
    // A ROM door card was up when Guide went down. The card is held from there on, so its own state no longer says so.
    property bool guideOverRomDoor: false

    // `item` belongs to a dialog, the PIN pad or the keyboard: a short press of Guide does nothing there, and Back on the power
    // card returns to it. Not the Options menu nor a frontCard(): the Hub opens over those.
    function inDialog(item) {
        return hasAncestor(item, powerConfirm)
            || (hasAncestor(item, modalLayer) && !hasAncestor(item, optionsMenu) && !hasAncestor(item, romDoor)
                && !hasAncestor(item, driveLeave))
    }
    function dialogHasKeys() {
        return inDialog(activeItem)
    }

    // The question of a power choice that has the focus ("Turn off now?": the card's and the Hub's, the Power page's, Settings'),
    // or null.
    function powerQuestion() {
        for (let p = activeItem; p; p = p.parent) {
            const question = p as PowerConfirm
            if (question)
                return question.action !== "custom" ? question : null
        }
        return null
    }

    // A hold is over: the power card opens in place of the Hub, an Options menu and a power question, over anything else.
    function openPowerCard() {
        const question = powerQuestion()
        if (question) {
            question.close()
            RunningWork.refresh()           // not on the press: the open question would say for a moment that it does not know
        }
        optionsMenu.dismiss()
        if (powerCard.shown)
            return                          // the question was the card's: it is back on its row
        powerCard.open()
        systemPanel.open = false
    }
    function closePowerCard() {
        if (powerCard.shown && powerConfirm.shown)
            powerConfirm.close()
        powerCard.close()
    }
    // What a power choice does, on the card and in the Hub.
    function choosePower(id) {
        if (id !== "switch") {
            powerConfirm.request(id)        // when it asks, Cancel gives the focus back to the choices
            return
        }
        closePowerCard()                    // first, so the game's Thaw goes out while the profile is signed in (T-457)
        systemPanel.open = false
        Profiles.lock()                     // signedIn -> false; routeFocus() shows the picker
    }

    // A held Guide ends with nothing opened when the ground under it goes: a notice that takes the keys, the window without
    // the keyboard (and a sign-in or sign-out, onSignedInChanged).
    readonly property bool guideHoldLost: !guideFree || IdleClock.covered || (Window.window !== null && !Window.window.active)
    onGuideHoldLostChanged: if (guideHoldLost) guideHold.cancel()

    function guideDown(key, autoRepeat) {
        if (!guideFree)                     // a window under the notice still hands Guide over (RUY-2096)
            return
        if (!autoRepeat && !guideHold.active) {
            if (!powerCard.shown)           // under the card the ROM door card is held already
                guideOverRomDoor = romDoor.shown
            Power.refresh()                 // what the card and the Hub may offer; also when nothing was allowed so far
            if (!powerQuestion())
                RunningWork.refresh()       // and whether they must ask: answered before the card is there
        }
        guideHold.press(key, autoRepeat)
    }

    // The router takes the Guide keys before the app or any item of the shell sees them. Which keys are Guide is decided
    // there (KeyRouter.isGuideKey). Menu is the context-menu key (spec 02 4.2), not Guide.
    KeyRouter {
        id: keyRouter
        window: root.Window.window
        appItem: root.focusedApp
        takeGuide: root.guideFree
        captureKeys: guideHold.active
        onGuidePressed: (key, autoRepeat) => root.guideDown(key, autoRepeat)
        onGuideReleased: (key, autoRepeat) => guideHold.release(key, autoRepeat)
        // While the screen saver or the dark screen is up, the first input only wakes the console
        // (IdleClock.covered): KeyRouter eats it, so no page and no app sees it (T-202). Input in
        // the second after the screen came back is eaten too (IdleClock.wakeGapMs, T-293).
        swallowInput: IdleClock.swallowInput
        onActivity: {
            IdleClock.noteInput()
            root.actedSinceSignIn = root.signedIn
        }
    }

    // Ruya Input is gone for 3 s: the shell reads the physical pads itself and navigates with the same
    // keys, until the service is back (RUY-410, 06 §8). KeyRouter hands an app only the Guide key.
    EmergencyReader {
        id: emergencyReader
        objectName: "emergencyReader"
        serviceOwned: Input.serviceOwned
        readDevices: !Input.mock
        onKey: (key, pressed) => keyRouter.injectKey(key, pressed)
    }

    // The one idle clock (T-202): every receiver that used to watch the input itself hears it from here.
    Connections {
        target: IdleClock
        // The update service restarts the console only when nobody is using it.
        function onInputNoted() {
            Update.noteActivity(root.appRunning)
            LiquidGate.noteInput()
            toasts.noteInput()
            presence.check()
        }
        // Woken from sleep: "Who's playing?" in wake mode when seat 1 has no connected pad (RUY-707).
        // A Guide held as the console went to sleep: over the paused game the Hub, as after any sleep (ADR-051).
        function onResumed() {
            if (guideHold.active) {
                if (hubPause.front !== "")
                    systemPanel.open = true
                guideHold.cancel()
            }
            whosPlaying.wake()
        }
    }
    Binding {
        target: IdleClock
        property: "appOpen"
        value: root.appOpen
    }

    // The app in front, for the play ledger (T-247): the newest running app of the active profile
    // while an app item has the screen, with no Hub and no power card over it. (The compositor maps a
    // window to its profile (T-164) but not to its instance; with two apps running the newest
    // is assumed.)
    readonly property string foregroundInstance: {
        if (!focusedApp || systemPanel.open || powerCard.shown || !signedIn)
            return ""
        let best = null
        for (const r of Session.running) {
            if (r.profile === Profiles.activeProfile && r.state !== "stopping" && (!best || r.started >= best.started))
                best = r
        }
        return best ? best.instance : ""
    }

    UsagePresence {
        id: presence
        objectName: "usagePresence"
        signedIn: root.signedIn
        instance: root.foregroundInstance
    }

    // Tells Ruya Input who is in front (RUY-409, Input1.SetRoute): the app in front gets the profile's
    // virtual pads, the Hub or a system dialog over it holds them in neutral (also while the Hub has
    // it frozen, RUY-541), Lock and Home have none. The app is the focused window's own instance
    // (quickMenuApp: instanceOfWindow).
    InputRoute {
        id: inputRoute
        objectName: "inputRoute"
        signedIn: root.signedIn
        profile: Profiles.activeProfile
        appInFront: root.appInFront
        instance: root.quickMenuApp ? root.quickMenuApp.instance : ""
        appId: root.quickMenuApp ? root.quickMenuApp.appId : ""
        recordItem: root.quickMenuApp ? root.quickMenuApp.recordItem : ""
        frozen: root.quickMenuApp ? root.quickMenuApp.frozen : false
        // A card over the app (frontCard()) holds its pads too: the app is not frozen, but the card has the input.
        // The heat notice has the input too: when the Stop is refused the game stays in front and only a pad can answer it.
        overlay: root.overlayUp() || root.trialAsks() || thermalPolicy.noticeShown || IdleClock.covered || root.frontCard() !== null
        heldInstance: root.heldGame ? root.heldGame.instance : ""
        heldAppId: root.heldGame ? root.heldGame.appId : ""
        heldRecordItem: root.heldGame ? root.heldGame.item : ""
        heldInFront: root.stopHeldInFront
        lookupPending: root.frontLookupPending
        runningInstances: Session.running.map(r => r.instance)
        padsOf: (instance, appId) => launchPads.padsOf(instance, appId, Profiles.activeProfile)
        itemOf: (instance, appId) => launchPads.itemOf(instance, appId, Profiles.activeProfile)
    }

    // Which pads each launch and each run gets, and the item it runs (prepareLaunch, InputRoute).
    LaunchPads {
        id: launchPads
        objectName: "launchPads"
        onReady: (appId, profile) => root.startPrepared(appId, profile)
    }

    // A removed game's controls go, for every player (RUY-2455).
    RemovedGameControls {
        objectName: "removedGameControls"
    }

    // The game whose pads outlive the screen (RUY-611, RUY-1238, 06 §5.2): a game can still read its pads
    // while it is frozen behind Home or the Hub, and while it is being stopped (a stop thaws it so it can
    // quit), and games save their controller choice on quit (LibreQuake wrote joy_device -1 after
    // "Gamepad removed"). So the route stays "overlay" with its instance
    //   - while the game that was in front last is frozen (Home or the Hub over it), and
    //   - from any stop of an instance whose pads the route held when the stop began (the stop hold:
    //     Close, Force quit, the system going down; whoever asked) until it has exited, also while its own
    //     window is still in front (`stopHeldInFront`).
    // Lock, a profile switch and a game that is not frozen behind Home keep the old rule (the pads go).
    property string lastFrontInstance: ""
    // The stop hold: the instance whose pads stay until it has exited. It is set on Session's appStopping
    // (sent before the record says "stopping") and by Close itself before its Stop, and it holds by
    // itself, not by the record's `state`: a ListRunning reply computed before the stop may say "running"
    // again afterwards. Only AppExited, a refused Stop (or Kill), a sign-out and the record vanishing from the
    // list release it.
    property string stopPadHold: ""
    function holdPadsOfStop(instance) {
        if (inputRoute.routeInstance === instance)
            stopPadHold = instance
    }
    function releaseStopHold(instance) {
        if (stopPadHold === instance)
            stopPadHold = ""
    }
    Connections {
        target: Session
        function onAppStopping(instance, appId) { root.holdPadsOfStop(instance) }
    }
    // The window in front is the stop-held game's own (it is still up while the game quits), by the window's
    // instance as `instanceOfWindow` finds it, a stopping one included (`runningFor` leaves those out).
    readonly property bool stopHeldInFront: {
        if (stopPadHold === "" || !focusedApp)
            return false
        const run = instanceOfWindow(recordOf(focusedApp))
        return run !== undefined && run.instance === stopPadHold
    }
    // The window gap (RUY-814): the last window of a running instance closed and the next one has not
    // mapped yet (an installer, then the game). The instance's pads stay (route "overlay", the held game
    // path) for `windowGapMs` at most; the gap ends when any window is in front again, the instance is
    // gone, the Hub opens or Home is chosen, or the profile signs out. Not a UI duration: no Theme token.
    property int windowGapMs: 3000
    property string gapInstance: ""
    function endWindowGap() {
        gapInstance = ""
        windowGapTimer.stop()
    }
    Timer {
        id: windowGapTimer
        interval: root.windowGapMs
        onTriggered: root.gapInstance = ""
    }
    onAppOpenChanged: if (appOpen) endWindowGap()
    onGapInstanceChanged: {
        if (gapInstance === "" && gameReturn && gameReturn.used)    // its next window is there, or the game is over
            gameReturn = appOpen ? Object.assign({}, gameReturn, { used: false }) : null
    }
    Connections {
        target: systemPanel
        function onOpenChanged() {
            if (systemPanel.open)
                root.endWindowGap()
            else
                root.lostPadHubInstance = ""
        }
    }
    Connections {
        target: Session
        function onRunningChanged() {
            if (root.gapInstance !== "" && !Session.running.some(r => r.instance === root.gapInstance))
                root.endWindowGap()
            if (root.stopPadHold !== "" && !Session.running.some(r => r.instance === root.stopPadHold))
                root.stopPadHold = ""       // the record is gone without an AppExited: nothing is left to hold
            root.endReturnWithItsGame()
            root.closeLostPadHubOfEndedGame()
        }
    }
    // The front window's instance lookup is pending (InputRoute holds the route meanwhile).
    readonly property bool frontLookupPending: {
        const r = focusedApp ? recordOf(focusedApp) : undefined
        return r !== undefined && r.pending
    }
    onQuickMenuAppChanged: {
        if (quickMenuApp && quickMenuApp.instance !== "")
            lastFrontInstance = quickMenuApp.instance
        noteFront()
    }
    readonly property var heldGame: {
        if (!signedIn)
            return null
        const mine = Session.running.filter(r => r.profile === Profiles.activeProfile)
        const stopping = stopPadHold !== "" ? mine.find(r => r.instance === stopPadHold) : undefined
        if (stopping)
            return stopping
        const gap = gapInstance !== "" ? mine.find(r => r.instance === gapInstance && r.state !== "stopping") : undefined
        if (gap)
            return gap
        const front = lastFrontInstance !== "" ? mine.find(r => r.instance === lastFrontInstance) : undefined
        return front && front.frozen && front.state !== "stopping" ? front : null
    }

    // The liquid pill's specular clock runs only with no app in front, the window shown and input
    // within the idle period (LiquidGate, 04 §3.8): nothing keeps redrawing a still screen.
    Binding {
        target: LiquidGate
        property: "appOpen"
        value: root.appOpen
    }
    Binding {
        target: LiquidGate
        property: "screenShown"
        value: root.Window.window !== null && root.Window.window.visibility !== Window.Hidden
               && root.Window.window.visibility !== Window.Minimized
    }

    // The safety net for a page's focus (T-356). The focus has fallen out of the open page when,
    // with no app, Guide overlay or setup in front, nothing, the shell itself or the window's content
    // item holds it, or an item of a page below the top one does (a covered page that took the focus
    // back: the page's keys, Back above all, then go nowhere). Seen on the Dell (2026-11-09): the app
    // page, covered by "Your activity", gave the focus to its own button when its fade-out hid it.
    // While anything in the modal layer shows (a PIN pad, the keyboard, a dialog, between two steps
    // of a flow), the focus is that modal's business: the net stays out. It never acts on keys.
    property int focusRepairs: 0            // how often refocusIfLost() acted (tests: a page's own focus never needs it)
    function modalShown(except) {
        for (let i = 0; i < modalLayer.children.length; ++i) {
            const c = modalLayer.children[i]
            if (!c || c === except || !c.visible)       // `except` first: its own coming and going is nobody's dependency here
                continue
            // A pane's lazily built modal sits here in a Loader that is "visible" even when it
            // holds nothing (T-349): only what it has loaded counts.
            if (c.item !== undefined) {
                if (c.item && c.item.visible)
                    return true
                continue
            }
            return true
        }
        return false
    }
    function focusIsLost() {
        const w = root.Window.window
        if (!w || !w.active || !signedIn || !pageOpen || focusedApp || systemPanel.open || setupActive || modalShown())
            return false
        const f = w.activeFocusItem
        if (f === null || f === root || f === w.contentItem)
            return true
        for (let p = f; p; p = p.parent) {
            if (p.parent === pageHost)
                return p !== slots[slots.length - 1]
        }
        return false
    }

    // Repaired once the current event is over (a page change moves the focus in several steps, the
    // last one in the page on top), and logged: `journalctl -b _UID=<ruya-shell> | grep "fell out"`.
    // A Timer, not Qt.callLater: queueing a call on every focus change reordered the pages' own
    // deferred focus calls (the Store's focusContent after a search took the wrong row).
    Connections {
        target: root.Window.window
        ignoreUnknownSignals: true
        function onActiveFocusItemChanged() {
            root.keepCardFocus()
            focusCheck.restart()
        }
        function onActiveChanged() { focusCheck.restart() }
    }
    Timer {
        id: focusCheck
        interval: 0
        onTriggered: root.refocusIfLost()
    }
    function refocusIfLost() {
        if (!focusIsLost())
            return
        const f = root.Window.window.activeFocusItem
        console.warn("ruya-shell: the focus fell out of page", currentPage, "(on",
                     f ? (f.objectName || String(f)) : "nothing", "), restoring it")
        focusRepairs += 1
        focusCurrent()
    }

    // A refused or failed action (polkit, no support) is the only result the user sees; a
    // successful one ends the session or suspends the machine.
    Connections {
        target: Power
        function onDone(action, ok) {
            if (!ok)
                Notifications.show(qsTr("Could not %1").arg(action === "suspend" ? qsTr("go to sleep")
                                   : action === "restart" ? qsTr("restart") : qsTr("turn off")), "error")   // toast-ok: a fixed verb
        }
    }

    // The default output changed after start-up: by policy (a headset was plugged in or
    // removed) or by the user. The name comes from the service and is not translated.
    Connections {
        target: Audio
        function onOutputSwitched() {
            Notifications.showNamed(NamedToasts.soundMovedTo, Audio.outputName, "info")
        }
        function onOutputWentBack(name) {
            Notifications.showNamed(NamedToasts.soundBackOn, name, "info")
        }
        function onSetOutputFinished(id, status) {
            if (status !== "ok" && status !== "busy")       // busy: the question is already up
                Notifications.show(qsTr("Could not switch the audio output"), "warning")
        }
        // A new output that waits for its answer (RUY-1626) is asked about over whatever is on the screen (outputConfirm).
        // Only who picked it can answer: with nobody signed in, or somebody else, it goes back.
        function onPendingOutputChanged() {
            if (Audio.outputPending && !root.signedIn)
                Audio.revertOutput(false)
        }
    }

    Connections {
        target: Profiles
        function onActiveProfileChanged() {
            if (Audio.outputPending)
                Audio.revertOutput(false)
        }
    }

    // A staged update (also a rollback) needs a restart: say so once per staging.
    Connections {
        target: Update
        function onStagedReady(version) {
            Notifications.show(qsTr("Update ready"), "info", "", "download_done", qsTr("Restart to finish."),
                               { source: "updates", actions: [{ id: "restart", label: qsTr("Restart now") }] })
        }
    }

    // The service restarts the console by itself about two minutes after it says so: tell the
    // user, until a press calls it off (the service clears restart_at) or the restart happens.
    Connections {
        target: Update
        function onRestartPendingChanged() {
            if (Update.restartPending)
                Notifications.showSticky("update-restart", qsTr("Restarting in 2 minutes"), "warning", "",
                                         qsTr("To finish the update"), qsTr("Press any button to wait"), "accept",
                                         { source: "updates", urgency: "critical", pinned: true,
                                           actions: [{ id: "restart", label: qsTr("Restart now") }] })
            else
                Notifications.remove("update-restart")
        }
    }

    // ---- Launching, running and leaving apps (the call: T-386; the flow: T-147) ----
    // Play on a game (Home's hero, a card of its rows, the Games grid): the Library says what to start and
    // `launchApp` runs the launch: the splash comes up and takes the input (Guide still works),
    // Library1 says which controller the game sees and Input1.PreparePads makes the player's pads
    // (LaunchPads; RUY-2303, RUY-837), then Session1.Launch starts the app as the signed-in profile
    // (at most 1 s later without those answers), and the splash goes when
    // the app's first window arrives (`addApp`). A failure answers with an error toast and the focus back
    // where Play was; after `launchStillMs` (20 s) without a window the splash says "Still starting"
    // and offers Close (that count pauses while a ROM door card is up over the splash and starts afresh
    // after it: the card keeps the keys, RUY-1940). One launch at a time: a second Accept while one is pending is ignored. An item
    // with no Session1 path (a Steam game: `Library.sessionAppId` is "") is never offered Play, so
    // nothing asks for it. A ROM (InstallationText.romOf, PW-3b) takes the same path: Library1 PlayWith names the
    // app first (the splash is up meanwhile), then the pads, then Session1.LaunchItem, which starts only a
    // stored choice. A game that runs goes by its instance (`runOf`): its own window comes back, whatever Play with
    // names now. The pending launch is { appId ("" while a ROM's app is asked), item (the ROM, else ""),
    // title, picture, profile, ok, instance, slow, restore, started (Session was asked, after the pads:
    // RUY-837), answer (the notification it starts for, null) }; its toasts name `title`, the request's own, never the raw
    // launch spec.
    property var launchState: null
    property int launchesStarted: 0        // how often launchState was set up for a new launch (playGame)
    property int launchStillMs: 20000
    // The last Session1 LaunchFailed (ADR-060): { instance, code } of a .play whose launcher could not start
    // its game, kept only for the AppExited "launch-failed" of the same instance that comes directly after it
    // and taken by the next AppExited of any instance; null otherwise.
    property var launchFailure: null
    readonly property bool launching: launchState !== null

    Connections {
        target: Library
        function onLaunchRequested(id, launchSpec) {
            const item = Library.item(id)
            const run = root.runOf(id)
            const appId = run ? run.appId : Library.sessionAppId(id)
            const rom = run ? InstallationText.romId(run.item) : InstallationText.romOf(item)
            if (appId === "" && rom === "") {
                console.warn("ruya-shell: no Session1 launch path for", id, "(" + launchSpec + ")")
                return
            }
            if (!run && appId !== "" && root.runOfApp(appId)) {     // an emulator that plays a ROM: not its own window
                root.sayBusy(appId)
                return
            }
            root.launchApp(appId, item.title ?? id, root.splashArt(item), rom)
        }
        // PlayWith's answer for the ROM being launched (the facade passes the signed-in profile's only): its
        // app gets the pads, then LaunchItem; no app chosen, or no answer, ends the launch as Session1 would.
        function onPlayWithAnswered(item, status, app, origin) {
            const st = root.launchState
            if (!st || st.item !== item || st.appId !== "" || st.profile !== Library.profile)
                return                      // not the step the splash waits for (the game page asks too)
            if (status === "no_app")
                root.launchAnswered(st, "no-app", "")
            else if (status !== "ok" || app === "")
                root.launchAnswered(st, "failed", "")
            else {
                root.launchState = Object.assign({}, st, { appId: app })
                root.prepareLaunch(root.launchState)
            }
        }
    }

    // This launch's app is known (`st` is launchState, with its appId): the player's pads for it first (RUY-837), unless it
    // runs already or is closing: the pads would be made for nothing (RUY-2352), so the launch ends as on Session1's
    // already-running and Library1 is not asked. A run that has ended and is still listed is no run: Session1 is asked.
    function prepareLaunch(st) {
        const run = runOfApp(st.appId)
        if (run && !endedInstances.includes(run.instance))
            launchAnswered(st, "already-running", "")
        else
            launchPads.begin(st.appId, st.profile, st.item)
    }

    // The app runs, but not with what was asked for (one instance of an app per profile, Session1): it closes, it plays
    // the ROM its run names, or it was opened by itself. A run or a title that is not known names no game.
    function sayBusy(appId) {
        const title = titleOfApp(appId)
        if (closingAppIds.includes(appId)) {
            sayStillClosing(title)
            return
        }
        const run = runOfApp(appId)
        if (run && InstallationText.romId(run.item) === "") {
            Notifications.showNamed(NamedToasts.alreadyOpen, title, "info", "", "", NamedToasts.closeFirst)
            return
        }
        const game = Notifications.named(run ? itemOfRun(run).title ?? "" : "")
        Notifications.showNamed(NamedToasts.busy, title, "info", "", "",
                                game === "" ? NamedToasts.stillPlaying : NamedToasts.closeGameFirst.arg(game), { detailSubject: game })
    }

    // Where the player presses Play: the profile and the page on top (null: Home), not the focus on it. A late answer (Play
    // with, a launch that ends with no app) acts only while the player is still there and sees it (`stillAt`, RUY-1703).
    function playersPlace() {
        return { profile: Profiles.activeProfile, page: pageStack[pageStack.length - 1] ?? null }
    }
    function stillAt(place) {
        const now = playersPlace()
        return now.profile === place.profile && now.page === place.page && !appOpen && frontUncovered()
            && !hasAncestor(Window.activeFocusItem, modalLayer)
    }

    // The one place that says a game cannot start yet (launchApp, and the hero's dimmed "Closing…" button).
    function sayStillClosing(title) {
        Notifications.showNamed(NamedToasts.stillClosing, title, "info", "", "", "", { answersPlayer: true })    // over an app too
    }

    // What Accept does for a Library item, the one answer for every place that names only the item (RUY-1703, 02 §1.5): a
    // card, Home's Play, the Options menu's Play and Resume, the package page. A game that runs comes back (one that closes
    // says so); one Play cannot start from here (a Steam game, a port that waits for its copy) opens its game page; a ROM
    // has its Play with read first (ManagePlay.start), and one no app plays opens its game page too; one whose files, or
    // whose copy, are on an absent drive says so and starts nothing (PortCopy.playBlockedReason); everything else starts.
    // Whatever starts goes through `playGame`. Nothing starts while a ROM's Play with is read or its picker is open; a game
    // that runs comes back all the same (the read waits for Library1, which may hang). True when the item starts or comes
    // back: its card pulses.
    function acceptItem(id) {
        const state = itemRunState(id)
        const runs = state !== ""
        if (!runs && managePlay.busy)
            return false
        const reason = runs ? "" : PortCopy.playBlockedReason(Library.item(id), true)
        if (!runs && !PortCopy.canPlay(id))
            openPage("appDetail", { id: id })
        else if (reason !== "")     // a warning, so that the reason wraps and is never cut
            Notifications.showNamed(NamedToasts.couldNotStart, Library.item(id).title, "warning", "", "", reason)
        else if (!runs && InstallationText.romOf(Library.item(id)) !== "")
            managePlay.start(id)
        else
            playGame(id, null, null)
        return state === "running" || (!runs && reason === "" && PortCopy.canPlay(id))
    }

    // The one Play decision (RUY-1416, 02 §1.8): the game page's Play (and its picker's choice), a manager app's
    // RomsManage.Play (ManagePlay) and `acceptItem` call it, so all start a game the same way. `playWith`: the ROM's
    // PlayWithState when its answer counts (the game page's Play of a ROM, a manager's Play, `acceptItem`), else null. A ROM
    // that cannot start says why (its drive, no app at all), as a toast: a manager's Play never gets here with such a game
    // (ManagePlay answers it first, ADR-048 A22); one with nothing chosen ("choose") opens the Play with picker
    // (`openPicker`) and starts on the choice; anything else starts through Library.launch (launchApp: the splash,
    // PlayWith, the pads, Session1). True when the act was taken: the picker is open or the launch is on its way.
    property int playDecisions: 0           // how often it decided (tests: every caller comes through here)
    function playGame(itemId, playWith, openPicker) {
        playDecisions += 1
        const reason = playWith ? playWith.blockedReason(Library.item(itemId)) : ""
        if (reason !== "") {
            // A warning: its detail wraps, so the reason is never cut.
            Notifications.showNamed(NamedToasts.couldNotStart, Library.item(itemId).title ?? "", "warning", "", "", reason)
            return false
        }
        if (playWith && playWith.state === "choose") {
            openPicker()
            return true
        }
        const before = launchesStarted
        Library.launch(itemId)          // it may have ended again already: the app runs (prepareLaunch)
        return launchesStarted !== before
    }

    // The picture a game starts and closes with (04 §5.1), { picture, pixelArt }: the one behind its page when that is open,
    // else the one behind Home.
    function splashArt(item) {
        const page = topPage as AppDetailPage
        if (page && page.item.id !== undefined && page.item.id === item.id && page.artwork.picture !== "")
            return { picture: page.artwork.picture, pixelArt: page.artwork.pixelArt }
        const behind = ArtRoles.behind(item)
        return { picture: behind.picture, pixelArt: behind.kind === "pixel" }
    }

    // Whether app `appId` may start or come to the front now: not while another launch runs, while it closes (nothing to resume
    // or start until it has ended, T-458; it says so), nor, for one that is not open, once the console goes down (02 §1.4b).
    function mayLaunch(appId, title) {
        if (!signedIn || launchState)
            return false
        if (appId !== "" && closingAppIds.includes(appId)) {
            sayStillClosing(title)
            return false
        }
        return !Power.busy || windowOf(appId) !== undefined
    }

    // `art`: the splash's picture, as splashArt() gives it, or nothing.
    // `item`: a ROM's id, with appId "" (PlayWith names the app, onPlayWithAnswered) or, while it runs, its app; "" or
    // omitted otherwise.
    // `answer`: the notification this opens the app for (goToAppOfNotification); it is answered when the app is in front.
    // True when it starts or comes to the front; false when it may not now (`mayLaunch`).
    function launchApp(appId, title, art, item, answer) {
        if (!mayLaunch(appId, title))
            return false
        // Already on screen behind Home or the menu: it is brought back. A ROM that does not run has no app here: its app's
        // window may be playing another ROM, and LaunchItem's "already-running" tells (launchAnswered).
        const open = windowOf(appId)
        dropCloseScreen()               // another game is started from the Hub while one closes: its splash takes over
        const rom = item ?? ""
        // From the Hub or over another app the place stays: the game started from Home may come in front again.
        const fromHome = !systemPanel.open && !focusedApp
        if (fromHome)
            gameReturn = homePlaceOf({ item: rom, appId: appId })
        if (open) {
            focusApp(open.item)
            if (answer)
                answerNotification(answer)
            return true
        }
        launchState = { appId: appId, item: rom, title: title, picture: art?.picture ?? "", pixelArt: art?.pixelArt ?? false,
                        profile: Profiles.activeProfile,
                        ok: false, instance: "", slow: false, restore: playersItem(), started: false,
                        fromHome: fromHome, place: playersPlace(), answer: answer ?? null }
        launchStillTimer.restart()
        launchesStarted += 1
        focusCurrent()
        // The player's pads first (RUY-837): a game that opens its pad once at start-up must find it,
        // and its ACL, before it runs. LaunchPads is ready when they are, or after at most 1 s; then
        // the game starts (startPrepared), whatever the answers. A ROM's app is asked first.
        if (appId === "")
            Library.playWith(rom)
        else
            prepareLaunch(launchState)
        return true
    }

    // The pads of the launch are there (or their time is up): Session1 starts it. LaunchPads says it once, and only for
    // the launch that is on (endLaunch cancels it).
    function startPrepared(appId, profile) {
        const st = launchState
        launchState = Object.assign({}, st, { started: true })
        if (st.item !== "")
            Session.launchItem(st.item, profile)
        else
            Session.launch(appId, profile)
    }

    // Session1's answer to the launch the splash is for (Launch, LaunchItem, or the PlayWith step a ROM takes
    // before them), every status in one place (Session1.xml). "ok" waits for the window; the rest end the
    // splash with the focus back where Play was.
    function launchAnswered(st, status, instance) {
        if (status === "ok") {
            launchState = Object.assign({}, st, { ok: true, instance: instance })
            launchFollowsRecord()
            return
        }
        // Already there: bring it to the front. A ROM's answer names no instance: its record is the one
        // that plays this ROM; none means the app plays another game. With no window yet, say so.
        const run = st.item !== "" ? Session.running.find(r => r.item === st.item && r.profile === st.profile) : undefined
        const open = st.item === "" ? windowOf(st.appId) : (run ? windowOf(run.appId) : undefined)
        const place = gameReturn
        endLaunch(true)
        if (status === "already-running") {
            if (closingAppIds.includes(st.appId)) {
                sayStillClosing(titleOfApp(st.appId))
            } else if (open) {
                gameReturn = place          // the game is in front after all
                focusApp(open.item)
                if (st.answer)
                    answerNotification(st.answer)
            } else if (st.item !== "" && !run)
                sayBusy(st.appId)
            else {
                hubPause.release((run ?? runOfApp(st.appId))?.instance ?? "")     // it slept before its window came (RUY-2285)
                Notifications.showNamed(NamedToasts.running, st.title, "info")
            }
            return
        }
        if (status === "sleeping")          // ADR-051: the console is going to sleep; nothing to tell
            return
        // Nothing chosen: the ROM's game page says so and asks the player (PW-3b-2). It opens when the launch came from
        // another place where the player still is (`stillAt`), and reads the answer itself; else the launch ends quietly.
        const itsPage = currentPage === "appDetail" && currentParams.id === PortCopy.itemHolding(st.item).id
        if (status === "no-app" && !itsPage) {
            if (stillAt(st.place))
                openPage("appDetail", { id: PortCopy.itemHolding(st.item).id ?? st.item })
            return
        }
        // The choice LaunchItem found is not PlayWith's any more: ask again, so the game page shows the answer.
        if ((status === "no-app" || status === "unknown-app") && st.started && st.item !== "")
            Library.playWith(st.item)
        if (status === "no-app")
            return
        // Critical (RUY-413): the game the player asked for is not running, so there is nothing to
        // interrupt; the error shows even while its window is still in front.
        Notifications.showNamed(NamedToasts.couldNotStart, st.title, "error", "", "", NamedToasts.tryAgain, { urgency: "critical" })
    }

    // A ROM's launch goes by the app of its instance's record once Session lists it (it refreshes after
    // "ok"): the app ruya-session started, which its window and AppExited name.
    function launchFollowsRecord() {
        const st = launchState
        if (!st || st.item === "" || st.instance === "")
            return
        const run = Session.running.find(r => r.instance === st.instance)
        if (run && run.appId !== st.appId)
            launchState = Object.assign({}, st, { appId: run.appId })
    }

    // Ends the splash. `restoreFocus`: it failed, so the focus goes back to where Play was; otherwise a window took
    // over (it is the focused app already: addApp, instanceArrived) and the focus goes to what is on top now, the app
    // or a ROM door card over it (RUY-1940).
    function endLaunch(restoreFocus) {
        launchStillTimer.stop()
        launchPads.cancel()
        const st = launchState
        launchState = null
        if (st?.answer && !restoreFocus && signedIn)
            answerNotification(st.answer)
        if (!st || systemPanel.open)
            return
        focusCurrent(restoreFocus ? st.restore : null)
        if (restoreFocus && st.fromHome)
            gameReturn = null           // no game to come back from
    }

    Timer {
        id: launchStillTimer
        interval: root.launchStillMs
        onTriggered: {
            if (!root.launchState)
                return
            root.launchState = Object.assign({}, root.launchState, { slow: true })
            if (!systemPanel.open && !powerCard.shown && !whosPlaying.pausing)         // under a held Guide the splash has the focus
                launchSplash.focusClose()
        }
    }

    function titleOfApp(appId) {
        const found = Library.itemForApp(appId)
        if (found.id !== undefined)
            return found.title
        return Store.app(appId).name || appId
    }
    // The title of what an instance plays (`run`: a Session record, or its item and appId): its item's, else its app's.
    function titleOfRun(run) {
        return itemOfRun(run).title ?? titleOfApp(run.appId)
    }
    // The same for an instance that ends: Session still lists it when it says so; else its app's title.
    function titleOfInstance(instance, appId) {
        return titleOfRun(Session.running.find(r => r.instance === instance) ?? { item: "", appId: appId })
    }

    Connections {
        target: Session
        function onLaunchFinished(appId, profile, status, instance) {
            const st = root.launchState
            if (!st || !st.started || st.item !== "" || st.appId !== appId || st.profile !== profile)
                return                      // not the launch the splash is for (before started it has asked Session nothing)
            root.launchAnswered(st, status, instance)
        }
        function onLaunchItemFinished(item, profile, status, instance) {
            const st = root.launchState
            if (!st || !st.started || st.item === "" || st.item !== item || st.profile !== profile)
                return
            root.launchAnswered(st, status, instance)
        }
        function onInstanceOfPidFinished(pid, status, instance) {
            root.instanceArrived(pid, status, instance)
        }
        function onStopFinished(instance, status) {
            if (status !== "ok" && status !== "unknown-instance") {
                Notifications.show(qsTr("The game could not be closed"), "error", "", "", NamedToasts.tryAgain)
                GameDriveAway.gaveUp(instance)
            }
            if (status !== "ok")                // nothing is closing (T-458): "unknown-instance" is that nothing runs
                root.stopRefused(instance)
        }
        function onRunningChanged() {
            // An instance that is no longer listed has ended: it is not closing any more.
            const listed = root.closingInstances.filter(i => Session.running.some(r => r.instance === i))
            if (listed.length !== root.closingInstances.length)
                root.closingInstances = listed
            if (root.endedInstances.length > 0)
                root.endedInstances = root.endedInstances.filter(i => Session.running.some(r => r.instance === i))
            root.noteWindows()
            root.launchFollowsRecord()
        }
        // Why a .play could not start (ADR-060): Session1 sends it directly before that instance's
        // AppExited "launch-failed", which says it (onAppExited).
        function onLaunchFailed(instance, appId, code) {
            root.launchFailure = { instance: instance, code: code }
        }
        // An app that crashed or never got to run is the only exit the user hears about; a normal
        // quit (including a Stop from the shell) is silent. A launch that was waiting for it ends.
        // A .play whose launcher left a known code says why in the detail line, else "Try again."
        function onAppExited(instance, appId, exitCode, reason) {
            if (Session.running.some(r => r.instance === instance))
                root.endedInstances = root.endedInstances.concat([instance])
            const failure = root.launchFailure
            root.launchFailure = null
            const st = root.launchState
            const waiting = st !== null && st.appId !== "" && st.appId === appId && (st.instance === "" || st.instance === instance)
            const title = waiting ? st.title : root.titleOfInstance(instance, appId)
            if (waiting)
                root.endLaunch(true)
            root.closeEnded(instance, title, reason)
            if (reason !== "crashed" && reason !== "launch-failed")
                return
            const why = reason === "launch-failed" && failure !== null && failure.instance === instance
                      ? NamedToasts.launchFailedDetail(failure.code) : ""
            Notifications.showNamed(reason === "crashed" ? NamedToasts.crashed : NamedToasts.couldNotStart,
                                    title, "error", "", "", why !== "" ? why : NamedToasts.tryAgain,
                                    { urgency: "critical" })      // the game is gone: nothing to interrupt (RUY-413)
        }
    }

    // The running record (Session1) of the app a window belongs to: by the instance of the window's
    // process (T-459), else by the application id the window gives itself, else (a client that names
    // none, as in tests) the newest of the profile's apps. The Input route and the window gap both go
    // through it, so a window whose pid lookup has not answered is the same instance for both (RUY-1040).
    function runningFor(record) {
        const mine = Session.running.filter(r => r.profile === Profiles.activeProfile && r.state !== "stopping")
        const run = instanceOfWindow(record)
        if (run)
            return mine.find(r => r.instance === run.instance)
        if (record && (record.instance !== "" || record.appId !== ""))
            return undefined
        return newestRunning()
    }

    // The newest running app of the signed-in profile (not one that is stopping), or undefined.
    function newestRunning() {
        const mine = Session.running.filter(r => r.profile === Profiles.activeProfile && r.state !== "stopping")
        let best
        for (const r of mine) {
            if (!best || r.started >= best.started)
                best = r
        }
        return best
    }

    // The app in front (null: none).
    readonly property var quickMenuApp: {
        if (!focusedApp)
            return null
        const record = recordOf(focusedApp)
        const run = runningFor(record)
        const appId = (run ? run.appId : "") || (record ? record.appId : "")
        const played = run ?? { item: "", appId: appId }
        const found = Library.items.length >= 0 ? itemOfRun(played) : ({})      // reads items: follows the list
        return { appId: appId,
                 itemId: found.id ?? "",
                 recordItem: run ? run.item : "",       // Session1's word, for the Input route (not the card's `itemId`)
                 title: appId !== "" ? titleOfRun(played) : qsTr("Running app"),
                 started: run ? run.started : Date.now() / 1000,
                 instance: run ? run.instance : "",
                 frozen: run ? (run.frozen ?? false) : false }
    }
    // The running apps of the signed-in profile for the Hub's Apps tab (02 §1.6), a row each: the one in front first, then the last
    // used first. One that is closing is not listed; a Steam game (a child) is its Steam's row, as everywhere (`itemOfRun`),
    // which is paused when the game is; a window that never had an instance (a client of a test) has a row too, one that outlives
    // its instance has none.
    //   { key, appId, instance, itemId, title, art, game: how its cover is drawn and its time is named, front, frozen, starting: it has had no window
    //     yet, started (unix seconds),
    //     ledgerId: what the play ledger has it under, "" for a ROM (the ledger has its emulator's) and a guest }
    readonly property var hubApps: {
        if (!signedIn)
            return []
        const mine = Session.running.filter(r => r.profile === Profiles.activeProfile && r.state !== "stopping" && !closingInstances.includes(r.instance)
                                                      && !endedInstances.includes(r.instance))
        const outlived = window => window.instance !== "" && !mine.some(r => r.instance === window.instance)
        const rows = []
        const add = (appId, run, front) => {
            const key = hubKeyOf(appId)
            if (rows.some(r => r.key === key))
                return
            const played = run ?? { item: "", appId: appId }
            const found = Library.items.length >= 0 ? itemOfRun(played) : ({})      // reads items: follows the list
            const own = run ? (run.parent ?? "") || run.instance : ""
            rows.push({ key: key, appId: appId, instance: run ? run.instance : "", itemId: found.id ?? "",
                        title: appId !== "" ? titleOfRun(played) : qsTr("Running app"), art: found.art ?? null, game: found.kind === "game",
                        front: front, frozen: own !== "" && mine.some(r => (r.instance === own || r.parent === own) && r.frozen === true),
                        starting: run !== undefined && !windowedInstances.includes(run.instance)
                                  && !shownApps.some(w => appIdOf(w) === appId && !outlived(w)),
                        started: run ? run.started : Date.now() / 1000,
                        ledgerId: notGuest && InstallationText.romOf(found) === "" ? appId : "" })
        }
        const inFront = quickMenuApp ? recordOf(focusedApp) : undefined         // none while its window goes
        if (inFront && !outlived(inFront))
            add(quickMenuApp.appId, mine.find(r => r.instance === quickMenuApp.instance), true)
        const used = r => Math.max(lastUsedAt[hubKeyOf(r.appId)] ?? 0, r.started)
        for (const run of mine.filter(r => (r.parent ?? "") === "").sort((a, b) => used(b) - used(a)))
            add(run.appId, run, false)
        for (const r of shownApps) {
            const id = appIdOf(r)
            if (id !== "" && r.instance === "" && instanceOfWindow(r) === undefined)
                add(id, undefined, false)
        }
        return rows
    }
    function hubKeyOf(appId) { return "app:" + appId }
    // Instances that have exited while Session1's list, which follows with its own answer, still has them.
    property var endedInstances: []
    // The running instances that have had a window: without one they are not starting any more.
    property var windowedInstances: []
    function noteWindows() {
        const has = []
        for (const r of shownApps) {
            const run = instanceOfWindow(r)
            if (run)
                has.push(run.instance, run.parent ?? "")
        }
        const next = Session.running.map(r => r.instance).filter(i => windowedInstances.includes(i) || has.includes(i))
        if (next.join() !== windowedInstances.join())
            windowedInstances = next
    }
    // When an app was last in front (its Hub key -> unix seconds, never twice the same).
    property var lastUsedAt: ({})
    property string frontKey: ""
    function noteFront() {
        const key = quickMenuApp ? hubKeyOf(quickMenuApp.appId) : ""
        if (key === frontKey)
            return
        const now = Math.max(Date.now() / 1000, ...Object.values(lastUsedAt).map(t => t + 0.001))
        lastUsedAt = Object.assign({}, lastUsedAt, frontKey !== "" ? { [frontKey]: now } : {}, key !== "" ? { [key]: now + 0.001 } : {})
        frontKey = key
    }

    // The Options menu of an app in the Hub (02 §1.6, §1.7), in the form of `Page.surfaceOptions`; the id is the app's key.
    readonly property var hubAppOptions: ({
        rows: key => {
            const app = hubApps.find(a => a.key === key)
            if (!app)
                return []
            const item = Library.item(app.itemId)
            return [{ id: "resume", label: app.front ? qsTr("Resume") : qsTr("Switch to"), icon: "play_arrow" },
                    { id: "close", label: qsTr("Close app"), icon: "close" }]
                .concat(item.id !== undefined ? [{ id: "details", label: qsTr("Details"), icon: "info" }] : [])
                .concat(item.id !== undefined && GameOptions.has(item) ? [{ id: "gameOptions", label: qsTr("App options"), icon: "settings" }] : [])
        },
        title: key => hubApps.find(a => a.key === key)?.title ?? "",
        note: key => "",
        exists: key => hubApps.some(a => a.key === key),
        run: (key, action) => {
            const app = hubApps.find(a => a.key === key)
            if (!app)
                return
            if (action === "close")
                closeHubApp(app)
            else if (action !== "resume")
                leaveHubTo(action === "details" ? "appDetail" : "gameOptions", { id: app.itemId })
            else if (app.front)
                systemPanel.open = false
            else
                switchToApp(app.appId)
        }
    })
    readonly property bool hubOptionsOn: optionsOn && optionsSurface === "hub"

    // Close app in the Hub: the app in front goes under the closing screen to Home; another one ends behind the Hub, which stays.
    function closeHubApp(app) {
        if (app.front) {
            closeFrontGame(false)
            return
        }
        if (app.instance !== "")
            askToClose(app.instance)
        else
            Notifications.showNamed(NamedToasts.couldNotClose, app.title, "warning")
    }

    // Home from the quick menu: the apps keep running behind it and lose the focus. Home comes back as the player left it
    // when the app in front was started there (`gameReturn`); else the focus is on that game's or app's card.
    function sendAppsHome() {
        const itemId = quickMenuApp ? quickMenuApp.itemId : ""
        while (pageOpen)
            closePage()
        if (!returnGameInFront())
            gameReturn = null
        appsBehindHome = true
        focusedApp = null
        endWindowGap()
        homeSavedFocus = !gameReturn && itemId !== "" && homeColumn.select(itemId) ? homeColumn : null
        systemPanel.open = false        // -> focusCurrent(): Home
    }

    // A page the Hub leads to (02 §1.6, level 3: it leaves the Hub; Settings, an app's page or its options): over an app it is Home's
    // route (the apps keep running behind, a paused one stays paused), then the page opens; Back from it lands on Home. Pages
    // already open are closed first, so no page is stacked on itself.
    function leaveHubTo(page, params) {
        if (quickMenuApp) {
            sendAppsHome()
        } else {
            while (pageOpen)
                closePage()
            systemPanel.open = false
        }
        Sfx.page()
        openPage(page, params)
    }

    // Close app: ask the service to stop the app in front and go Home; the card's pill goes when the
    // service reports AppExited. The instance is the window's own (its process's, T-459), else that of
    // the app id it gives itself (one already stopping is asked again, the service says "ok"). A window
    // that names no running app (Session1 could not tell and its own id is not its Flatpak id, or it
    // names none) closes the profile's one running app that no other window claims, and only when that
    // is unambiguous (`unclaimedInstance`); while Session1's answer for the window is on its way, Close
    // waits for it (at most `closeWaitMs`). With no instance nothing is stopped: a warning says so and
    // the Hub stays, never a silent Home with the game still running, and never the wrong game.
    property int closeWaitsFor: -1
    property int closeWaitMs: 2000
    Timer {
        id: closeWaitTimer
        interval: root.closeWaitMs
        onTriggered: {
            const id = root.closeWaitsFor
            root.closeWaitsFor = -1
            const record = root.apps.find(r => r.id === id)
            if (record && systemPanel.open && root.focusedApp === record.item)
                root.closeFrontGame(true)
        }
    }

    function closeFrontGame(answerLate) {
        const record = focusedApp ? recordOf(focusedApp) : undefined
        let instance = record ? record.instance : ""
        if (instance === "" && record && record.appId !== "") {
            const mine = Session.running.filter(r => r.profile === Profiles.activeProfile && r.appId === record.appId)
            const own = mine.find(r => r.state !== "stopping") ?? mine[0]
            instance = own ? own.instance : ""
        }
        if (instance === "" && record && record.pending && !answerLate) {
            closeWaitsFor = record.id       // instanceArrived goes on
            closeWaitTimer.restart()
            return
        }
        if (instance === "" && record)
            instance = unclaimedInstance(record)
        if (instance === "") {
            const title = quickMenuApp ? quickMenuApp.title : ""
            if (title !== "" && title !== qsTr("Running app"))
                Notifications.showNamed(NamedToasts.couldNotClose, title, "warning")
            else
                Notifications.show(qsTr("Could not close the running app"), "warning")
            return
        }
        const run = Session.running.find(r => r.instance === instance)
        const app = quickMenuApp
        startClose(instance, run ? run.appId : (app ? app.appId : ""), app ? app.title : "", app ? splashArt(Library.item(app.itemId)) : null)
        sendAppsHome()                  // Home behind the closing screen, the focus held by the screen
    }

    // Close app with the closing screen (the app in front from the Hub, or a card's Options menu): its state, then the stop.
    function startClose(instance, appId, title, art) {
        const run = Session.running.find(r => r.instance === instance)
        closeState = { instance: instance, appId: appId, title: title, picture: art?.picture ?? "", pixelArt: art?.pixelArt ?? false,
                       stuck: false, killing: false, own: run !== undefined && Library.consoleApps.includes(run.item) }
        closeStuckTimer.restart()
        askToClose(instance)
    }
    // Marks the instance as closing and asks the service to stop it.
    function askToClose(instance) {
        closingInstances = closingInstances.includes(instance) ? closingInstances : closingInstances.concat([instance])
        // The pads the route holds for this game stay until it has exited (the stop hold, RUY-611); a game
        // whose pads are not held now (not frozen behind Home) has none to keep. Held before the Stop: Home
        // comes in front at once, before Session1's AppStopping arrives.
        holdPadsOfStop(instance)
        Session.stop(instance)          // a frozen game: the service thaws it first, so it can quit (T-457)
    }

    // Close app from a card's Options menu (02 §1.7): the same flow as the Hub's, over the
    // screen the card is on (Home or a page), which keeps the focus on the card. A card whose app has no
    // instance of the signed-in profile (it ended meanwhile) stops nothing and says so.
    function closeCardApp(appId, title, art) {
        const run = runOfApp(appId)
        if (!run) {
            Notifications.showNamed(NamedToasts.couldNotClose, title, "warning")
            return
        }
        closeBehind(run.instance, appId, title, art)
    }
    // Closes an app that is not in front: the closing screen is over the screen the player is on.
    function closeBehind(instance, appId, title, art) {
        if (home.shown)
            homeSavedFocus = Window.activeFocusItem         // the card, back from the closing screen
        startClose(instance, appId, title, art)
        focusCurrent()                  // the closing screen takes the focus
    }

    // The player closes these apps on the card of a drive (RUY-2297). The closing screen shows one of them, the one in front when it is
    // among them; the others end behind it.
    function closeForDrive(instances) {
        const front = appOpen && quickMenuApp ? quickMenuApp.instance : ""
        const mine = instances.map(i => Session.running.find(r => r.instance === i)).filter(r => r !== undefined)
        const shown = mine.find(r => r.instance === front) ?? mine[0]
        for (const run of mine) {
            if (run !== shown)
                askToClose(run.instance)
        }
        if (!shown)
            return
        const art = splashArt(itemOfRun(shown))
        if (shown.instance !== front) {
            closeBehind(shown.instance, shown.appId, titleOfRun(shown), art)
            return
        }
        startClose(shown.instance, shown.appId, titleOfRun(shown), art)
        sendAppsHome()
        focusCurrent()                  // no Hub closes here to do it
    }

    // ---- The closing screen (T-458, RUY-736, 02 §1.5) ----
    // Close app shows the splash in its closing mode over Home until the instance has ended
    // (AppExited, or Stop answering that nothing runs). After `forceQuitAfterMs` without the end it is
    // stuck: it offers Force quit (A: Session.kill, the screen stays until AppExited) and Wait at Home
    // (B: Home comes back and the game's card says Closing, not Running, until the service has dropped
    // the instance). A Force quit whose end has not come `forceQuitAfterMs` later offers both again;
    // a refused Kill toasts and brings Home back. The service's own backstop kills a game 30 s after
    // the Stop. `closingInstances` are the instances Close asked to stop. A game the service reports
    // "killed" that is still listed after `killCheckMs` did not close: a warning, and the card is
    // Running again.
    // { instance, appId, title, picture, pixelArt, stuck, killing } while the screen is up: `stuck` once
    // `forceQuitAfterMs` has passed, `killing` from Force quit until the end (or the next offer).
    property var closeState: null
    property var closingInstances: []
    property var killChecks: []                    // [{ instance, title }] waiting for the list to be refreshed
    property int forceQuitAfterMs: 5000
    property int killCheckMs: 1000
    readonly property bool closingScreen: closeState !== null
    readonly property bool closeOffersForceQuit: closeState !== null && closeState.stuck && !closeState.killing
    // The one rule of what is closing (T-458, RUY-2352): Close marked it (askToClose, before the record says so), or
    // Session1's record is "stopping" (the launch splash's Close, a game that ends). A record that is still listed as
    // stopping after its AppExited is not: the game is gone.
    function isClosing(run) {
        return closingInstances.includes(run.instance) || (run.state === "stopping" && !endedInstances.includes(run.instance))
    }
    // The apps of the profile that are closing. A Steam game that ends by itself does not close Steam.
    readonly property var closingAppIds: Session.running
        .filter(r => r.profile === Profiles.activeProfile && isClosing(r)
                     && ((r.parent ?? "") === "" || closingInstances.includes(r.instance))).map(r => r.appId)

    Timer {
        id: closeStuckTimer
        interval: root.forceQuitAfterMs
        onTriggered: {
            if (!root.closeState)
                return
            root.closeState = Object.assign({}, root.closeState, { stuck: true, killing: false })
            root.focusCurrent()                     // Force quit; under the Hub, Back from it lands there
        }
    }

    // A on Force quit (RUY-736): the kill, and the screen waits for AppExited.
    function forceQuit() {
        if (!closeOffersForceQuit)
            return
        closeState = Object.assign({}, closeState, { killing: true })
        launchSplash.holdFocus()
        closeStuckTimer.restart()       // no end in time: the offer comes back
        Session.kill(closeState.instance)
    }

    Connections {
        target: Session
        function onKillFinished(instance, status) {
            if (status === "ok")
                return                          // AppExited ends the screen
            if (status === "unknown-instance") {
                root.stopRefused(instance)      // nothing runs any more
                return
            }
            const st = root.closeState
            const title = st && st.instance === instance ? st.title : ""
            if (title !== "")
                Notifications.showNamed(NamedToasts.couldNotStop, title, "error")
            else
                Notifications.show(qsTr("Could not force quit the game"), "error")
            if (st && st.instance === instance)
                root.endClose()                 // Home, the game still closing
            GameDriveAway.gaveUp(instance)
        }
    }
    Timer {
        id: killCheckTimer
        interval: root.killCheckMs
        onTriggered: {
            const checks = root.killChecks
            root.killChecks = []
            for (const c of checks) {
                if (!Session.running.some(r => r.instance === c.instance))
                    continue
                root.closingInstances = root.closingInstances.filter(i => i !== c.instance)
                GameDriveAway.gaveUp(c.instance)
                Notifications.showNamed(NamedToasts.didNotClose, c.title, "warning", "", "", NamedToasts.restartIfRunning)
            }
        }
    }

    function dropCloseScreen() {
        closeStuckTimer.stop()
        closeState = null
    }

    // Home in front again with the focus where Close left it (unless the Hub is open: it keeps the focus).
    function endClose() {
        if (!closeState)
            return
        dropCloseScreen()
        focusCurrent()
    }

    // The service refused or could not Stop `instance`: it is not closing.
    function stopRefused(instance) {
        closingInstances = closingInstances.filter(i => i !== instance)
        releaseStopHold(instance)       // nothing is stopping: the pads follow the screen again
        if (closeState && closeState.instance === instance)
            endClose()
    }

    // AppExited for an instance Close asked to stop ends the screen; "killed" is checked once the list has
    // been refreshed (the kill itself needs no message, an instance still listed after it does).
    function closeEnded(instance, title, reason) {
        releaseStopHold(instance)       // the game has exited: its pads may go
        if (closeState && closeState.instance === instance)
            endClose()
        if (reason === "killed" && closingInstances.includes(instance)) {
            killChecks = killChecks.concat([{ instance: instance, title: title }])
            killCheckTimer.restart()
        }
    }

    // The running app of the signed-in profile a window that names none could be (T-459): the only one
    // (not stopping) that no other window shown to the profile claims, by its instance or its app id;
    // "" when there is none, more than one, or another window names none either.
    function unclaimedInstance(record) {
        const active = Profiles.activeProfile
        const others = apps.filter(r => r.id !== record.id && appShownTo(r.profile))
        const claimed = []
        for (const r of others) {
            if (r.instance !== "") {
                claimed.push(r.instance)
                continue
            }
            const run = r.appId !== "" ? Session.running.find(x => x.profile === active && x.appId === r.appId) : undefined
            if (!run)
                return ""                   // another window that names no running app: ambiguous
            claimed.push(run.instance)
        }
        const free = Session.running.filter(x => x.profile === active && x.state !== "stopping" && !claimed.includes(x.instance))
        return free.length === 1 ? free[0].instance : ""
    }

    // Player 1's controller is gone (its seat is held for 60 s, RUY-627): over a game the Hub opens,
    // which pauses it as every Hub does (06 §11.3, RUY-38). The keyboard navigates it meanwhile; the
    // pad that comes back within the hold drives it again, and Accept on its row in the Hub resumes. Over
    // Home or a page nothing opens. Only the start of the hold counts (Input.players: `held`).
    // While "Who's playing?" is open (it pauses the game already and holds the focus) the Hub waits: it
    // opens when the prompt closes, if seat 1 is still held then (RUY-122 round 2).
    // A game that ended keeps its window for a moment (Session1 and the compositor tell it in no order), so no
    // Hub opens over one, and a Hub the lost pad opened closes when its game leaves Session.running, unless the
    // player has gone to another tab (it works over Home too, and B closes it), or another
    // running app is or would come in front while player 1's seat is held (the Hub is then that app's).
    property bool player1Held: false
    property bool lostPadHubPending: false
    property string lostPadHubInstance: ""    // the game the lost-pad Hub opened over, while that Hub is open
    function openLostPadHub() {
        if (thermalPolicy.noticeShown)
            return                              // its game is being closed, and the notice keeps the keys
        const front = focusedApp ? recordOf(focusedApp) : undefined
        if (front && front.instance !== "" && !Session.running.some(r => r.instance === front.instance))
            return                              // the game has ended: only its window is left
        console.info("ruya-shell: player 1's controller is gone: the Hub opens over the game")
        const run = instanceOfWindow(front)     // a stopping game's too, and never a guess at the newest one
        lostPadHubInstance = run ? run.instance : ""
        systemPanel.open = true
    }
    function closeLostPadHubOfEndedGame() {
        const instance = lostPadHubInstance
        if (instance === "" || Session.running.some(r => r.instance === instance))
            return
        lostPadHubInstance = ""
        // Closing would leave a player with no pad in front of another running app: the Hub stays, as that app's. It
        // is in front already (frozen under the Hub) when the ended game's window went first.
        let next
        if (player1Held && !appsBehindHome) {
            const front = focusedApp ? recordOf(focusedApp) : undefined
            next = front && instanceOfWindow(front)
                   ? front : shownApps.slice().reverse().find(r => !appFrozen(r) && instanceOfWindow(r) !== undefined)
        }
        if (next)
            lostPadHubInstance = instanceOfWindow(next).instance
        else if (systemPanel.onFirstTab)
            systemPanel.open = false
    }
    Connections {
        target: Input
        function onPlayersChanged() {
            // Seat 1's pad lost just after a wake: the wake step opens first, so the Hub below waits for it.
            whosPlaying.checkLateWake()
            const first = Input.players.find(p => p.slot === 1)
            const held = first !== undefined && first.held === true
            const lost = held && !root.player1Held && root.signedIn
            const overApp = root.appOpen && root.focusedApp !== null
            if (lost && overApp && !systemPanel.open) {
                if (whosPlaying.pausing)
                    root.lostPadHubPending = true
                else
                    root.openLostPadHub()
            }
            // Its Guide was down: over an app the Hub is what stays; elsewhere it counts as let go, as when the
            // release comes first (02 §1.4b).
            if (lost && overApp)
                guideHold.cancel()
            else if (lost && guideHold.key === Qt.Key_HomePage)
                guideHold.letGo()
            if (lost)
                root.closePowerCard()           // over an app the Hub is open by now: the game stays paused
            if (!held)
                root.lostPadHubPending = false
            root.player1Held = held
        }
    }

    // Opening the Hub (or "Who's playing?", RUY-122) over an app freezes it, returning to it thaws it
    // (T-457, 02 §1.6, §1.9).
    HubPause {
        id: hubPause
        objectName: "hubPause"
        overlayOpen: root.overlayUp()
        front: root.appOpen && root.quickMenuApp ? root.quickMenuApp.instance : ""
        windows: root.shownApps.map(r => root.instanceOfWindow(r)?.instance ?? "")
        pauseOn: DeviceSettings.pauseGamesInHub
        profile: root.signedIn ? Profiles.activeProfile : ""
        // Only the Hub's close is timed, not "Who's playing?" (RUY-405).
        onResuming: instance => {
            if (root.lastPausingOverlay === "hub")
                hubProbe.begin(instance)
        }
        // The game in front was frozen by the sleep (ADR-051): the player wakes to the Hub over it.
        onSleptInFront: {
            if (thermalPolicy.noticeShown)
                return                          // its game is being closed, and the notice keeps the keys
            console.info("ruya-shell: the game in front slept frozen: the Hub opens over it")
            systemPanel.open = true
            guideHold.cancel()
        }
    }

    // Which overlay opened last: a Resume is timed only when the Hub (not the power card or "Who's playing?") closes. It
    // is forgotten once the close has been handled, so a later Resume (Home's Running card) is not timed.
    property string lastPausingOverlay: ""
    Connections {
        target: powerCard
        function onShownChanged() {
            if (powerCard.shown)
                root.lastPausingOverlay = "card"
            else
                root.forgetPausingOverlay()
        }
    }
    function forgetPausingOverlay() {
        if (!overlayUp())
            Qt.callLater(() => { if (!overlayUp()) root.lastPausingOverlay = "" })
    }
    Connections {
        target: systemPanel
        function onOpenChanged() {
            if (systemPanel.open)
                root.lastPausingOverlay = "hub"
            else
                root.forgetPausingOverlay()
        }
    }
    Connections {
        target: whosPlaying
        function onPausingChanged() {
            if (whosPlaying.pausing)
                root.lastPausingOverlay = "who"
            else
                root.forgetPausingOverlay()
        }
    }
    // The time from the Hub's Resume to the game's next presented frame, and the frames the shell
    // draws on its own (only with RUYA_PERF_LOG): scripts/dell-hub-check.sh. The window and the
    // front surface are the ones Compositor.qml gives the frame meter.
    HubProbe {
        id: hubProbe
        objectName: "hubProbe"
        window: Performance.frameWindow
        surface: Performance.frameSource
    }
    Connections {
        target: Session
        function onThawFinished(instance, status) {
            hubProbe.thawAnswered(instance, status)
        }
    }

    // Over an app too: the player pressed its row in the Hub.
    function sayNotReady(title) {
        Notifications.showNamed(NamedToasts.notReady, title, "info", "", "", "", { answersPlayer: true })
    }
    function switchToApp(appId) {
        const record = windowOf(appId)
        if (!record) {                  // running, but its window has not come (T-467): the Hub stays
            const run = runOfApp(appId)
            hubPause.release(run?.instance ?? "")       // it slept before its window came (RUY-2285)
            sayNotReady(run ? titleOfRun(run) : titleOfApp(appId))
            return
        }
        focusApp(record.item)           // the menu is open: the focus moves when it closes
        systemPanel.open = false
    }

    // While a game or an app that is not the console's own (or its splash) has the screen only some toasts are drawn
    // (Notifications.qml).
    Binding {
        target: Notifications
        property: "front"
        value: root.toastFront
    }
    // The Hub (or "Who's playing?") over the app: its answers are not held back by "Don't interrupt games".
    Binding {
        target: Notifications
        property: "overlayOpen"
        value: root.overlayUp()
    }
    // The notification centre is the signed-in profile's (RUY-413).
    Binding {
        target: NotificationCentre
        property: "profile"
        value: Profiles.activeProfile
    }
    // So are the runner choices of .play games (RUY-905): Library's choice calls follow it.
    Binding {
        target: Library
        property: "profile"
        value: Profiles.activeProfile
    }

    // An action of a notification, picked in the centre (RUY-413; its section page or the Hub's tab). An app's action
    // (source "app") only goes back to the app through the service (Invoke; the bridge of RUY-88 hands it over), whatever its
    // id says: an app never runs a console action. The player goes to the app with it (RUY-2035).
    // The console's own actions run here: "restart" asks first (the power confirmation with Cancel focused, like every other
    // restart path; the Hub or the page stays) and is recorded only when confirmed; "settings:<category>" opens that Settings
    // pane; "result:<job>" opens what a move or a check did over the notifications page, from the Hub after leaving it. Running an
    // action clears the item (Invoke), a pinned one stays; a result is read and not invoked: Back returns to its item.
    property int pendingRestartItem: 0      // the item whose "Restart now" waits for the confirmation
    function runNotificationAction(item, action) {
        if (item.source === "app") {
            goToAppOfNotification(item, action)
        } else if (action === "restart") {
            pendingRestartItem = item.id
            powerConfirm.open("restart")
        } else if (action.startsWith("settings:")) {
            NotificationCentre.invoke(item.id, action)
            if (systemPanel.open) {         // from the Hub (RUY-414): it leaves the Hub like its own Settings links
                leaveHubTo("settings", { category: action.slice(9) })
                return
            }
            while (pageOpen)
                closePage()
            Sfx.page()
            openPage("settings", { category: action.slice(9) })
        } else if (action.startsWith("result:")) {
            if (systemPanel.open)
                leaveHubTo("notifications", { item: String(item.id) })
            const page = topPage as NotificationsPage
            if (page)
                page.showResult(action.slice(7))
        } else {
            NotificationCentre.invoke(item.id, action)
        }
    }
    // Takes the player to the app of `item`, from the page and from the Hub alike, for its action `action`, "" for Open (an
    // item without actions). A running app comes to the front, from the Hub as with Switch to: the one in front stays paused;
    // without a window yet it says so, as an app that is starting does. One that does not run starts, over a game in front as
    // from Home: the game waits there, paused, whatever becomes of the start. The item is answered once the app is in front
    // (`answerNotification`); until then, and where the app may not open now, it stays, and then the Hub does too.
    function goToAppOfNotification(item, action) {
        const appId = item.appId ?? "", title = titleOfApp(appId)
        if (launchState)
            sayNotReady(launchState.title)
        if (appId === "" || !mayLaunch(appId, title))
            return
        const answer = { id: item.id, action: action, pinned: item.pinned === true }
        const open = windowOf(appId) !== undefined
        if (open ? systemPanel.open : runOfApp(appId) !== undefined) {
            switchToApp(appId)
            if (open)
                answerNotification(answer)
            return
        }
        if (systemPanel.open && quickMenuApp)
            sendAppsHome()
        else
            systemPanel.open = false
        launchApp(appId, title, null, "", answer)
    }
    // The app of a notification is in front: it gets the action it was opened for, which clears the item, as Open does; a
    // pinned one stays.
    function answerNotification(answer) {
        if (answer.action !== "")
            NotificationCentre.invoke(answer.id, answer.action)
        else if (!answer.pinned)
            NotificationCentre.dismiss(answer.id)
    }

    // A screen mode waiting for the owner (T-198): after the restart on a new mode the shell finds
    // Display.confirming and asks "Keep this resolution?" (ModeConfirm) over whatever it shows, so a
    // TV that cannot show the mode can always be answered, or left to revert by the countdown.
    // The Settings page on Display & motion is opened first, so that the owner lands where the
    // change was made.
    Connections {
        target: Display
        function onConfirmingChanged() {
            if (Display.confirming) {
                if (root.signedIn && root.currentPage !== "settings")
                    root.openPage("settings", { category: "display" })
                modeConfirm.shown = true
            } else {
                modeConfirm.shown = false
            }
        }
        function onModeReset() {
            Notifications.show(qsTr("The screen did not answer, so the previous resolution is back"), "warning")
        }
    }

    // Volume keys work in every state, modals included. A Shortcut is matched before key
    // events reach the focus item, so no modal can swallow them and focus never moves.
    Shortcut { sequences: ["Volume Up"]; context: Qt.ApplicationShortcut; onActivated: Audio.stepVolume(5) }
    Shortcut { sequences: ["Volume Down"]; context: Qt.ApplicationShortcut; onActivated: Audio.stepVolume(-5) }
    Shortcut { sequences: ["Volume Mute"]; context: Qt.ApplicationShortcut; onActivated: Audio.toggleMute() }

    readonly property var builtinPages: ({
        games: gamesPage,
        apps: appsPage,
        media: mediaPage,
        store: storePage,
        // The Store's apps that play one system, params { system, systemName } (RUY-1685): a detail page, not the section.
        storeSystem: storePage,
        appDetail: appDetailPage,
        settings: settingsPage,
        notifications: notificationsPage,
        systemInfo: systemInfoPage,
        controller: controllerPage,
        managedProfile: managedProfilePage,
        editProfile: editProfilePage,
        appPermissions: appPermissionsPage,
        playCompatibility: playCompatibilityPage,
        gameOptions: gameOptionsPage,
        buttonTest: buttonTestPage,
        controls: controlsPage,
        controlsRemap: controlsRemapPage,
        controlsStick: controlsStickPage,
        activity: activityPage,
        activityGame: activityGamePage,
        power: powerPage,
        installSources: installSourcesPage,
        installPackage: installPackagePage
    })
    readonly property var pageComponents: Object.assign({}, builtinPages, extraPages)

    // L0: the backdrop and, on Home, the hero art of the focused card's item. Glass blurs a
    // crop of this layer (SectionNav.Glass).
    Item {
        id: l0
        objectName: "l0"
        anchors.fill: parent
        // An app in front covers it all: nothing is drawn or sampled behind it (T-376). Opacity 0, not
        // `visible: false`: the renderer draws nothing of a subtree at opacity 0
        // and L0 keeps its place in the scene graph. On the Dell the flat glass sheet after an app came
        // with the `visible` toggle (A/B 0.0.59 vs 0.0.60, T-387); the sheet's own cause is in GlassSheet.
        opacity: root.appOpen ? 0 : 1

        Backdrop {
            id: backdrop
            objectName: "backdrop"
            anchors.fill: parent
            tint: Profiles.active.tint ?? Theme.defaultTint
            // A wallpaper covers it (T-208), a page's artwork (04 §5.16), the saver covers all (T-202).
            shown: !wallpaperLayer.covering && !root.pageArtCovers && !IdleClock.covered
            // An app in front (T-293) or the Home hero covers it: no frames for a drift nobody sees. And,
            // like the liquid pill's specular, it rests 30 s after the last input (LiquidGate): a still
            // page does not redraw 60 times a second for it (T-421).
            paused: root.focusedApp !== null || heroArt.covers || !LiquidGate.running
            blurred: root.pageOpen && !root.coverComesIn             // on pages the blobs are blurred like a wallpaper (T-421)
        }

        // The wallpaper (Settings -> Display & motion): the picture under the hero art, blurred on pages.
        WallpaperLayer {
            id: wallpaperLayer
            objectName: "wallpaperLayer"
            anchors.fill: parent
            blurred: root.pageOpen && !root.coverComesIn
            shown: !root.pageArtCovers
            onFailed: (id, reason) => {
                console.warn("ruya-shell: wallpaper", id, "unusable:", reason, "- using the default look")
                Notifications.show(qsTr("Wallpaper could not be loaded"), "warning")
                DeviceSettings.wallpaper = ""
            }
        }

        // Hero art: two layers that cross-fade over tintMs when the focused item's picture changes (04 §3.4). The same picture
        // starts no fade, and a layer that can be seen never gets another one: what is asked for during a fade waits for its
        // end, and of several only the last is shown (the rule of the kit's PictureFade, here for AppArt's colour fields and
        // fitted covers too).
        Item {
            id: heroArt
            objectName: "heroArt"
            anchors.fill: parent
            opacity: home.opacity
            visible: opacity > 0
            property bool showB: false
            // Settled on Home over no wallpaper: an art layer's fill is opaque (not `bare`), so nothing
            // of the backdrop under it can be seen (T-421).
            readonly property bool covers: opacity >= 1 && !wallpaperLayer.has && !artA.seeThrough && !artB.seeThrough

            component ArtLayer: AppArt {
                // Nothing was handed to it since the sign-in: the Backdrop shows, not an item's colour field, until the
                // profile's Home is read.
                property bool blank: true
                readonly property bool seeThrough: blank && opacity > 0
                anchors.fill: parent
                radius: 0
                clip: pixelArt
                monogram: false
                shimmer: false
                // A fitted portrait cover (RUY-1823, 04 §5.4): against the right edge of the safe area, in the clear zone between the top
                // bar and the rows (the line the hero text stands on), so no chrome covers it. Laid out and decoded for
                // Home at rest; while the rows go up it shrinks with the room above them, and it fades where the hero does.
                fitAlign: Qt.AlignRight
                fitMarginX: root.marginX
                fitMarginTop: root.homeTop
                fitMarginBottom: Math.max(0, height - (homeColumn.restTop - Theme.spaceM * root.u))
                fitDrawnScale: Math.max(0, homeColumn.slot - Theme.spaceM * root.u - root.homeTop)
                               / Math.max(1, homeColumn.restTop - Theme.spaceM * root.u - root.homeTop)
                fitOpacity: heroBlock.opacity
                // Decoded at the drawn size, not the file's (up to ~19 MB a layer, two layers, held behind an app).
                // At least 1 px a side: before layout it decodes tiny and again once sized, never at file size.
                decodeSize: Qt.size(Math.max(1, Math.ceil(width * Screen.devicePixelRatio)),
                                    Math.max(1, Math.ceil(height * Screen.devicePixelRatio)))
                bare: blank || wallpaperLayer.has     // over a wallpaper an item without art shows the wallpaper, not a colour field
                Behavior on opacity { NumberAnimation { duration: Theme.tintMs; easing.type: Easing.InOutQuad } }
            }
            ArtLayer { id: artA; objectName: "heroArtA"; u: root.u; opacity: heroArt.showB ? 0 : 1 }
            ArtLayer { id: artB; objectName: "heroArtB"; u: root.u; opacity: heroArt.showB ? 1 : 0 }

            // Neither layer is where it is going yet; `queued` is what was asked for meanwhile ({ id, name, picture, pixelArt }, or null).
            readonly property bool fading: artA.opacity !== (showB ? 0 : 1) || artB.opacity !== (showB ? 1 : 0)
            property var queued: null
            // Later in this turn: the last step of a fade may not start the next one from within.
            onFadingChanged: if (!fading) Qt.callLater(showQueued)
            function showQueued() {
                const next = queued
                if (next && !fading) {
                    queued = null
                    fadeTo(next)
                }
            }

            function clear() {
                queued = null
                for (const layer of [artA, artB]) {
                    layer.blank = true
                    layer.appId = ""
                    layer.appName = ""
                    layer.picture = ""
                }
            }

            function show(item) {
                const known = item && item.id
                const behind = ArtRoles.behind(known ? item : null)
                // Always in the place of what waits: a fade can have ended with the older one still waiting for its turn.
                queued = { id: known ? item.id : "", name: known ? (item.title ?? "") : "",
                           picture: behind.picture, pixelArt: behind.kind === "pixel" }
                showQueued()
            }
            function fadeTo(next) {
                const front = showB ? artB : artA
                // The same picture, or the same item with none (its colour field is the id's). One that could not be read is
                // asked for again: artwork can arrive after the library named it.
                if (!front.blank && front.picture === next.picture && (next.picture !== "" || front.appId === next.id)) {
                    front.retry()
                    return
                }
                const to = showB ? artA : artB
                to.blank = false
                to.appId = next.id
                to.appName = next.name
                to.pixelArt = next.pixelArt
                to.picture = next.picture
                showB = !showB
            }

            // Left scrim for the text (and under the nav: barLight counts it), bottom fade for the rows (04 §3.1), the shade
            // that comes with the rows for the names, and the bed under the words (04 §5.7). ThemeMath.homeShaded is their sum, for the contrast gate.
            HeroShade { anchors.fill: parent }
            RowsShade {
                objectName: "homeRowsShade"
                anchors.fill: parent
                column: homeColumn
            }
            HomeBed {
                id: homeBed
                objectName: "homeBed"
                u: root.u
                column: homeColumn
                hero: heroBlock
                blank: root.homeBlank && !root.homeEmpty
            }
        }

        // The artwork of the pages (Page.artwork), one layer per page slot.
        Item {
            id: pageGrounds
            objectName: "pageGrounds"
            anchors.fill: parent
        }
    }

    // What lies behind the top bar (RUY-1117, RUY-1136, 04 §5.5), the one place that decides it: on Home the picture of
    // the hero layer in front (or the wallpaper while that item has none and a wallpaper shows through); on a page its
    // artwork (04 §5.16), else the wallpaper, else the theme's Backdrop. { kind: "art" | "wallpaper" | "backdrop" | "unknown", source, aspect, scrimmed }
    // ("unknown": a hero item drawn as its placeholder colour field, or as a fitted picture on its ground (RUY-1823), never measured; `aspect`: the drawn width / height,
    // and `box`: where that lies, in fractions of the screen (none: over all of it), so ArtPalette measures what is seen of it;
    // `scrimmed`: Home's left scrim and text bed lie over it; `page`: the PageArtwork whose shade or veil does). Of a page's
    // artwork it is where it is going, not where a fade is: one measurement for each picture, none for a frame.
    function trayBackground() {
        const page = root.slots.length > 0 ? root.slots[root.slots.length - 1].page : null
        if (page?.artwork?.has) {
            const drawn = page.artwork.drawn
            return drawn ? { kind: "art", source: drawn.source, aspect: drawn.aspect, box: drawn.box, ready: true, page: page.artwork }
                         : { kind: "unknown", source: "", aspect: 0 }
        }
        if (page === null) {
            const front = heroArt.showB ? artB : artA
            if (front.blank && !wallpaperLayer.has)
                return { kind: "backdrop", source: "", aspect: 0 }
            // A fitted picture (RUY-1823) is a colour ground with the picture inside the safe area: not measured, as a placeholder.
            if (front.picture.length > 0 && !front.fitted) {
                const drawn = front.imageRect, w = Math.max(1, front.width), h = Math.max(1, front.height)
                return { kind: "art", source: front.picture, aspect: drawn.width / Math.max(1, drawn.height), scrimmed: true,
                         box: Qt.rect(drawn.x / w, drawn.y / h, drawn.width / w, drawn.height / h), ready: front.pictureReady }
            }
            if (front.fitted || !wallpaperLayer.has)
                return { kind: "unknown", source: "", aspect: 0 }
        }
        if (wallpaperLayer.has)
            return { kind: "wallpaper", source: wallpaperLayer.target, aspect: wallpaperLayer.width / Math.max(1, wallpaperLayer.height),
                     scrimmed: page === null }
        return { kind: "backdrop", source: "", aspect: 0 }
    }

    // The light behind the top bar (RUY-1136, 04 §5.5): what lies behind it, measured under each item's glyphs.
    TopBarLight {
        id: barLight
        objectName: "barLight"
        frame: root
        behind: root.trayBackground()
        wallpaperDim: wallpaperLayer.effectiveDim
        bed: homeBed
    }
    // The tray's inks (RUY-1136, 04 §5.5): one per item, light or dark from the light under that item, each with its own
    // glyph halo over busy art. The tray lies flat on the art; the nav's words and its bell take theirs in SectionNav.
    TopBarInk {
        id: silentInk
        objectName: "silentInk"
        light: barLight
        overScrim: statusTray.overHub
        under: silentGlyph
    }
    TopBarInk {
        id: batteryInk
        objectName: "batteryInk"
        light: barLight
        overScrim: statusTray.overHub
        under: batteryStatus
        // A low chip's number is in the warning ink: it must read too (ThemeMath.trayInk's `warning`).
        warning: statusTray.batteryDevices.slice(0, statusTray.chipCount).some(d => d.low === true)
    }
    TopBarInk {
        id: profileInk
        objectName: "profileInk"
        light: barLight
        overScrim: statusTray.overHub
        under: profileGroup
    }
    TopBarInk {
        id: clockInk
        objectName: "clockInk"
        light: barLight
        overScrim: statusTray.overHub
        under: clock
    }

    ProfilePicker {
        id: picker
        objectName: "profilePicker"
        anchors.fill: parent
        u: root.u
        z: 20                              // modal layer; toasts draw above it (z 29, RUY-691)
        readonly property bool shown: !root.signedIn && !root.setupActive
        opacity: shown ? 1 : 0
        visible: shown || opacity > 0      // visible at once, so focus can be given in the same step
        enabled: shown
        Behavior on opacity { NumberAnimation { duration: Theme.pageMs; easing.type: Easing.Bezier; easing.bezierCurve: Theme.easeSnap } }
    }

    Setup {
        id: setup
        objectName: "setup"
        anchors.fill: parent
        u: root.u
        z: 20                              // modal, like the picker
        visible: root.setupActive
        enabled: root.setupActive
        onFinished: {
            root.setupActive = false
            root.routeFocus()
        }
    }

    // Home (04 §2 and §5.7, art-led): the section nav top left, the hero block of the focused card's item and the column
    // of rows. The hero art itself is in `l0`.
    Item {
        id: home
        objectName: "home"
        anchors.fill: parent
        readonly property bool shown: root.signedIn && !root.pageOpen && !root.appOpen
        opacity: shown ? 1 : 0
        visible: shown || opacity > 0      // visible at once, so focus can be given in the same step
        enabled: shown                     // disabled while a page is open: no focus, no keys
        Behavior on opacity { NumberAnimation { duration: Theme.pageMs; easing.type: Easing.Bezier; easing.bezierCurve: Theme.easeSnap } }
        property real slid: shown ? 0 : -Theme.pageSlide * root.u
        Behavior on slid { NumberAnimation { duration: Theme.pageMs; easing.type: Easing.Bezier; easing.bezierCurve: Theme.easeSnap } }
        // It fades where it stands: a cover flies to it or from it (CoverMove). Until it comes or goes the next time.
        property bool standing: false
        onShownChanged: standing = false
        transform: Translate { x: home.standing ? 0 : home.slid }

        // LB / RB switch sections from anywhere on Home (the nav handles them itself); Back does
        // nothing here.
        Keys.onPressed: event => {
            if (event.key === Qt.Key_PageDown) {
                root.stepSection(1)
                event.accepted = true
            } else if (event.key === Qt.Key_PageUp) {
                root.stepSection(-1)
                event.accepted = true
            } else if (BackKey.isBackOrBackspace(event.key)) {
                Sfx.back()
                event.accepted = true
            }
        }

        // The rows (02 §1.10). Under the hero block: a row that leaves upwards passes behind its text.
        HomeColumn {
            id: homeColumn
            objectName: "homeColumn"
            anchors.fill: parent
            u: root.u
            marginX: root.marginX
            rows: homeModel.rows
            storedRows: Library.homeRows.map(r => r.id)
            storedPins: Library.pinnedIds
            heroRoom: heroBlock.height + Theme.spaceM * root.u
            topLimit: root.homeTop
            // The shade's resting place, not `hintShade.y`: the rows do not move when it steps back.
            clearBottom: Theme.shadeTop(root.height, root.u)
            optionsOpenFor: root.optionsOn && root.optionsSurface === "home" ? root.optionsItemId : ""
            optionsOffered: root.homeOptionsAvailable
            titleStops: root.notGuest
            titleOptionsOpenFor: root.optionsOn && root.optionsSurface === "homeRow" ? root.optionsItemId : ""
            runState: root.itemRunState
            onAccepted: root.playCard()
            onOptionsRequested: root.openCardOptions()
            onTitleOptionsRequested: root.openRowOptions()
            onTopReached: { Sfx.navigate(); heroBlock.focusFirst() }
            onLastRowGone: heroBlock.focusFirst()
        }

        HeroBlock {
            id: heroBlock
            objectName: "heroBlock"
            focus: true
            u: root.u
            readonly property real restWidth: Math.min(960 * root.u, root.width * 0.55)
            width: tight ? root.width - 2 * root.marginX : restWidth
            // Between the top bar and the hint band, at a big UI size with a long reason too.
            maxHeight: Theme.bandBottom(root.height, root.u) - root.homeTop
            // Its buttons reach the shade's ramp where the hero rests (04 §2 "Hint shade").
            readonly property bool shadeOnBand: homeColumn.restTop - Theme.spaceM * root.u > Theme.shadeTop(root.height, root.u)
            anchors { left: parent.left; leftMargin: root.marginX }
            y: homeColumn.slot - homeColumn.heroRoom        // it hangs from the first row's title and moves with it (04 §5.7)
            // Where it would rise into the top bar with the rows up, it fades out on the way.
            opacity: homeColumn.heroOpacityAt(homeColumn.lift)
            onActiveFocusChanged: if (activeFocus) homeColumn.toTop()

            itemId: root.homeEmpty ? "" : root.heroItem.id ?? ""
            title: root.libraryEmpty ? qsTr("Your library is empty") : root.homeEmpty ? qsTr("Nothing to show", "Home has no card because of what the player hid: every row, or the games and apps that a row would show") : (root.heroItem.title ?? "")
            // A .play app's logo replaces the title text (RUY-856); only for an item Library1 says is a .play app.
            logo: !root.homeEmpty && root.heroItem.play === true && root.heroItem.art ? (root.heroItem.art.logo ?? "") : ""
            primaryText: root.libraryEmpty ? qsTr("Open Store") : root.homeEmpty ? (root.notGuest ? qsTr("Open Settings") : qsTr("Open Games")) : (root.heroClosing ? qsTr("Closing…") : root.heroRunning ? qsTr("Resume")
                                                                       : root.heroItem.kind === "app" ? qsTr("Open", "Button: start an app (a game says Play)") : qsTr("Play"))
            // Shown when Play can start the preferred installation, and whenever any installation runs or
            // closes (Resume / Closing…), even one Play would not start (a Steam preferred, a .play running).
            primaryShown: root.homeEmpty || root.heroRunning || root.heroClosing
                          || PortCopy.canPlay(root.heroItem.id ?? "")
            primaryDimmed: root.heroClosing || root.heroBlockedReason !== ""
            note: root.heroBlockedReason
            noteLines: homeColumn.inRows ? 1 : 2      // under the top bar there is room for one (04 §5.7)
            secondaryText: root.homeBlank ? "" : qsTr("Details")
            holdEnabled: !root.homeBlank

            onOptionsRequested: anchor => {
                if (!root.openOptions("hero", root.heroItem.id, anchor, "pill", null))
                    heroBlock.anchoredItem = null
            }
            onPrimaryAccepted: root.playHero()
            // Dimmed while the game closes, or while its drive is absent (acceptItem says which).
            onPrimaryBlocked: root.heroClosing ? root.sayStillClosing(root.heroItem.title ?? root.heroItem.id) : root.acceptItem(root.heroItem.id)
            onSecondaryAccepted: root.openDetails()
            onUpRequested: { Sfx.navigate(); sectionNav.forceActiveFocus() }
            onDownRequested: if (!root.homeBlank) { Sfx.navigate(); homeColumn.enter() }
        }
    }

    // The top of Home's content: `spaceM` under the top bar.
    readonly property real homeTop: Math.max(statusTray.y + statusTray.height, sectionNav.y + sectionNav.height) + Theme.spaceM * u

    // The signed-in profile's Home (with its play record) and its own list are both read (a read that fails counts: the
    // default Home, nothing played, no items).
    readonly property bool homeRead: Library.homeLoaded && Library.itemsLoaded
    // There was input since the sign-in. A play record that comes after the wait for it (Usage.lastPlayedHeld) puts the
    // rows in its order only before that; later they would change under the player, and it waits for the next moment that
    // the app in front changes (RUY-2120).
    property bool actedSinceSignIn: false
    Connections {
        target: Usage
        function onLastPlayedHeldChanged() {
            if (Usage.lastPlayedHeld && !root.actedSinceSignIn)
                Usage.takeLastPlayed()
        }
    }
    // The rows of Home (02 §1.10). None until the Home is read (Library.homeLoaded), so nothing shows that the player has
    // hidden or moved, and the games do not change places once they are on the screen. They do
    // not wait for the whole list (`Library.itemsLoaded`): the items known so far show at once, and the Steam games join them.
    HomeRowModel {
        id: homeModel
        items: Library.items
        runningIds: root.runningItemKey === "" ? [] : root.runningItemKey.split("|")
        layout: Library.homeRows
        pinnedIds: Library.pinnedIds
        hiddenIds: Library.hiddenItemIds
        nowMs: TimeZone.nowMs       // ticks with the clock on the screen: an item leaves Recently added in the minute its time is up
    }
    // The Library item an instance plays ({} when the Library does not list it): the one answer for the pill, Resume, Close,
    // the Hub and the place on Home (RUY-1703). By the instance's own `item`, not its app: an emulator that plays a ROM is
    // that ROM, not another one and not the emulator; an installation is the game that holds it (RUY-137). A Steam game (a
    // child) is shown as Steam, which its window and its Close belong to. `run`: a Session record, or its item and appId (a
    // window with no record has item ""). Reads `Library.items`, so a binding follows the list.
    function itemOfRun(run) {
        return run.item !== "" && (run.parent ?? "") === "" ? PortCopy.itemHolding(run.item) : Library.itemForApp(run.appId)
    }
    // Every item that runs with an instance: the one it plays and, when its app is a .play port made for that ROM
    // (RUY-2095), the port, which is the same game: its own card runs too. An emulator is no such app.
    function itemsOfRun(run) {
        const played = itemOfRun(run)
        const app = Library.itemForApp(run.appId)
        return (PortCopy.playsRom(app, run.item) && app.id !== played.id ? [played, app] : [played]).filter(i => i.id !== undefined)
    }
    // The instance of app `appId` for the signed-in profile (Session1 runs one at a time; the newer one while one stops),
    // whatever it plays, or undefined.
    function runOfApp(appId) {
        const mine = Session.running.filter(r => r.profile === Profiles.activeProfile && r.appId === appId && (r.parent ?? "") === "")
        return mine.find(r => r.state !== "stopping") ?? mine[0]
    }
    // What the app's run started with (`Page.appRunPads`): "match" or "xbox", "unknown" when this shell did not start it,
    // "" while it does not run.
    function appRunPads(appId) {
        const run = runOfApp(appId)
        return !run ? "" : launchPads.startedWith(run.instance, appId, run.profile) || "unknown"
    }
    // The running games and apps of the signed-in profile (T-147): item id -> the record of its instance. One pass per change
    // of Session's list, a lookup per card. With two installations of a game running, one that closes comes first, then
    // the one Play uses.
    readonly property var itemRuns: {
        const out = ({})
        for (const run of Session.running) {
            if (run.profile !== Profiles.activeProfile || (run.parent ?? "") !== "")
                continue
            for (const item of itemsOfRun(run)) {
                const rank = r => isClosing(r) ? 2 : r.appId === Library.sessionAppId(item.id) ? 1 : 0
                if (!out[item.id] || rank(run) > rank(out[item.id]))
                    out[item.id] = run
            }
        }
        return out
    }
    // The record of the instance that plays item `id`, or undefined.
    function runOf(id) {
        return itemRuns[id]
    }
    // The items that run, in the Library's order (a string, so that the row is made again only when this set changes, not on
    // every Session1 state change).
    readonly property string runningItemKey: Library.items.filter(i => itemRuns[i.id] !== undefined).map(i => i.id).join("|")
    // "running", "closing" or "" for item `id` of the signed-in profile (any installation): a card's pill, and the Apps page
    // lists running ones first (`Page.itemRunState`). Reads the same lists as the bindings of Home's row.
    function itemRunState(id) {
        const run = runOf(id)
        return !run ? "" : isClosing(run) ? "closing" : "running"
    }
    // A surface whose items are the cards of an `ArtGrid` page (the Games and the Apps page).
    function isGridSurface(surface) {
        return surface === "games" || surface === "apps"
    }
    readonly property bool heroClosing: !homeBlank && itemRunState(heroItem.id ?? "") === "closing"
    // Play of the hero's item cannot start: its files, or the copy it plays, are on an absent drive.
    readonly property string heroBlockedReason: homeBlank || heroRunning || heroClosing ? "" : PortCopy.playBlockedReason(heroItem)
    readonly property bool heroRunning: !homeBlank && itemRunState(heroItem.id ?? "") === "running"
    // No row has a card. Either there is nothing to show, or `homeRead` is still to come and "empty" may be wrong: then the
    // hero is blank and keeps the focus for its first button, and no key acts on it.
    readonly property bool homeBlank: homeColumn.empty
    readonly property bool homeEmpty: homeBlank && homeRead
    // Which of the two: no game or app at all, or the player has hidden what Home would show (rows or items: with nothing
    // hidden the first row shows any item there is).
    readonly property bool libraryEmpty: homeEmpty && Library.items.length === 0
    readonly property var heroItem: homeBlank ? ({}) : (Library.items.length > 0 ? Library.item(homeColumn.currentId) : ({}))
    onHeroItemChanged: showHeroArt()
    onHomeEmptyChanged: if (homeEmpty) showHeroArt()      // the Home is read and has nothing: heroItem stays as it was
    function showHeroArt() {
        if (homeEmpty || heroItem.id !== undefined)      // not while Home is blank, nor in the moment its item left and the column has yet to follow
            heroArt.show(homeEmpty ? null : heroItem)
    }

    // Where on Home the game now in front was started or resumed: { item, row (its row's id; "" on the hero), button (the
    // hero's, else null), used, instance (its run's, "" until that is in the list) }, or null (02 §1.10 "Coming back from a
    // game"). Set by launchApp alone. It lasts as long as that game is in front: until Home has the focus again (focusHome;
    // between two windows of the game, until a page opens there), its launch fails (endLaunch), the game ends behind another
    // one (endReturnWithItsGame) or the profile leaves. An app started from the Hub or over the game leaves it.
    property var gameReturn: null
    // The game has run and ended, and another app is in front: the place is not that one's. Asked again whenever anything it
    // depends on changes (Session's list and the three below). It reads those themselves, not properties made of them, which
    // may still have the value from before the change. Not decided during a launch, nor while the front window has no name
    // yet (`pending`).
    function endReturnWithItsGame() {
        if (!gameReturn)
            return
        const run = Session.running.find(r => r.profile === Profiles.activeProfile && isReturnGame(r))
        if (run) {
            if (gameReturn.instance !== run.instance)
                gameReturn = Object.assign({}, gameReturn, { instance: run.instance })
            return
        }
        const front = focusedApp ? recordOf(focusedApp) : undefined
        if (gameReturn.instance !== "" && !launchState && front && !front.pending && !returnGameInFront())
            gameReturn = null
    }
    onAppsChanged: endReturnWithItsGame()
    onFocusedAppChanged: endReturnWithItsGame()
    onLaunchStateChanged: endReturnWithItsGame()

    // The place of the player's focus on Home for a launch of `run` (its item and appId); null when the launch is not
    // Home's: another item, or a page other than the game page that Home's own Details opened.
    function homePlaceOf(run) {
        const onHome = home.shown
        const item = heroItem.id
        if (!itemsOfRun(run).some(i => i.id === item) || (!onHome && (!pageOpen || pageStack[0].key !== "appDetail")))
            return null
        const f = onHome ? playersItem() : homeSavedFocus
        if (f === homeColumn)
            return { item: item, row: homeColumn.currentRowId, button: null, used: false, instance: "" }
        if (f === heroBlock.playButton || f === heroBlock.detailsButton)
            return { item: item, row: "", button: f, used: false, instance: "" }
        return null
    }
    // `run`: a Session record (or its item and appId).
    function isReturnGame(run) {
        return itemsOfRun(run).some(i => i.id === gameReturn.item)
    }
    // The app in front is the game `gameReturn` is about. A game that is stopping counts (Close asks after its Stop).
    function returnGameInFront() {
        if (!gameReturn || !focusedApp)
            return false
        const record = recordOf(focusedApp)
        if (!record)
            return false
        if (record.instance !== "" && record.instance === gameReturn.instance)
            return true                 // its run may have left the list before its window goes
        return isReturnGame(instanceOfWindow(record) ?? { item: "", appId: record.appId })
    }

    // The home item to give focus back to after a page or the overlay (set by rememberHomeFocus, used once by focusHome);
    // without one, focus goes to Play.
    property Item homeSavedFocus: null

    function rememberHomeFocus() {
        const f = playersItem()
        let p = f
        while (p && p !== home && p !== sectionNav)
            p = p.parent
        homeSavedFocus = p ? f : null
        if (gameReturn && gameReturn.used)
            gameReturn = null           // the player went on from Home between two windows of the game
    }

    function playHero() {
        if (libraryEmpty) {
            openSection("store")
            return false
        }
        if (homeEmpty && !notGuest) {   // a guest cannot change the Home (02 §1.10): the games are in Games all the same
            openSection("games")
            return false
        }
        if (homeEmpty) {                // where the player shows it again
            Sfx.page()
            openPage("settings", { category: "home" })
            return false
        }
        if (homeBlank)
            return false
        Sfx.select()
        return acceptItem(heroItem.id)    // the splash is the feedback (launchApp)
    }

    // Accept on a card of Home (the hero follows the card): what the hero's Play does; a card that starts or comes back
    // pulses.
    function playCard() {
        const card = homeColumn.currentCard()
        if (playHero())
            card?.pulse()
    }

    function openDetails() {
        if (homeBlank)
            return
        openPage("appDetail", { id: heroItem.id })
    }

    // ---- The Options menu (02 §1.7, designed RUY-4) ----
    // One menu in the modal layer for every surface that has one. A surface asks `openOptions(surface, id,
    // anchor, kind)`: "home" (the current card of Home's rows), "hero" (its Play / Details pills) and "games" and "apps" (the
    // Games and Apps grids, a page asking through `Page.optionsRequested`) all show a game or app card's rows (`gameRows`);
    // "homeRow" (the title of a row of Home) has its own (`homeRowOptions`).
    // While it is open the rows are bound to the item's state (a game starts, the Store answers), and the
    // menu closes by itself when the item goes.
    property string optionsSurface: ""
    property string optionsItemId: ""
    property Page optionsPage: null
    property bool optionsOn: false             // from the opening until it closes (not the fade-out)
    // Somebody is signed in and is not a guest (02 §1.7): Your activity, and the changes to the player's own Home (the Pin and
    // Hide rows, a row's title as a stop).
    readonly property bool notGuest: Profiles.activeProfile !== "" && (Profiles.active.role ?? "") !== "guest"
    // The rows of a game or app card on `surface`, in order; a false condition leaves its row out (never dimmed).
    function gameRows(id, surface) {
        const item = Library.items.find(i => i.id === id)
        if (!item)
            return []
        const appId = Library.sessionAppId(id)
        const closing = itemRunState(id) === "closing"
        const running = itemRunState(id) === "running"
        const rows = []
        if (!running && !closing && PortCopy.canPlay(id))
            rows.push({ id: "play", label: item.kind === "app" ? qsTr("Open", "Button: start an app (a game says Play)") : qsTr("Play"), icon: "play_arrow" })
        // Close is never the first row (04 §5.7): it asks nothing, so a second Accept must not reach it. It follows Resume, or
        // Details when no window is there to resume.
        const details = { id: "details", label: qsTr("Details"), icon: "info" }
        const resumes = running && windowOf(runOf(id).appId) !== undefined
        rows.push(resumes ? { id: "resume", label: qsTr("Resume"), icon: "play_arrow" } : details)
        if (running)
            rows.push({ id: "close", label: qsTr("Close app"), icon: "close" })
        if (resumes)
            rows.push(details)
        // The game's options page (RUY-1415, RUY-1684, 04 §5.6): the same page as the game page's gear, for an item
        // whose page has a row (GameOptions.has).
        if (GameOptions.has(item))
            rows.push({ id: "gameOptions", label: qsTr("App options"), icon: "settings" })
        if (notGuest)
            rows.push({ id: "activity", label: qsTr("Your activity"), icon: "bar_chart" })
        // One game, several installations (RUY-137): the ones the player linked, and the games with the same title it
        // may be (added after the rest, the first to go at the cap of 8); which one Play uses is the game options
        // page's Play with (RUY-1684). None while this game runs or closes: it must not change under a running instance.
        const linked = []
        const installs = running || closing ? [] : (item.installations ?? [])
        if (item.confidence === "confirmed" && !running && !closing) {
            for (const inst of installs) {
                if (inst.id !== id)
                    linked.push({ id: "separate:" + inst.id, label: qsTr("Separate %1", "Options: make an installation a game of its own again").arg(InstallationText.name(inst)), icon: "close" })
            }
        }
        // The player's Home (02 §1.10): one row that pins or unpins and one that hides or shows. A hidden item has only Show:
        // a pin would change nothing that can be seen. Move: on a card of the Pinned row that has another place to go to.
        const homeRows = []
        const inPinnedRow = surface === "home" && id === homeColumn.currentId && homeColumn.cardMoves
        if (notGuest && homeModel.isHidden(id)) {
            homeRows.push({ id: "show", label: qsTr("Show on Home"), icon: "visibility" })
        } else if (notGuest) {
            homeRows.push(homeModel.isPinned(id) ? { id: "unpin", label: qsTr("Unpin"), icon: "keep_off" }
                                                 : { id: "pin", label: qsTr("Pin to Home"), icon: "push_pin" })
            if (inPinnedRow)
                homeRows.push({ id: "move", label: qsTr("Move"), icon: "open_with" })
            homeRows.push({ id: "hide", label: qsTr("Hide from Home"), icon: "visibility_off" })
        }
        const suggestions = []
        const others = running || closing ? [] : (item.suggestions ?? []).map(s => Library.item(s)).filter(o => o.id !== undefined && itemRunState(o.id) === "")
        for (const other of others.slice(0, 2)) {
            suggestions.push({ id: "link:" + other.id, icon: "check_circle",
                               label: qsTr("Same game as the %1 version?", "Options: link two installations; %1 the other one's source (.play, Flatpak, Steam)").arg(InstallationText.name(InstallationText.preferredOf(other.installations))) })
        }
        // Uninstall…: an installed Flatpak app the Store knows, that does not run and has no Store job
        // on its card (a row that would start a job is hidden while one runs; one of ours counts from the moment
        // it was asked, the Store lists a job only once it has made progress).
        // Which service owns the app, whether it answers now, and whether any profile runs it (the service refuses a
        // removal then) is the dialog's rule (a .play app is Play's).
        const uninstall = appId !== "" && item.source === "flatpak" && !running && !closing && uninstallConfirm.canUninstall(appId)
            && !uninstallConfirm.runs(appId) && uninstallRuns[appId] === undefined
        const room = optionsMenu.maxRows - rows.length - homeRows.length - (uninstall ? 1 : 0)
        rows.push(...linked.concat(suggestions).slice(0, Math.max(0, room)), ...homeRows)
        if (uninstall)
            rows.push({ id: "uninstall", label: qsTr("Uninstall…"), icon: "delete", divider: rows.length > 0 })
        return rows
    }

    // The note that ends a card's menu when the Store does not answer: its rows were left out.
    function gameNote(id) {
        return Library.sessionAppId(id) !== "" && !Play.isPlayApp(Library.sessionAppId(id)) && !Store.available ? qsTr("Store options are unavailable right now.") : ""
    }

    // The menu of a row's title on Home (04 §5.7), in the form of `Page.surfaceOptions`; the id is the row's.
    readonly property var homeRowOptions: ({
        rows: id => (homeColumn.rowMoves ? [{ id: "move", label: qsTr("Move row"), icon: "swap_vert" }] : [])
            .concat([{ id: "hide", label: qsTr("Hide row"), icon: "visibility_off" }]),
        title: id => homeModel.rows.find(r => r.id === id)?.title ?? "",
        note: id => "",
        exists: id => homeModel.rows.some(r => r.id === id && r.ids.length > 0),
        run: (id, action) => {
            if (action === "move")
                homeColumn.liftRow()
            else
                Library.setHomeRowHidden(id, true)
        }
    })

    // Who owns the rows of the menu that was opened last (`Page.surfaceOptions` or a row's title), else null: the Library's
    // items. While no menu is open the pages ask `optionRows` for their hints, and that is the Library's alone.
    readonly property var optionsOwner: optionsSurface === "homeRow" ? homeRowOptions
        : optionsSurface === "hub" ? (systemPanel.tab?.surfaceOptions ?? hubAppOptions) : (optionsPage?.surfaceOptions ?? null)
    readonly property var ownedOptions: optionsOn ? optionsOwner : null

    function optionRows(surface, id) {
        if (ownedOptions)
            return ownedOptions.rows(id)
        return gameRows(id, surface)
    }

    function optionNote(surface, id) {
        if (ownedOptions)
            return ownedOptions.note(id)
        return gameNote(id)
    }

    function optionTitle(surface, id) {
        if (ownedOptions)
            return ownedOptions.title(id)
        return Library.items.find(i => i.id === id)?.title ?? ""
    }

    // Whether the item the menu was opened for is still there: a Library item, or the page's own (`exists`). It
    // does not read `optionsOn`, which closing the menu changes.
    readonly property bool optionsItemPresent: optionsOwner ? optionsOwner.exists(optionsItemId)
                                                            : Library.items.some(i => i.id === optionsItemId)
    // It went while the menu is open: close it; the surface moves its own focus.
    onOptionsItemPresentChanged: if (!optionsItemPresent && optionsOn) optionsMenu.dismiss()

    // Opens the menu of item `id` on `surface`, anchored to `anchor` (a card or a pill). False when it
    // could not open (nobody signed in, no anchor, one is open already).
    function openOptions(surface, id, anchor, kind, page) {
        if (!signedIn || !anchor || optionsMenu.shown
                || (surface === "hub" ? !systemPanel.open : systemPanel.open || launching || closingScreen))
            return false
        optionsSurface = surface
        optionsItemId = id
        optionsPage = page ?? null
        optionsOn = true                    // the anchor keeps its look before the menu takes the focus
        Sfx.select()
        optionsMenu.besideItem = surface === "hero" ? heroBlock.drawn : surface === "hub" ? systemPanel.panel : null
        optionsMenu.pillRow = surface === "hero" ? heroBlock.pills : null
        optionsMenu.pillTitle = surface === "hero" ? heroBlock.titleDrawn : null
        optionsMenu.overArt = surface === "hero" || surface === "home" || surface === "homeRow" || surface === "notification" || isGridSurface(surface)
        optionsMenu.open(anchor, kind, optionTitle(surface, id), optionRows(surface, id), optionNote(surface, id))
        return true
    }

    function openCardOptions() {
        if (!homeBlank)
            openOptions("home", homeColumn.currentId, homeColumn.currentCard(), "card", null)
    }
    function openRowOptions() {
        openOptions("homeRow", homeColumn.currentRowId, homeColumn.currentRowItem?.titlePill ?? null, "row", null)
    }

    // A row was chosen (the menu has closed and the focus is on the item).
    function runOption(surface, id, action) {
        // The menu has closed already (`optionsOn` is false): whoever opened it runs its row. A page's own
        // call (`Page.runOption`, surface "page") never reaches a page that opened a menu earlier.
        if (optionsOwner && surface === optionsSurface) {
            optionsOwner.run(id, action)
            return
        }
        const item = Library.items.find(i => i.id === id)
        if (!item)
            return
        const run = runOf(id)
        const appId = Library.sessionAppId(id)
        switch (action) {
        case "play":
        case "resume":
            acceptItem(id)
            break
        case "close":
            closeCardApp(run ? run.appId : appId, item.title, splashArt(item))
            break
        case "details":
            openPage("appDetail", { id: id })
            break
        case "gameOptions":
            openPage("gameOptions", { id: id })
            break
        case "activity": {
            // The installation that runs, else Play's; a ROM has its own, never its emulator's.
            const own = run && Library.sessionAppIds(id).includes(run.appId) ? run.appId : appId
            openPage("activityGame", { appId: own !== "" ? own : id })
            break
        }
        // The changes of the profile's Home: the screen follows Library.homeChanged, the answer is told below.
        case "pin":
            Library.pinItem(id)
            break
        case "unpin":
            Library.unpinItem(id)
            break
        case "move":
            homeColumn.liftCard()
            break
        case "hide":
            Library.setItemHidden(id, true)
            break
        case "show":
            Library.setItemHidden(id, false)
            break
        case "uninstall":
            uninstallConfirm.open(appId, item.title, { itemId: id, surface: surface, title: item.title })
            break
        default: {
            // RUY-137: "link:<game>", "separate:<installation>". The item keeps its id, so the focus stays on its
            // card; the list follows ItemsChanged.
            const at = action.indexOf(":")
            const verb = action.slice(0, at)
            const target = action.slice(at + 1)
            installationTitle = item.title
            if (verb === "link")
                Library.linkInstallations(id, target)
            else if (verb === "separate")
                Library.unlinkInstallation(target)
        }
        }
    }

    // A refused link or unlink of the menu says so (02 §1.7: an action that fails toasts and leaves the focus). A
    // refused SetPreferredInstallation is the Play with picker's (its caption, no toast: RUY-1684).
    property string installationTitle: ""
    Connections {
        target: Library
        function onInstallationCallFinished(call, status) {
            if (status !== "ok" && call !== "SetPreferredInstallation")
                Notifications.showNamed(NamedToasts.notChanged, root.installationTitle,
                                        "error", "", "", NamedToasts.tryAgain)
        }
        // A change of the profile's Home was answered. Only a hide says that it worked: what left can be brought back, and
        // the toast says where (02 §1.10). A refused one changed nothing. Both name the item or the row they are about.
        function onHomeCallFinished(call, target, status, hidden) {
            const name = homeModel.titleOf(target) || (Library.item(target).title ?? "")
            if (status === "ok") {
                if (hidden && currentPage !== "settings")       // there the switch shows it, on the page the toast names
                    Notifications.showNamed(NamedToasts.hidden, name, "success", "", "", qsTr("Show it again in Settings > Home."))
                return
            }
            Notifications.showNamed(NamedToasts.notChanged, name, "error", "", "", NamedToasts.tryAgain)
        }
    }

    // ---- An install ends while its package page is closed (04 §5.4 Result, RUY-809) ----
    // The package page reports its own job. When none is open for the path, the Shell does, so a player who
    // went Back mid-install still learns how it ended: success and failure toast, cancelled says nothing.
    // The name and size come from the last Inspect of that path (the page that started the job asked it), the
    // name else from the service's job table. Verify jobs never toast; a remove ends in `uninstallFinished`.
    property var playInspected: ({})            // path -> { name, size }

    function packagePageOpen(path) {
        return pageStack.some(e => e.key === "installPackage" && (e.params.path ?? "") === path)
    }

    Connections {
        target: Play
        function onInspected(path, record) {
            const known = root.playInspected
            known[path] = { name: record.name ?? "", size: record.size ?? 0 }
            root.playInspected = known
        }
        function onJobFinished(key, status, kind, name) {
            if (kind === "remove")
                return                                  // the Uninstall dialog's `finished` (below)
            // Only an install says "Installed"; a verify has its own page, and an unknown job says nothing.
            if (kind !== "install" || status === "cancelled" || root.packagePageOpen(key))
                return
            const known = root.playInspected[key] ?? null
            if (status === "ok") {
                // The name: from the last Inspect of the path, else the service's job table (a shell that
                // restarted mid-install never inspected it).
                Notifications.show(PlayCopy.installedToast(), "success", "", "", known ? known.name : name)
                return
            }
            const free = Storage.internal.valid ? Storage.internal.freeBytes : -1
            const size = known ? known.size : 0
            const toFree = Storage.formatBytes(free >= 0 && size > free ? size - free : size)
            Notifications.show(PlayCopy.notInstalledToast(), "error", "", "", PlayCopy.jobStatusText(status, toFree))
        }
    }

    // ---- Uninstall from a card (02 §1.7, RUY-499) ----
    // The dialog (UninstallConfirm, also the app page's) asks the service that owns the app (the Store, or Play
    // for a .play app); the Shell follows the job of the apps it started: a toast for success and for failure, and
    // `settleUninstalled` once the card has left the list (the Library service sees the removal a little after the job's end).
    property var uninstallRuns: ({})            // appId -> { itemId, surface, title }
    property var uninstallGone: []              // the runs that finished well and wait for their card to leave

    function uninstallStarted(appId, context) {
        if (!context)
            return                              // the app page's own run: the page follows it
        const runs = Object.assign({}, uninstallRuns)
        runs[appId] = context
        uninstallRuns = runs
    }

    function uninstallFinished(appId, status) {
        const run = uninstallRuns[appId]
        if (!run)
            return
        const runs = Object.assign({}, uninstallRuns)
        delete runs[appId]
        uninstallRuns = runs
        if (status !== "ok") {
            Sfx.error()
            // A .play game that runs (Play's running-app guard, RUY-1265) says what to do first.
            Notifications.showNamed(NamedToasts.notRemoved, run.title, "error", "", "",
                                    status === "app-running" ? PlayCopy.jobStatusText(status, "", "remove") : NamedToasts.tryAgain)
            return
        }
        Notifications.showNamed(NamedToasts.uninstalled, run.title, "success")
        uninstallGone = uninstallGone.concat([run])
        Qt.callLater(settleUninstalled)
    }

    // ---- Roll back a .play app (RUY-1246) ----
    // The same dialog asks Play to go back to the build it kept. The game page follows the job; the Shell tells how it
    // ended, so a player who left the page still learns it (success and failure both toast, with the game's name).
    property var rollbackRuns: ({})             // appId -> { name, version }

    function rollbackStarted(appId, name, version) {
        const runs = Object.assign({}, rollbackRuns)
        runs[appId] = { name: name, version: version }
        rollbackRuns = runs
    }

    function rollbackFinished(appId, status) {
        const run = rollbackRuns[appId]
        if (!run)
            return
        const runs = Object.assign({}, rollbackRuns)
        delete runs[appId]
        rollbackRuns = runs
        if (status === "ok") {
            if (run.version === "")
                Notifications.show(qsTr("Last update undone", "Toast: the rollback finished; both builds have the same version"),
                                   "success", "", "", Notifications.named(run.name))
            else
                Notifications.showNamed(NamedToasts.rolledBackTo, run.version, "success", "", "", Notifications.named(run.name))
        } else {
            Sfx.error()
            Notifications.show(PlayCopy.notRolledBackToast(), "error", "", "", PlayCopy.rollbackStatusText(status))
        }
    }

    // The card of a finished uninstall is gone from the Library. The cards settle by themselves (Home's column, the grids of
    // Games and Apps: the next card, else the previous one, wherever the player is by then); a pill of Home's hero, if it
    // still has the focus, goes back to the first card's.
    function settleUninstalled() {
        const waiting = []
        for (const run of uninstallGone) {
            if (Library.items.some(i => i.id === run.itemId)) {
                waiting.push(run)
                continue
            }
            if (home.shown && run.surface === "hero" && heroBlock.activeFocus) {
                homeColumn.reset()
                heroBlock.forceActiveFocus()
            }
        }
        uninstallGone = waiting
    }

    // The item behind the open menu is gone (`optionsItemGone` closes it); an uninstalled one settles the focus.
    Connections {
        target: Library
        function onItemsChanged() {
            if (root.uninstallGone.length > 0)
                Qt.callLater(root.settleUninstalled)
        }
    }

    // Whether the focused item of Home has at least one row (the hint bar offers Options then).
    readonly property bool homeOptionsAvailable: home.shown && !homeBlank && (heroBlock.activeFocus || homeColumn.activeFocus)
                                                 && gameRows(heroItem.id).length > 0

    // Opens a section from the nav or LB/RB. From Home, "home" just brings focus to Play. On a
    // section page the open pages are closed first (Back from the new one lands on Home, where
    // it started); "home" then stays there, and the page's own pill returns focus to its content. The marked section of a page
    // opened from it closes the pages above it, as Back does.
    function openSection(key) {
        if (key !== "home" && key !== navSection)
            pageProbe.begin(key)            // the time to close the pages below counts too
        if (pageOpen) {
            if (key === currentPage) {
                leaveNavDown()
                return
            }
            if (key === navSection) {           // back to it: only the pages opened from it go
                Sfx.page()
                while (pageOpen && currentPage !== key)
                    closePage()
                return
            }
            while (pageOpen)
                closePage()
            Sfx.page()
            if (key === "home") {
                heroBlock.forceActiveFocus()
                return
            }
        } else if (key === "home") {
            heroBlock.forceActiveFocus()
            return
        } else {
            Sfx.page()
        }
        openPage(key)
    }

    // LB / RB: the section after (or before) the focused pill, or after the one on screen when
    // focus is not in the nav.
    function stepSection(direction) {
        if (!navShown || systemPanel.open)
            return
        const inNav = sectionNav.activeFocus
        const index = (inNav ? sectionNav.currentIndex : sectionNav.keys.indexOf(navSection)) + direction
        if (index < 0 || index >= sectionNav.keys.length)
            return
        if (inNav)
            sectionNav.currentIndex = index
        openSection(sectionNav.keys[index])
    }

    // Up from the top of a section page: the nav, on the pill of that page.
    function focusNav() {
        if (!navShown || systemPanel.open)
            return
        Sfx.navigate()
        if (pageOpen)
            slots[slots.length - 1].rememberFocus()
        sectionNav.currentIndex = sectionNav.keys.indexOf(navSection)
        sectionNav.forceActiveFocus()
    }

    // The "N more" chip lost the focus because it went away: if nothing took it, the nav does.
    function rescueFocus() {
        const item = root.Window.window ? root.Window.window.activeFocusItem : null
        if (navShown && !systemPanel.open && !batteryList.shown && !powerConfirm.shown && (item === null || item === root || !item.visible || !item.enabled)) {
            sectionNav.currentIndex = sectionNav.keys.indexOf(navSection) >= 0 ? sectionNav.keys.indexOf(navSection) : 0
            sectionNav.forceActiveFocus()
        }
    }

    // Down from the nav: the page content that had focus, or Play on Home.
    function leaveNavDown() {
        if (pageOpen)
            slots[slots.length - 1].restoreFocus()
        else
            heroBlock.forceActiveFocus()
    }

    Component { id: gamesPage; GamesPage {} }
    Component { id: appsPage; AppsPage {} }
    Component { id: mediaPage; MediaPage {} }
    Component { id: storePage; StorePage {} }
    Component { id: appDetailPage; AppDetailPage {} }
    Component { id: settingsPage; SettingsPage {} }
    // The bell's section (RUY-1136): the notification centre as a page.
    Component {
        id: notificationsPage
        NotificationsPage {
            onActionRequested: (item, action) => root.runNotificationAction(item, action)
            onAppRequested: item => root.goToAppOfNotification(item, "")
        }
    }
    Component { id: systemInfoPage; SystemInfoPage {} }
    Component { id: controllerPage; ControllerPage {} }
    Component { id: managedProfilePage; ManagedProfilePage {} }
    Component { id: editProfilePage; EditProfilePage {} }
    Component { id: appPermissionsPage; AppPermissionsPage {} }
    Component { id: playCompatibilityPage; CompatibilityPage {} }
    Component { id: gameOptionsPage; GameOptionsPage {} }
    Component { id: buttonTestPage; ButtonTestPage {} }
    Component { id: controlsPage; ControlsPage {} }
    Component { id: controlsRemapPage; RemapPage {} }
    Component { id: controlsStickPage; StickPage {} }
    Component { id: activityPage; ActivityPage {} }
    Component { id: activityGamePage; ActivityGamePage {} }
    Component { id: powerPage; PowerPage {} }
    Component { id: installSourcesPage; InstallSourcesPage {} }
    Component { id: installPackagePage; InstallPackagePage {} }

    // Hosts the page slots, one per open page (plus any still fading out). Its only
    // children are slots, which are destroyed after their fade-out.
    Item {
        id: pageHost
        objectName: "pageHost"
        anchors.fill: parent
        visible: root.slotCount > 0
        enabled: root.pageOpen && !root.appOpen
    }

    // The cover on its way between a card and the game page (04 §5.16 "Way in").
    CoverMove {
        id: coverMove
        objectName: "coverMove"
        anchors.fill: parent
        blocked: !root.signedIn || root.appOpen || root.launching || root.closingScreen || root.overlayUp() || IdleClock.covered
    }
    // The first page over Home comes in with a cover: no blurred background is made until it is there.
    readonly property bool coverComesIn: slots.length === 1 && slots[0].withCover && (coverMove.flying || !slots[0].settled)

    // The section nav (04 §5): one instance in the top layer, so it stays put when Home gives way
    // to a section page. Shown on Home, on the section pages (a key of `sectionNav.keys` on top of the stack) and on a page
    // that asks for it (`Page.wholeBar`, the game page); any other page, a running app, the picker and the wizard hide it,
    // and the Guide overlay disables it. All of it is read from `slots`: `pageStack` changes a step later, and one false
    // moment in between would disable the nav and drop its focus.
    readonly property bool navShown: {
        const top = slots.length > 0 ? slots[slots.length - 1] : null
        return signedIn && !appOpen && (top === null || sectionNav.keys.includes(top.key) || (top.page?.wholeBar ?? false))
    }
    // The section the player is in: the highest section page of the stack, else Home.
    readonly property string navSection: slots.map(slot => slot.key).filter(key => sectionNav.keys.includes(key)).pop() ?? "home"
    // The focus ring follows a section page; going back to Home leaves it on the pill that opened
    // the page (Back lands on it).
    onNavSectionChanged: {
        if (navSection !== "home")
            sectionNav.currentIndex = sectionNav.keys.indexOf(navSection)
    }

    SectionNav {
        id: sectionNav
        objectName: "sectionNav"
        x: root.marginX
        y: root.marginY
        u: root.u
        section: root.navSection
        blurSource: l0
        blurX: x
        blurY: y
        opacity: root.navShown ? 1 : 0
        visible: root.navShown || opacity > 0     // visible at once, so focus can be given in the same step
        enabled: root.navShown && !systemPanel.open
        light: barLight
        maximumWidth: statusTray.navRoom
        // The bell's glass pill: Theme.spaceM left of the tray's first item, the one place that decides its x (RUY-1170).
        bellX: statusTray.bellEdge - Theme.spaceM * root.u - bellWidth - x
        bellOpacity: 1 - systemPanel.opacity
        notificationCount: NotificationCentre.unreadCount
        quiet: NotificationCentre.quiet
        Behavior on opacity { NumberAnimation { duration: Theme.pageMs; easing.type: Easing.Bezier; easing.bezierCurve: Theme.easeSnap } }
        onActivated: key => root.openSection(key)
        onDownRequested: root.leaveNavDown()
        // Right from the last pill (the bell): the tray's focusable item, "N more", when there is one.
        onEdgeRequested: {
            if (batteryMore.visible && batteryMore.enabled) {
                Sfx.navigate()
                batteryMore.forceActiveFocus()
            }
        }
        onStepRequested: direction => root.stepSection(direction)
        onBackRequested: {
            if (root.pageOpen) {
                Sfx.back()
                root.closePage()
            }
        }
    }

    // The status tray (device batteries, profile, clock) top right, flat on the page like a console's status line
    // (RUY-955, 04 §5.5): no container and no shade, one row centred on the nav, the clock's right edge on the safe area,
    // each item's words and glyphs in the ink of the art behind it (RUY-1136). Shown on Home and on every page, over the pages and
    // the cover that flies between them. The download pill (RUY-30)
    // goes before the battery chips; nothing is reserved for it until it exists.
    Item {
        id: statusTray
        objectName: "statusTray"
        // Fades out when an app takes the screen, and is not drawn once settled (T-376).
        readonly property bool away: root.appOpen
        // While the Hub shows, over an app too, the tray stands on its scrim, at the same place, above the Hub (z 20).
        // Over an app and a splash it comes and goes with the Hub.
        readonly property bool overHub: systemPanel.visible
        z: overHub ? 20.2 : 0
        opacity: overHub && (away || launchSplash.visible) ? systemPanel.opacity : away ? 0 : 1
        visible: root.signedIn && fit.clock && (!away || opacity > 0)
        Behavior on opacity { enabled: !statusTray.overHub; NumberAnimation { duration: Theme.pageMs; easing.type: Easing.Bezier; easing.bezierCurve: Theme.easeSnap } }
        height: Theme.buttonHeight * root.u + 2 * Theme.spaceXs * root.u
        width: statusRow.width
        x: root.width - root.marginX - width
        y: root.marginY
        // The left edge that the nav's bell keeps to: the Hub may take items from the tray, and the bell does not move for it.
        readonly property real bellEdge: Math.min(pageEdge, x)
        property real pageEdge: 0
        Binding on pageEdge {
            when: !statusTray.overHub
            value: statusTray.x
            restoreMode: Binding.RestoreNone
        }

        // Room in the top bar (04 §5.5, RUY-2177): the nav, the bell and the tray never overlap. `navRoom` is what the nav
        // may take: the line less the bell, the gaps and the least the tray needs (avatar, widest clock, "+N"), so it does
        // not change with the minute or a pad that connects. It leaves the shortest name and the other players' chips
        // their place while every section shows beside them; else those give way (`fit`), and what is still short scrolls.
        readonly property real playersWidth: otherPlayers.length * (Theme.statusAvatarSize + Theme.spaceS) * root.u
        readonly property real leastWidth: (Theme.statusAvatarSize + 2 * Theme.spaceL) * root.u + probeClock.implicitWidth + probeCompact2.implicitWidth
                                           + silentWidth
        readonly property real navRoom: {
            const most = root.width - 2 * root.marginX - sectionNav.bellWidth - 2 * Theme.spaceM * root.u - leastWidth
            const beside = most - playersWidth - Theme.spaceS * root.u - nameMin
            return beside >= sectionNav.compactWidth ? beside : Math.min(most, sectionNav.compactWidth)
        }
        // The tray takes what the nav leaves: the profile name elides (never under about six characters), the battery
        // chips are as many as fit (the rest collapse into "+N"), then the name goes, then the other players. Counted
        // with the nav and the clock at their widest, so nothing comes or goes with the section or the minute.
        readonly property real room: root.width - root.marginX - (sectionNav.x + sectionNav.widestWidth + Theme.spaceM * root.u)
                                     - (sectionNav.bellWidth + Theme.spaceM * root.u)
        // What the Hub's panel leaves beside it, and what the glyphs that lead the tray over the Hub take of it.
        readonly property real hubRoom: root.width - root.marginX - systemPanel.panelRight - Theme.spaceM * root.u
        // Every device that earns a chip, in the order the slots are given out (T-301): pads and headsets
        // before mice, keyboards and the rest, each group lowest first (the service sorts that way), so
        // three full pads are not pushed out by a mouse at 5 % (that one shows in Settings and in its toast).
        readonly property var batteryDevices: Batteries.chips.concat(Batteries.more)
            .map((d, i) => ({ device: d, order: i, rank: statusTray.rankOf(d) }))
            .sort((a, b) => a.rank - b.rank || a.order - b.order)
            .map(x => x.device)
        function rankOf(device) {
            return device.kind === "controller" || device.kind === "headset" ? 0 : 1
        }
        readonly property real nameFull: profileName.implicitWidth
        readonly property real nameMin: Math.min(nameFull, probeName.implicitWidth)
        // The seated players in seat order (Input.players, RUY-121); player 1's chip stands for the active
        // profile, the other players follow the name, at most three (four seats). RUY-629.
        readonly property var seated: Input.players.slice().sort((a, b) => a.slot - b.slot)
        readonly property var firstSeat: seated.find(p => p.slot === 1) ?? null
        readonly property var otherPlayers: seated.filter(p => p.slot !== 1).slice(0, 3)
        readonly property bool manyPlayers: seated.length >= 2
        // The glyph that says that nothing can be heard, with its gap: while it lasts it is always there (RUY-1626).
        readonly property real silentWidth: Audio.silent ? silentGlyph.width + Theme.spaceL * root.u : 0
        // That glyph, the avatar, clock and the gap between them, and the other players' chips while they show.
        readonly property real fixedWidth: silentWidth + (Theme.statusAvatarSize + Theme.spaceL) * root.u + probeClock.implicitWidth + (showsPlayers ? playersWidth : 0)
        // How many chips fit, whether the "N more" chip has to drop its words to fit (T-301), and whether the name and the
        // other players have a place.
        readonly property var fit: overHub ? fitOverHub(fitTray(), hubRoom) : fitTray()
        readonly property bool showsName: fit.name
        readonly property bool showsPlayers: fit.players
        readonly property int chipCount: fit.chips
        readonly property bool moreCompact: fit.compact
        // The pill stops growing here however much room there is (T-312): the name elides.
        readonly property real nameCap: 220 * root.u
        readonly property real nameWidth: Math.max(nameMin, Math.min(nameFull, nameCap,
                                                                           (overHub ? Math.min(room, hubRoom - hubGlyphs.widthOf(true, true)) : room) - fixedWidth - Theme.spaceS * root.u
                                                                           - (fit.battery ? batteryWidth(chipCount, moreCompact) : 0)))

        // Probes of the real fonts, never shown: a chip is budgeted with its percentage in the widest
        // digit (`Theme.widestDigits`) for its number of digits, the "+N" and the clock the same, and the name's minimum
        // is six wide letters, so the budget only errs on the side of fewer chips. The "N more" chip is measured by
        // itself (same component, in the translated language), at one and at two digits.
        Text { id: probePercent1; visible: false; text: Theme.widestDigits("0%"); font.pixelSize: Theme.typeBody * root.u }
        Text { id: probePercent2; visible: false; text: Theme.widestDigits("00%"); font.pixelSize: Theme.typeBody * root.u }
        Text { id: probePercent3; visible: false; text: Theme.widestDigits("000%"); font.pixelSize: Theme.typeBody * root.u }
        BatteryMore { id: probeMore1; visible: false; count: 4; u: root.u }
        BatteryMore { id: probeMore2; visible: false; count: 44; u: root.u }
        BatteryMore { id: probeCompact1; visible: false; count: 4; compact: true; u: root.u }
        BatteryMore { id: probeCompact2; visible: false; count: 44; compact: true; u: root.u }
        Text { id: probeName; visible: false; text: "nnnnnn"; font.pixelSize: Theme.typeBody * root.u }
        Text { id: probeClock; visible: false; text: Theme.widestDigits(clock.text); font: clock.font }
        Icon { id: iconProbe; visible: false; name: "battery_full"; u: root.u }

        function chipBudget(device) {
            const text = device.percent >= 100 ? probePercent3 : device.percent >= 10 ? probePercent2 : probePercent1
            return 2 * iconProbe.width + 2 * Theme.spaceXs * root.u + text.implicitWidth
        }
        // The width of the battery group with `n` chips and an "N more" chip for the rest (without its
        // words when `compact`), with its gap to the profile.
        function batteryWidth(n, compact) {
            const all = statusTray.batteryDevices
            if (all.length === 0)
                return 0
            let w = 0
            for (let i = 0; i < n; ++i)
                w += chipBudget(all[i]) + (i > 0 ? Theme.spaceM * root.u : 0)
            if (all.length > n) {   // the "N more" chip for the rest
                const two = all.length - n >= 10
                const probe = compact ? (two ? probeCompact2 : probeCompact1) : (two ? probeMore2 : probeMore1)
                w += (n > 0 ? Theme.spaceM * root.u : 0) + probe.implicitWidth
            }
            return w + Theme.spaceL * root.u
        }
        // What fits in the room, best first: everything, then without the name, then without the other players too. Each
        // time the most chips that fit with the "N more" chip: at least one if it fits in any form, first with the words
        // "N more", then without them; if none fits, the "N more" chip alone, with its words if they fit, else without.
        function fitTray() {
            for (const [name, players] of [[true, true], [false, true], [false, false]]) {
                const rest = room - trayWidth({ clock: true, avatar: true, name: name, players: players })
                const form = batteryForms().find(f => batteryWidth(f.chips, f.compact) <= rest + 0.5)
                if (form)
                    return Object.assign({ battery: true, name: name, players: players }, whole, form)
            }
            return Object.assign({ battery: true, name: false, players: false }, whole, { chips: 0, compact: true })
        }
        // Over the Hub (04 §5.11): what a page shows and the two glyphs, less what the panel leaves no room for. First the battery
        // chips go, down to none, then the name, the other players, the network's glyph, the muted microphone's (nothing
        // else on the screen says it) and the avatar; with no room for the clock there is no tray.
        function fitOverHub(page, most) {
            const forms = batteryForms()
            const from = forms.findIndex(f => f.chips === page.chips && f.compact === page.compact)
            const tries = forms.slice(Math.max(0, from)).map(f => Object.assign({}, page, f))
            let left = Object.assign({}, page, { battery: false, chips: 0 })
            tries.push(left)
            for (const item of ["name", "players", "network", "mic", "avatar"]) {
                left = Object.assign({}, left, { [item]: false })
                tries.push(left)
            }
            return tries.find(f => trayWidth(f) <= most + 0.5) ?? Object.assign({}, left, { clock: false })
        }
        readonly property var whole: ({ clock: true, avatar: true, network: true, mic: true })
        // The battery group's forms, best first.
        function batteryForms() {
            const most = Math.min(statusTray.batteryDevices.length, Batteries.chips.length)
            const counts = Array.from({ length: most }, (_, i) => most - i)
            return counts.map(n => ({ chips: n, compact: false })).concat(counts.map(n => ({ chips: n, compact: true })),
                                                                          [{ chips: 0, compact: false }, { chips: 0, compact: true }])
        }
        // How wide the tray is with what `form` shows (`network` and `mic` only over the Hub), the name at its shortest.
        function trayWidth(form) {
            return silentWidth + probeClock.implicitWidth + (form.avatar ? (Theme.statusAvatarSize + Theme.spaceL) * root.u : 0)
                   + (form.name ? Theme.spaceS * root.u + nameMin : 0) + (form.players ? playersWidth : 0)
                   + (form.battery ? batteryWidth(form.chips, form.compact) : 0) + hubGlyphs.widthOf(form.network, form.mic)
        }

        // What leads the tray over the Hub. Outside its width: the tray keeps its place.
        HubTrayGlyphs {
            id: hubGlyphs
            visible: statusTray.overHub && (showNetwork || (showMic && micMuted))
            showNetwork: statusTray.fit.network ?? false
            showMic: statusTray.fit.mic ?? false
            anchors { right: statusRow.left; rightMargin: gap; verticalCenter: parent.verticalCenter }
            u: root.u
        }

        // The tray's items, each in its own ink and its own layer for the glyph halo (busy art under it, 04 §5.5).
        Row {
            id: statusRow
            objectName: "statusRow"
            anchors.verticalCenter: parent.verticalCenter
            spacing: Theme.spaceL * root.u

            // No output, muted, or the volume is 0: on every page and over the Hub for as long as it lasts (RUY-1626).
            Icon {
                id: silentGlyph
                objectName: "traySilent"
                visible: Audio.silent
                anchors.verticalCenter: parent.verticalCenter
                layer.enabled: silentInk.halo
                layer.effect: GlyphHalo {
                    u: root.u
                    haloColor: silentInk.haloColor
                }
                u: root.u
                name: "volume_off"
                color: silentInk.color
                Accessible.role: Accessible.StaticText
                Accessible.name: Audio.noOutput ? qsTr("No sound output") : Audio.muted ? qsTr("Muted") : qsTr("The volume is 0")
            }

            // The battery of each wireless device (Batteries, UPower behind it), lowest first: up to
            // three chips and a "+N" for the rest; nothing without a device that needs one (T-223).
            Row {
                id: batteryStatus
                objectName: "batteryStatus"
                visible: statusTray.batteryDevices.length > 0 && statusTray.fit.battery
                spacing: Theme.spaceM * root.u
                anchors.verticalCenter: parent.verticalCenter
                layer.enabled: batteryInk.halo
                layer.effect: GlyphHalo {
                    u: root.u
                    haloColor: batteryInk.haloColor
                }
                // The ids, not the entries: the delegates are kept while a level changes.
                readonly property var chipIds: statusTray.batteryDevices.slice(0, statusTray.chipCount).map(d => d.id)
                readonly property var overflow: statusTray.batteryDevices.slice(statusTray.chipCount)
                Repeater {
                    model: batteryStatus.chipIds
                    BatteryChip {
                        required property string modelData
                        objectName: "batteryChip_" + modelData
                        deviceId: modelData
                        u: root.u
                        ink: batteryInk.color
                        warningInk: batteryInk.warningColor
                    }
                }
                // The devices without a chip of their own: one chip the pad can reach (Right from the last
                // nav pill); Accept lists them (BatteryListModal).
                BatteryMore {
                    id: batteryMore
                    objectName: "batteryMore"
                    visible: batteryStatus.overflow.length > 0
                    enabled: root.navShown && !systemPanel.open && !batteryList.shown
                    anchors.verticalCenter: parent.verticalCenter
                    u: root.u
                    count: batteryStatus.overflow.length
                    compact: statusTray.moreCompact
                    devices: batteryStatus.overflow
                    ink: batteryInk.color
                    onActivated: batteryList.open()
                    onLeftRequested: {           // back to the bell, the nav's last pill, at the tray's left
                        Sfx.navigate()
                        sectionNav.currentIndex = sectionNav.keys.length - 1
                        sectionNav.forceActiveFocus()
                    }
                    onDownRequested: { Sfx.navigate(); root.leaveNavDown() }
                    onBackRequested: {
                        if (root.pageOpen) {
                            Sfx.back()
                            root.closePage()
                        }
                    }
                    onStepRequested: direction => root.stepSection(direction)
                    // Lost with the chip (nothing hidden any more): the focus goes to the nav, not nowhere.
                    onActiveFocusChanged: if (!activeFocus) Qt.callLater(root.rescueFocus)
                    onVisibleChanged: if (!visible && activeFocus) Qt.callLater(root.rescueFocus)   // a hidden item keeps the focus
                }
            }
            // The profile: the first seat's avatar, its name and the other players' avatars, one item of the bar.
            Row {
                id: profileGroup
                objectName: "profileGroup"
                visible: statusTray.fit.avatar
                spacing: Theme.spaceS * root.u
                anchors.verticalCenter: parent.verticalCenter
                layer.enabled: profileInk.halo
                layer.effect: GlyphHalo {
                    u: root.u
                    haloColor: profileInk.haloColor
                }
                PlayerChip {
                    objectName: "playerChip_1"
                    anchors.verticalCenter: parent.verticalCenter
                    u: root.u
                    profileId: statusTray.firstSeat ? statusTray.firstSeat.profile : Profiles.activeProfile
                    slot: 1
                    held: statusTray.firstSeat ? statusTray.firstSeat.held === true : false
                    showNumber: statusTray.manyPlayers
                    ring: profileInk.color
                }
                Text {
                    id: profileName
                    objectName: "activeProfileName"
                    visible: statusTray.showsName
                    anchors.verticalCenter: parent.verticalCenter
                    textFormat: Text.PlainText
                    text: Profiles.active.name ?? ""
                    width: Math.min(implicitWidth, statusTray.nameWidth)   // the full name unless the room is short
                    elide: Text.ElideRight
                    color: profileInk.color
                    font.pixelSize: Theme.typeBody * root.u
                }
                Repeater {
                    model: statusTray.showsPlayers ? statusTray.otherPlayers : []
                    PlayerChip {
                        required property var modelData
                        objectName: "playerChip_" + modelData.slot
                        u: root.u
                        profileId: modelData.profile
                        slot: modelData.slot
                        held: modelData.held === true
                        showNumber: statusTray.manyPlayers
                        ring: profileInk.color
                    }
                }
            }
            Text {
                id: clock
                anchors.verticalCenter: parent.verticalCenter
                color: clockInk.color
                layer.enabled: clockInk.halo
                layer.effect: GlyphHalo {
                    u: root.u
                    haloColor: clockInk.haloColor
                }
                font.pixelSize: Theme.typeHeadline * root.u
                font.weight: Theme.weightDemiBold
                objectName: "statusClock"
                text: TimeZone.clockText     // the console's time zone (T-213), ticking in the singleton
            }
        }
    }

    // App items (addApp): above home and pages, below the toasts, modals and overlay.
    Item {
        id: appLayer
        objectName: "appLayer"
        anchors.fill: parent
        z: 5
        visible: root.appOpen
    }

    // The page on top has finished its slide and fade (or no page is open): a popped page waits
    // for this before it is destroyed, so tearing it down (a Store grid) does not cost a frame of
    // the glide of the page that replaces it (T-349).
    function topSettled() {
        return slots.length === 0 || slots[slots.length - 1].settled
    }
    // Popped slots that are not destroyed yet (closePage adds them, reap() removes them).
    property var closingSlots: []
    function reapClosed() {
        for (const s of closingSlots)
            s.reapIfDone()
    }
    onSlotsChanged: Qt.callLater(reapClosed)

    // The probe of how long a page takes to open (T-349): one log line per page open.
    PageProbe {
        id: pageProbe
        objectName: "pageProbe"
        window: root.Window.window
    }

    // One per stack entry. The top slot is shown and enabled (it fades and slides in while
    // the shelf slides out); lower ones stay alive but hidden and disabled, so their state is
    // kept. A popped slot fades out, waits until the page on top has settled and one more frame
    // is on screen, then is destroyed (at once if the window showed no frame while it closed).
    Component {
        id: pageSlot
        FocusScope {
            id: slot
            objectName: "pageSlot_" + key

            property string key
            property Item page
            property bool shown: false
            property bool closing: false
            property bool reaped: false
            property bool reapPending: false
            // The window has shown a frame since `closing` was set (T-460).
            property bool framesWhileClosing: false
            property Item savedFocus: null
            // Shown and at rest: the fade-in and the slide have ended.
            readonly property bool settled: shown && opacity === 1 && (slid === 0 || standing)
            // Behind the page, in L0: fades with it and does not slide (Page.ground).
            readonly property Item ground: Item {
                parent: pageGrounds
                anchors.fill: parent
                opacity: slot.opacity
                visible: opacity > 0
            }

            anchors.fill: parent
            opacity: shown ? 1 : 0
            visible: shown || opacity > 0
            enabled: shown
            Behavior on opacity { NumberAnimation { duration: Theme.pageMs; easing.type: Easing.Bezier; easing.bezierCurve: Theme.easeSnap } }
            property real slid: shown ? 0 : Theme.pageSlide * root.u
            Behavior on slid { NumberAnimation { duration: Theme.pageMs; easing.type: Easing.Bezier; easing.bezierCurve: Theme.easeSnap } }
            // It fades where it stands: a cover flies to it or from it (CoverMove). Until it comes or goes the next time.
            property bool standing: false
            property bool withCover: false      // a cover brought it in, this time
            property real kept: 1               // how much of its page showed when another page covered it in the middle of a flight
            onShownChanged: {
                withCover = false
                kept = shown ? 1 : coverMove.opacityOf(page, 1)
            }
            transform: Translate { x: slot.standing ? 0 : slot.slid }
            onOpacityChanged: reapIfDone()
            onClosingChanged: reapIfDone()
            onSettledChanged: {
                if (!settled)
                    return
                pageProbe.settled(key)
                root.reapClosed()
            }

            // A page popped before its fade-in has progressed is already at opacity 0.
            // The wait for one more frame keeps the teardown out of a glide that is on screen. A
            // window that has shown no frame since this slot began to close is not presenting (the
            // display is asleep: not one frameSwapped in a whole `shots` test, T-460) and update()
            // brings none either: there is nothing to protect, so the slot goes at once.
            function reapIfDone() {
                if (!closing || opacity !== 0 || reaped || reapPending || !root.topSettled())
                    return
                const win = slot.Window.window
                if (!win || !framesWhileClosing) {
                    reap()
                    return
                }
                reapPending = true
                win.update()                 // a still screen draws no frame by itself
            }
            function reap() {
                if (reaped)
                    return
                reaped = true
                root.slotCount -= 1
                root.closingSlots = root.closingSlots.filter(s => s !== slot)
                destroy()
            }
            // Frames shown while closing tell that the window presents. Once the reap is pending, the
            // frame with the settled page on top is on screen: now the popped page goes.
            Connections {
                target: slot.closing && !slot.reaped ? slot.Window.window : null
                function onFrameSwapped() {
                    slot.framesWhileClosing = true
                    if (slot.reapPending)
                        slot.reap()
                }
            }

            // Disabling a slot drops its focus, so the focused item is noted when a page
            // is pushed over it and given focus again when it is on top once more.
            function rememberFocus() {
                const f = root.playersItem()
                let p = f
                while (p && p !== page)
                    p = p.parent
                savedFocus = p ? f : null
            }
            function restoreFocus() {
                if (savedFocus && savedFocus.enabled && savedFocus.visible)
                    savedFocus.forceActiveFocus()
                else if (page)
                    page.forceActiveFocus()
                savedFocus = null
            }
        }
    }

    // Pages parent their modals (PinPad, TextEntry) here: full screen, above pages and toasts,
    // below the picker and the Guide overlay.
    ModalLayer {
        id: modalLayer
        objectName: "modalLayer"
        readonly property bool shadeOnBand: true    // sheets, menus and pickers may reach the band (04 §2 "Hint shade")
        anchors.fill: parent
        // Raised above the Hub (z 20) and its tray while "Who's playing?" or the Options menu of one of its apps shows over it.
        z: systemPanel.open && (whosPlaying.visible || (optionsMenu.visible && root.optionsSurface === "hub")) ? 21 : 15
        glassSource: root.pageArtRaw ? null : l0          // the layer the glass sheets of the picker modals blur
        covered: root.overlayUp()
    }

    // The Options menu (02 §1.7): one for every surface, in the modal layer.
    OptionsMenu {
        id: optionsMenu
        objectName: "optionsMenu"
        parent: modalLayer
        width: parent ? parent.width : 0
        height: parent ? parent.height : 0
        u: root.u
        marginX: root.marginX
        marginY: root.marginY
        contentTop: root.homeTop
        onActivated: id => root.runOption(root.optionsSurface, root.optionsItemId, id)
        onClosed: {
            root.optionsOn = false
            heroBlock.anchoredItem = null
            // The menu returns the focus to the item only while that can take it; still holding it means the item (or its
            // row) is gone, and the page it came from takes the focus back by its own rule (a Settings pane settles on
            // the row now at that place).
            if (optionsMenu.activeFocus && root.optionsPage)
                root.optionsPage.forceActiveFocus()
            else if (optionsMenu.activeFocus && root.optionsSurface === "hub" && systemPanel.open)
                systemPanel.takeFocus()         // on the row now at that place, else the bar
        }
    }
    // Uninstall… (the Options menu's row and the app page's button): the one dialog, in the modal layer.
    UninstallConfirm {
        id: uninstallConfirm
        objectName: "uninstallConfirm"
        parent: modalLayer
        width: parent ? parent.width : 0
        height: parent ? parent.height : 0
        u: root.u
        onStarted: (appId, deleteData, context) => root.uninstallStarted(appId, context)
        onFinished: (appId, status) => root.uninstallFinished(appId, status)
        onRollbackStarted: (appId, name, version) => root.rollbackStarted(appId, name, version)
        onRollbackFinished: (appId, status) => root.rollbackFinished(appId, status)
    }

    // The ROM door's cards (RUY-1736, RUY-1738, ADR-048 A11.3, A12.4): a manager app's delete request and an app's ROM
    // access request are asked over that app, only while it is the app in front. The host is read in one place each: the input route, the hint bar, focusCurrent()
    // and modalShown().
    RomDoorHost {
        id: romDoor
        objectName: "romDoor"
        parent: modalLayer
        width: parent ? parent.width : 0
        height: parent ? parent.height : 0
        u: root.u
        frontApp: root.romDoorApp
        canShowFor: appId => root.romDoorFront(appId)
        titleOf: appId => root.titleOfApp(appId)
        // The default app picker's Store row (RUY-1818): the shell comes in front of the app that asked, then the page.
        onStoreRequested: (system, systemName) => {
            if (root.appOpen)
                root.sendAppsHome()
            root.openPage("storeSystem", { system: system, systemName: systemName })
        }
        // The card went away: the focus goes back to the app (or what is on top now) unless something took it
        // (the Hub, another modal).
        onReleased: root.cardReleased(romDoor, null)
        // "Still starting" never takes the keys from a card over the splash (RUY-1940): its count pauses while a card
        // is up and starts afresh after it. Once the splash says it, a card that comes leaves it as it is.
        onShownChanged: {
            if (!root.launchState || root.launchState.slow)
                return
            if (shown)
                launchStillTimer.stop()
            else
                launchStillTimer.restart()
        }
    }
    // The card about a drive with games that is ejected or was pulled (RUY-2297, 02 §1.12): over the app in front, Home or a page.
    DriveLeaveCard {
        id: driveLeave
        objectName: "driveLeave"
        parent: modalLayer
        width: parent ? parent.width : 0
        height: parent ? parent.height : 0
        u: root.u
        canShow: root.signedIn && !root.setupActive && !root.launching && !thermalPolicy.noticeShown && root.frontUncovered() && !root.modalShown(driveLeave)
        titleOf: appId => root.titleOfApp(appId)
        onReleased: target => root.cardReleased(driveLeave, target)
    }
    Connections {
        target: GameDriveAway
        function onCloseAsked(instances) { root.closeForDrive(instances) }
    }
    // The card over what is in front that has the keys: the ROM door's or the drive's, never both; else null. A function: a card
    // that goes away says so before a binding on its `shown` has followed.
    function frontCard() {
        return romDoor.shown ? romDoor : driveLeave.shown ? driveLeave : null
    }
    // One of them went away: the focus goes to `target` (what had it before the card) or to what is on top now, unless something took it.
    function cardReleased(card, target) {
        const w = Window.window
        const f = w ? w.activeFocusItem : null
        if (!systemPanel.open && (f === null || f === root || (w && f === w.contentItem) || hasAncestor(f, card)))
            focusCurrent(appOpen || hasAncestor(target, systemPanel) ? null : target)
    }
    // The app in front for the ROM door (RUY-1770, RUY-1940): { appId, instance }, or null for none.
    //   - During a launch, the app being launched, once Session1 answered "ok" with its instance (a ROM's: once
    //     Session1's record of that instance names the app, launchFollowsRecord); the splash is its, and the player's
    //     own Play is the act consent follows (ADR-048 A11.4). Nothing else is in front meanwhile.
    //   - Otherwise the app whose own window is in front for the signed-in profile, by the instance Session1 named for
    //     the window's process (a window that only calls itself by an app id gets no card: it could name itself after
    //     the ROM Manager). The window that ended a launch keeps that launch's app (`launched`) while its own instance
    //     is still asked, so a card over the splash stays up through the handover.
    // Only who is in front: the Hub or a modal over it, and the freeze the Hub brings (pauseGamesInHub), do not change
    // it, so RomDoorHost's choice of request (and the card's read) stays put.
    readonly property var romDoorRun: {
        if (!signedIn)
            return null
        const st = launchState
        if (st) {
            if (!st.ok || st.instance === "" || st.appId === "" || !appShownTo(st.profile))
                return null
            if (st.item === "")
                return { appId: st.appId, instance: st.instance }
            const run = Session.running.find(r => r.instance === st.instance)
            return run ? { appId: run.appId, instance: run.instance } : null
        }
        if (!appOpen || !focusedApp)
            return null
        const record = recordOf(focusedApp)
        if (!record)
            return null
        if (record.instance === "")
            return record.pending ? record.launched : null
        const front = quickMenuApp
        return front && front.instance === record.instance ? { appId: front.appId, instance: front.instance } : null
    }
    readonly property string romDoorApp: romDoorRun ? romDoorRun.appId : ""
    // The front-app rule of the ROM door (RUY-1736; a manager's Play too, RUY-1416): a request of `appId` is shown (a
    // play: started) only while that app is `romDoorApp`, not frozen, and no Hub, "Who's playing?", resolution or
    // power question, screen saver, close screen and no other modal is over it. A launch splash holds every request
    // but its own app's (romDoorRun names no other app meanwhile, RUY-1940).
    function romDoorFront(appId) {
        const run = romDoorRun
        return appId !== "" && run !== null && appId === run.appId
            && !Session.running.some(r => r.instance === run.instance && r.frozen === true)
            && frontUncovered() && !modalShown(romDoor)
    }
    // No Hub, "Who's playing?", resolution or power question, screen saver or close screen is over what is in front.
    function frontUncovered() {
        return !overlayUp() && !IdleClock.covered && !trialAsks() && !powerConfirm.shown && !closingScreen
    }
    // A manager app's RomsManage.Play (RUY-1416): no card; the one Play decision (playGame) starts the game, and with
    // nothing chosen its Play with picker opens over the shell (the app goes behind Home; Back gives it the front again).
    // Only the app in front may start one, by the ROM door's front-app rule (consent follows a player act): an app
    // behind a game or Home, under the Hub, or under a covered screen is answered failed. The shell's own Play of a ROM
    // (acceptItem, RUY-1703; app "") is read and decided here too, so there is one at a time: it goes on only while the
    // player is still where Accept was pressed (`stillAt`).
    ManagePlay {
        id: managePlay
        objectName: "managePlay"
        parent: modalLayer
        width: parent ? parent.width : 0
        height: parent ? parent.height : 0
        u: root.u
        play: (itemId, playWith, openPicker) => root.playGame(itemId, playWith, openPicker)
        // Never during a launch, its own app's included.
        canStart: appId => !root.launching && root.romDoorFront(appId)
        placeNow: () => root.playersPlace()
        canGoOn: place => !root.launching && root.stillAt(place)
        toFront: () => {
            if (root.appOpen)
                root.sendAppsHome()
        }
        backTo: appId => {
            const open = root.windowOf(appId)
            if (open)
                root.focusApp(open.item)
        }
        onStoreRequested: (system, systemName) => root.openPage("storeSystem", { system: system, systemName: systemName })
        onDetailsRequested: itemId => root.openPage("appDetail", { id: itemId })
    }
    // While it is open its rows follow the item's state and the note follows the Store.
    Binding {
        target: optionsMenu
        property: "rows"
        value: root.optionRows(root.optionsSurface, root.optionsItemId)
        when: optionsMenu.shown
        restoreMode: Binding.RestoreNone
    }
    Binding {
        target: optionsMenu
        property: "note"
        value: root.optionNote(root.optionsSurface, root.optionsItemId)
        when: optionsMenu.shown
        restoreMode: Binding.RestoreNone
    }

    // The devices behind the cluster's "N more" chip (T-301): a small modal in the modal layer.
    BatteryListModal {
        id: batteryList
        objectName: "batteryList"
        parent: modalLayer
        width: parent ? parent.width : 0
        height: parent ? parent.height : 0
        u: root.u
        devices: batteryStatus.overflow
        onClosed: Qt.callLater(root.rescueFocus)      // its return target may be gone (nothing is hidden any more)
    }

    // "Who's playing?" for a new controller (RUY-122, 02 §1.9): it opens on a pad with no player (one that
    // connects, presses or presses Guide) while a profile is signed in, and waits for the screen saver
    // and any other modal. A game behind it is paused (HubPause) and its route is "overlay". It closes
    // back to the Hub when the Hub is open, else to whatever is on top (the game resumes by itself).
    WhosPlaying {
        id: whosPlaying
        objectName: "whosPlaying"
        parent: modalLayer
        width: parent ? parent.width : 0
        height: parent ? parent.height : 0
        u: root.u
        marginX: root.marginX
        marginY: root.marginY
        allowed: root.signedIn && !root.setupActive
        blocked: guideHold.active || powerCard.shown || IdleClock.covered || root.trialAsks() || thermalPolicy.noticeShown || powerConfirm.shown || root.launching || root.closingScreen
                 || root.modalShown(whosPlaying)
        overGame: root.appInFront
        gameName: root.quickMenuApp ? root.quickMenuApp.title : ""
        gameInstance: root.quickMenuApp ? root.quickMenuApp.instance : ""
        blurSource: overGame ? appLayer : l0
        // Player 1's pad went while it was open: the lost-pad Hub opens now, before the prompt hides, so the
        // game stays frozen (no Thaw between the two) and the Hub has the focus.
        onAboutToClose: {
            const pending = root.lostPadHubPending
            root.lostPadHubPending = false
            if (pending && root.player1Held && root.signedIn && root.appOpen && root.focusedApp !== null
                    && !systemPanel.open)
                root.openLostPadHub()
        }
        onClosed: target => root.giveBack(target)
    }

    // "Keep this resolution?" (T-198): above the hint bar and every other modal.
    ModeConfirm {
        id: modeConfirm
        objectName: "modeConfirm"
        anchors.fill: parent
        z: 40
        u: root.u
        onClosed: target => root.giveBack(target)
    }

    // "Do you hear the sound?" (RUY-1626), at the same place.
    OutputConfirm {
        id: outputConfirm
        objectName: "outputConfirm"
        shown: Audio.outputPending && root.signedIn
        anchors.fill: parent
        z: 40
        u: root.u
        onClosed: target => root.giveBack(target)
    }

    // The screen saver and the dark screen (T-202): above everything, the OSD and the dialogs too.
    ScreenSaver {
        id: screenSaver
        objectName: "screenSaver"
        anchors.fill: parent
        z: 100
        u: root.u
    }

    // Toasts sit above pages and above every modal and sheet (highest today: thermal, z 26), so an answer to a
    // modal's action is never dimmed; they never take focus. Below the volume OSD (30), the mode confirm and the saver.
    ToastLayer {
        id: toasts
        objectName: "toastLayer"
        anchors.fill: parent
        z: 29
        u: root.u
        marginX: root.marginX
        marginY: root.marginY
        underTray: !compact || systemPanel.visible
        // Above the hint shade where there is one. Its resting place, not `hintShade.y`: a card's open and close must not
        // move cards in and out of the stack.
        clearBottom: hintShade.visible ? Theme.shadeTop(height, root.u) : height - root.marginY
    }

    // The hint bar (04 §5): one instance above everything, saying what the buttons do on the
    // screen on top. Pages supply their own (`Page.hints`); modals and the Guide overlay are
    // decided here. Hidden while an app is focused (the app owns the screen), never focusable.
    readonly property Item activeItem: root.Window.window ? root.Window.window.activeFocusItem : null
    function hasAncestor(item, ancestor) {
        for (let p = item; p; p = p.parent) {
            if (p === ancestor)
                return true
        }
        return false
    }
    // A modal in the modal layer may say what its buttons do: the nearest ancestor of the focused
    // item (up to the layer) with a `modalHints` list (WallpaperPicker, ZonePicker). Others: B Cancel.
    function modalHintsOf(item) {
        for (let p = item; p && p !== modalLayer; p = p.parent) {
            if (p.modalHints !== undefined)
                return p.modalHints
        }
        return [{ action: "back", text: qsTr("Cancel") }]
    }
    // Whether what has the focus may take it down to the hint band (04 §2 "Hint shade"): the nearest item around it that
    // declares `shadeOnBand` (a page, a modal, a card, Home's hero) says so; with the focus outside them all, the page does.
    readonly property bool shadeEndsOnBand: {
        if (systemPanel.open)
            return true
        for (let p = activeItem; p; p = p.parent) {
            if (p.shadeOnBand !== undefined)
                return p.shadeOnBand
        }
        return pageOpen && slots.length > 0 && (slots[slots.length - 1].page?.shadeOnBand ?? false)
    }

    // The hint bar shows what the screen on top declares through the one resolver (ADR-054, ControlState.resolveHints):
    // a page, a row or a modal declares `hints` and `dimmed`, never a filtered copy.
    // While Guide's ring shows nothing else can be pressed, so there are none.
    readonly property var hintList: guideRing ? [] : ControlState.resolveHints(activeItem, declaredHints)
    // A hold leads to the power card: not over the closing screen, not where the card is open already (over its question it
    // cancels that, 02 §1.4b), and not when there is nothing to choose.
    readonly property bool holdOpensCard: !closingScreen && (!powerCard.shown || powerConfirm.shown) && powerCard.rows.length > 0
    // The ring says so.
    readonly property bool guideRing: guideHold.ringShown && holdOpensCard
    // What the screen on top declares, before the resolver.
    readonly property var declaredHints: {
        if (modeConfirm.shown)
            return modeConfirm.modalHints
        if (outputConfirm.shown)
            return outputConfirm.modalHints
        if (whosPlaying.shown)              // over the Hub and over a game too (RUY-122)
            return whosPlaying.modalHints
        if (powerCard.shown)
            return powerConfirm.shown ? powerConfirm.modalHints : powerCard.modalHints
        if (hubOptionsOn)
            return optionsMenu.modalHints
        if (systemPanel.open)
            return systemPanel.hints
        if (powerConfirm.shown)           // the centre's Restart now asks here (RUY-413)
            return powerConfirm.modalHints
        if (frontCard())
            return frontCard().modalHints
        if (launching || closingScreen)
            return launchSplash.hints
        if (appOpen)
            return []
        const keyboard = activeItem as TextEntry     // Back deletes a letter or cancels: the keyboard says which
        if (keyboard)
            return keyboard.entryHints
        if (hasAncestor(activeItem, modalLayer))
            return modalHintsOf(activeItem)
        if (hasAncestor(activeItem, pinPadInPicker))
            return pinPadInPicker.modalHints
        if (!signedIn)
            return setupActive ? setup.hints : [{ action: "accept", text: qsTr("Select") }]
        if (batteryMore.activeFocus)   // the tray's item opens something (04 §5.5)
            return [{ action: "accept", text: qsTr("Open") },
                    { actions: ["tabPrev", "tabNext"], text: qsTr("Sections") }]
        if (pageOpen) {     // slots and pageStack are updated one after the other
            const top = slots.length > 0 ? slots[slots.length - 1].page : null
            if (!top)
                return []
            const own = top.hints ?? []
            // A page of one controller draws that pad's glyphs (RUY-41).
            return (top.glyphFamily ?? "") === "" ? own
                : own.map(h => Object.assign({ family: top.glyphFamily, confirmMode: top.glyphConfirmMode }, h))
        }
        // Accept on a card of Home's rows starts the item (resumes it while it runs), like a card grid (RUY-1337); on the
        // hero's pills it chooses between Play and Details. While Home is being read the hero has neither.
        const sections = { actions: ["tabPrev", "tabNext"], text: qsTr("Sections") }
        if (homeBlank && !homeEmpty && heroBlock.activeFocus)
            return [sections]
        if (homeColumn.reorder)
            return homeColumn.reorder.hints
        if (homeColumn.activeFocus && homeColumn.onTitle)       // a row's title has only its menu
            return [{ action: "accept", text: qsTr("Options") }, sections]
        const accept = { action: "accept", text: !homeColumn.activeFocus ? qsTr("Select") : heroRunning ? qsTr("Resume") : qsTr("Open", "Hint: A on a game or app card: it starts, or its game page opens") }
        if (homeOptionsAvailable) {
            return [accept,
                    { action: "options", text: qsTr("Options") },
                    sections]
        }
        return [accept, sections]
    }
    readonly property PinPad pinPadInPicker: picker.pinPadItem

    // The hint shade (owner, lead-27; RuyaKit's HintShade since RUY-1568): the gradient under the hint bar (and
    // the version tag) and above pages and modals, so content fades out above the hints.
    HintShade {
        id: hintShade
        objectName: "hintShade"
        z: 29.5
        u: root.u
        marginY: root.marginY
        rise: root.shadeEndsOnBand ? 0 : Theme.shadeRise(root.u)
        Behavior on rise { NumberAnimation { duration: Theme.overlayMs; easing.type: Easing.Bezier; easing.bezierCurve: Theme.easeSnap } }
        hintBar: hintBar
    }

    // The focused card's full name, on the pages with a grid of covers (04 §5.13).
    FocusedName {
        objectName: "focusedName"
        z: 30
        u: root.u
        marginX: root.marginX
        hintBar: hintBar
        // Not while a cover flies back: the page that leaves still shows there. It is back at the landing, like the card's ring.
        readonly property Page page: root.slots.length > 0 && !coverMove.flying ? root.slots[root.slots.length - 1].page : null
        fullName: page?.focusedName ?? ""
        lead: page?.focusedLead ?? ""
        leadTail: page?.focusedLeadTail ?? ""
    }

    HintBar {
        id: hintBar
        objectName: "hintBar"
        z: 30
        x: root.marginX
        y: root.height - root.marginY - height
        u: root.u
        hints: root.hintList
        // The power card over a game: its picture is as bright as it likes (04 §5.14).
        dark: powerCard.shown && !powerConfirm.shown && (root.appOpen || root.launching)
        enabled: false
    }

    // What the launch splash is about: { launch, close }, a launch before a closing game. It keeps the last one while it fades
    // out: its picture, its words and the shade under them go with it, not before it (RUY-2228).
    readonly property var splashNow: launchState || closeState ? { launch: launchState, close: launchState ? null : closeState } : null
    property var splashLast: null
    onSplashNowChanged: if (splashNow) splashLast = splashNow
    readonly property var splashOf: splashNow ?? (launchSplash.visible ? splashLast : null)

    // The launch splash (T-147): over home, pages and the app layer until the app's first window.
    LaunchSplash {
        id: launchSplash
        objectName: "launchSplash"
        anchors.fill: parent
        z: 6
        u: root.u
        readonly property var launch: root.splashOf?.launch ?? null
        readonly property var close: root.splashOf?.close ?? null
        readonly property var game: launch ?? close
        shown: root.launching || root.closingScreen
        closing: close !== null
        stuck: close !== null && close.stuck && !close.killing
        killing: close?.killing ?? false
        // A ROM's splash is the game's, never its app's art (title and picture are the ROM's).
        appId: launch && launch.item !== "" ? "" : (game?.appId ?? "")
        title: game?.title ?? ""
        pixelArt: game?.pixelArt ?? false
        picture: game?.picture ?? ""
        started: launch?.ok ?? false
        slow: launch?.slow ?? false
        onCloseRequested: {
            const instance = root.launchState ? root.launchState.instance : ""
            if (instance !== "")
                Session.stop(instance)
            root.endLaunch(true)
        }
        onForceQuitRequested: root.forceQuit()
        onWaitRequested: {                      // Wait at Home: the card says Closing until the end
            GameDriveAway.waitChosen(root.closeState?.instance ?? "")
            root.endClose()
        }
    }

    // The performance overlay (T-469): the Hub's switch for the signed-in profile, a game in front (not Home,
    // not a page: appOpen; not an app: frontIsGame, RUY-1856), and nothing covering it: not the Hub, the power card, the launch or closing splash, the screen
    // saver or the dark screen. Above the game, below the toasts; the right corner also gives way to a toast.
    PerformanceReadout {
        id: perfReadout
        objectName: "perfOverlay"
        anchors.fill: parent
        z: 7
        u: root.u
        marginX: root.marginX
        marginY: root.marginY
        shown: root.signedIn && DeviceSettings.performanceOverlayProfiles[Profiles.activeProfile] === true
               && root.appOpen && root.frontIsGame && !systemPanel.open && !powerCard.shown && !root.launching
               && !root.closingScreen && !IdleClock.covered
        rightBlocked: toasts.visibleCount > 0
    }

    // A deleted profile loses its overlay switch, so a profile created later with the same id starts with it off.
    Connections {
        target: Profiles
        function onDeleteFinished(id, status) {
            if (status === "ok")
                DeviceSettings.setPerformanceOverlay(id, false)
        }
    }

    // The quick menu (T-147; Guide opens it from Home, a page, a launch or over a running app; it
    // replaced the centred Guide card). (The image version is the always-on tag below and About; T-471 took it out of the Hub.)
    QuickMenu {
        id: systemPanel
        objectName: "systemPanel"
        z: 20
        u: root.u
        marginX: root.marginX
        marginY: root.marginY
        bottomReserve: hintBar.height + Theme.spaceM * root.u
        hasApp: root.quickMenuApp !== null
        apps: root.hubApps
        homeOffered: root.quickMenuApp !== null || (root.pageOpen && !root.launching && !root.closingScreen)
        optionsKey: root.hubOptionsOn ? root.optionsItemId : ""
        appKind: root.frontKind
        stepsAside: root.guideRing
        onSettledChanged: {
            if (settled)
                pageProbe.settled("hub")
        }

        onOpenChanged: {
            if (!open && pageProbe.pendingKey === "hub")
                pageProbe.cancel()              // closed before it settled (T-455)
            if (open) {
                optionsMenu.dismiss()           // Guide closes the Options menu and opens the Hub (02 §1.7)
                if (home.shown && !root.closingScreen && !root.launching)   // a splash or the closing screen has the focus: Home's place is known
                    root.rememberHomeFocus()
                if (!guideHold.active) {        // the press of Guide has asked already
                    Power.refresh()
                    RunningWork.refresh()
                }
                present()
            } else {
                optionsMenu.dismiss()    // the Hub's own goes with it
                root.focusCurrent()      // the app, else the page if one is open, else Home
            }
        }
        onCloseRequested: open = false
        onHomeRequested: root.sendAppsHome()
        onOptionsRequested: (id, item) => root.openOptions("hub", id, item, "listRow", null)
        onSwitchToRequested: appId => root.switchToApp(appId)
        onSettingsRequested: category => root.leaveHubTo("settings", { category: category })
        onNotificationActionRequested: (item, action) => root.runNotificationAction(item, action)
        onNotificationOpenRequested: item => root.goToAppOfNotification(item, "")
        onPowerRequested: action => root.choosePower(action)
    }

    // The gate of the power choices of the card and the Hub (the Power page has its own instance in the modal layer).
    // Above the Hub, below the volume OSD; the card gives way to it.
    PowerConfirm {
        id: powerConfirm
        objectName: "overlayPowerConfirm"
        anchors.fill: parent
        z: 25
        u: root.u
        onConfirmed: done => {
            // Over an app a Sleep ends under the Hub: with nothing over the game it would resume as the system goes to sleep
            // (RUY-1548). ruya-session freezes every app before the sleep (ADR-051), and the player wakes
            // to the Hub on its first row (Resume over a game), not on the row that slept.
            const overApp = root.appOpen && root.focusedApp !== null
            if (done !== "suspend")
                systemPanel.open = false
            else if (systemPanel.open)
                systemPanel.present()
            else if (powerCard.shown && overApp)
                systemPanel.open = true
            powerCard.close()
            if (done === "restart" && root.pendingRestartItem > 0)
                NotificationCentre.invoke(root.pendingRestartItem, "restart")   // the centre's Restart now (RUY-413)
            root.pendingRestartItem = 0
        }
        // Cancelled: back to the choices. (The dialog's own restore would land on a list
        // delegate that may be gone, so name the list.) A cancelled Restart now from the centre
        // leaves its item as it was; the focus goes back to the centre's row on its page (the dialog's own restore).
        onClosed: {
            if (powerCard.shown)
                powerCard.forceActiveFocus()
            else if (systemPanel.open)
                systemPanel.takeFocus()
            Qt.callLater(() => { if (!powerConfirm.shown) root.pendingRestartItem = 0 })
        }
    }

    // What a held Guide shows: above the Hub and every dialog of the shell, under the heat notice and the hints.
    GuideHoldLayer {
        objectName: "guideHoldLayer"
        anchors.fill: parent
        z: 25.5
        u: root.u
        ringX: powerCard.rowsX
        ringY: powerCard.ringY
        active: guideHold.active || powerCard.shown
        dims: !systemPanel.open && !optionsMenu.shown && !root.closingScreen && !powerConfirm.shown
        ringShown: root.guideRing
        ringProgress: guideHold.ringProgress
    }

    // The power card (02 §1.4b): what a held Guide opens, over everything the ring shows over.
    PowerCard {
        id: powerCard
        objectName: "powerCard"
        anchors.fill: parent
        z: 25.6
        u: root.u
        marginX: root.marginX
        canSwitch: root.signedIn && !root.setupActive
        covered: powerConfirm.shown
        overApp: root.appInFront && !root.launching && !root.guideOverRomDoor && !root.inDialog(returnTo)
        onChosen: id => root.choosePower(id)
        onEmptied: root.closePowerCard()
        onClosed: target => root.giveBack(target)
    }

    // What the console does about heat: a toast and fewer effects when hot, a notice, stopping the
    // apps and a power-off when critical. Above the overlay and its confirmation, below the volume OSD.
    ThermalPolicy {
        id: thermalPolicy
        objectName: "thermalPolicy"
        anchors.fill: parent
        z: 26
        u: root.u
        onNoticeClosed: target => root.giveBack(target)
    }

    // Always-on version tag: the update/rollback checks read it off the screen.
    Text {
        id: versionTag
        objectName: "versionTag"
        z: hintBar.z        // above the hint shade, as the hints are
        anchors { right: parent.right; bottom: parent.bottom; margins: root.marginY / 2 }
        text: root.version
        color: hintShade.dark ? Theme.inkLight : Theme.text
        font.pixelSize: Theme.typeMicro * root.u
        font.weight: Theme.weightDemiBold
    }

    Badge {
        objectName: "mockBadge"
        z: hintBar.z
        visible: Profiles.mock
        // Bottom right, left of the version tag: the hint bar owns the bottom left.
        anchors { right: versionTag.left; rightMargin: Theme.spaceS * root.u; verticalCenter: versionTag.verticalCenter }
        u: root.u
        kind: "warning"
        text: qsTr("mock services")
    }

    // The ambient bed behind Home and the menus (T-227): silent while an app is in front and while the
    // screen saver, the dark screen or sleep is up; see AmbientLoop.
    AmbientLoop {
        id: ambientBed
        objectName: "ambientBed"
        wanted: !root.appOpen && !IdleClock.covered
    }

    // A chosen sound theme that fails the checker is ignored (the bundled one plays); say so once.
    Connections {
        target: SoundThemes
        function onActiveChanged() {
            if (SoundThemes.selectedBroken)
                Notifications.show(qsTr("The chosen sound theme can't be used"), "warning", "", "", qsTr("The standard one plays instead."))
        }
    }

    // The start-up cue, once, when the first frame is on screen.
    Connections {
        id: startupCue
        target: root.Window.window
        enabled: SoundPlayer.startupCount === 0
        function onFrameSwapped() { SoundPlayer.startup() }
    }

    VolumeOsd {
        objectName: "volumeOsd"
        z: 30
        u: root.u
        marginX: root.marginX
        panelRight: systemPanel.open ? systemPanel.panelRight : 0
        marginY: root.marginY
    }
}
