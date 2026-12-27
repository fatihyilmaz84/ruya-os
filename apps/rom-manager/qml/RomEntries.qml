import QtQuick
import RuyaPlatform

// Entries as the door lists them (ListEntries, RUY-1409): the games of one system, which the system page reads, or another
// `filter` (the files that need a system, RUY-1872). It asks for
// pages of `pageSize` (the door's limit, 500: it answers no more than that, whatever the call asks) and keeps the rows
// it has as one list of records; the page puts them in its grid.
//
//   reload()    reads again what is loaded, page after page from offset 0, as many pages as are loaded (one call while
//               the system holds up to 500 games), and replaces the list when the last has come: at start, once the
//               EntriesChanged signals have been quiet for `quiet` ms, and by the page's Try again
//   loadMore()  the next page, when the last one was full
//
// Only the newest call counts: a reply to an older call is dropped (the library's rule, RomLibrary), so a slow answer
// never replaces a newer one, and a reload that starts supersedes the one before it. A page that arrives is added
// without the entries the list (or the reload) already has: a game added meanwhile shifts the pages by one, and the
// next reload reads the whole range again.
//
// EntriesChanged is coalesced: every signal restarts a short timer and the reload is made once, when no signal has come for
// `quiet` ms. Reading at every signal would supersede the call before each reply could be taken, so a burst (an import, then
// the identification's passes system after system) would leave the page on its old list until the burst was over.
//
// A page under another one is not `shown`: it makes no such read (nor the retry below), and reads once when it is shown again,
// so it is current then. The first read is made whatever `shown` says.
//
// A read that is refused after the first answer forgets no row and is no `problem`: it is made again (RomAgain), and no next page
// is asked for until then. Only "not-allowed" is a `problem` then too.
QtObject {
    id: entries

    property string systemId
    // ListEntries' filter: one system's games; the page of the files that need a system asks for its own.
    property var filter: ({ system: systemId })
    // Read every page, one after another, before the list is said (a page that needs all of them): `loadMore()` has nothing to do.
    property bool all: false
    // The records (ManageEntry), in the door's order.
    property var list: []
    // The status word of the last answer ("" before the first), as the service sent it.
    property string status: ""
    // "failed" (nothing was read yet) or "not-allowed" when the last answer was a refusal, else "".
    readonly property string problem: status === "not-allowed" ? status : status === "" || status === "ok" || loaded ? "" : "failed"
    // The first answer has come.
    property bool loaded: false
    // The last page was full, so the door may hold more.
    property bool more: false
    readonly property int pageSize: 500
    // How long EntriesChanged must be quiet before the games are read again (ms).
    property int quiet: 100
    // The page that has these rows is shown (RomPage is hidden while another is over it).
    property bool shown: true
    // A read came due while it was not.
    property bool due: false
    // A read was answered with a refusal.
    signal refused()

    // The newest call, 0 while none is open.
    property int call: 0
    // What a reload has read so far (null: no reload is under way) and how many rows it is to read.
    property var gathered: null
    property real target: 0

    function ask(offset) {
        call = RomsManage.listEntries(filter, offset, pageSize)
    }

    // A read the door's news asks for: now, or when the page is shown.
    function refresh() {
        if (shown)
            reload()
        else
            due = true
    }

    onShownChanged: {
        if (shown && due)
            reload()
    }

    function reload() {
        due = false
        entries.settle.stop()       // a read made now covers the signals that are waiting, and the retry
        entries.again.stop()
        gathered = []
        target = all ? Infinity : Math.max(1, Math.ceil(list.length / pageSize)) * pageSize
        ask(0)
    }

    function loadMore() {
        if (more && call === 0 && !again.running) {
            gathered = null
            ask(list.length)
        }
    }

    // The entries `ids` left the list by what the page did: it says so at once, the next read confirms it.
    function drop(ids) {
        const gone = new Set(ids)
        list = list.filter(e => !gone.has(e.id))
    }

    // `rows` followed by the records it does not have yet, by id.
    function joined(rows, records) {
        const have = new Set(rows.map(e => e.id))
        return rows.concat(records.filter(e => !have.has(e.id)))
    }

    property Connections door: Connections {
        target: RomsManage

        function onListEntriesFinished(reply, status, records) {
            if (reply !== entries.call)
                return
            entries.call = 0
            entries.status = status
            if (status !== "ok") {
                entries.gathered = null
                if (entries.loaded)
                    entries.again.refused()
                entries.refused()
                return
            }
            entries.again.answered()
            const full = records.length === entries.pageSize
            let rows
            if (entries.gathered === null) {
                rows = entries.joined(entries.list, records)
            } else {
                entries.gathered = entries.joined(entries.gathered, records)
                if (full && entries.gathered.length < entries.target) {
                    entries.ask(entries.gathered.length)
                    return
                }
                rows = entries.gathered
                entries.gathered = null
            }
            // `more` and `loaded` before `list`: whoever reacts to the new list (the page's sync) sees the state this answer left.
            entries.more = full
            entries.loaded = true
            entries.list = rows
        }

        // The collection changed (an import, a delete, a fixed match): the loaded rows are read again, once the signals stop.
        function onEntriesChanged() {
            entries.settle.restart()
        }
    }

    property RomAgain again: RomAgain { onTriggered: entries.refresh() }

    property Timer settle: Timer {
        interval: entries.quiet
        onTriggered: entries.refresh()
    }

    Component.onCompleted: reload()
}
