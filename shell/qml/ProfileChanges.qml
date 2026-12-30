import QtQuick
import RuyaShell

// Saves what Edit profile changes (04 §5.19), at once and one call at a time. While one is on its way only the last wish
// of each row waits, so quick presses never pile up and what was pressed last is what stays. A row's wish goes as one
// call of its own, so a refusal belongs to that row. No list is read here: the record (`profile`) says what is saved.
QtObject {
    id: changes

    required property string profileId
    required property var profile           // the record, as Profiles.profiles has it

    property int request: 0                 // the UpdateProfile whose answer is awaited; 0: none
    property string sentRow
    property var sent: ({})
    property var waiting: ({})              // row -> { key: value }
    // key -> the value asked for last. Over D-Bus the list comes after the answer: until then the record is one behind.
    property var asked: ({})

    signal refused(string row, string status, var values)

    // `values` has the keys of UpdateProfile's contract.
    function want(row, values) {
        const wish = {}
        for (const key in values) {
            if (!stands(row, key, values[key]))
                wish[key] = values[key]
        }
        if (Object.keys(wish).length === 0)
            return
        asked = Object.assign({}, asked, wish)
        waiting = Object.assign({}, waiting, { [row]: Object.assign({}, waiting[row], wish) })
        sendNext()
    }

    // The value is saved already, or on its way as the last one.
    function stands(row, key, value) {
        const underway = waiting[row]?.[key] ?? sent[key]
        if (underway !== undefined)
            return underway === value
        return profile[key === "player_name" ? "playerName" : key] === value && (asked[key] ?? value) === value
    }

    function sendNext() {
        if (request === 0 && Object.keys(waiting).length > 0)
            send()
    }
    function send() {
        const rest = Object.assign({}, waiting)
        sentRow = Object.keys(rest)[0]
        sent = rest[sentRow]
        delete rest[sentRow]
        waiting = rest
        request = Profiles.updateProfile(profileId, sent)
    }

    // The page goes: what still waits is sent now, and nobody waits for an answer.
    function flush() {
        while (Object.keys(waiting).length > 0)
            send()
        abandon()
    }
    // Who asked may ask no more: what waits is dropped, and an answer still to come is nobody's.
    function abandon() {
        request = 0
        sent = ({})
        waiting = ({})
    }

    property Connections serviceEvents: Connections {
        target: Profiles

        function onUpdateFinished(id, status, requestId) {
            if (changes.request === 0 || requestId !== changes.request)
                return
            const row = changes.sentRow
            const values = changes.sent
            changes.request = 0
            changes.sent = ({})
            // A newer wish for the same thing takes the refused one's place: its own answer counts. A wish for something else
            // of the row (the colour, after a refused avatar) does not.
            const newer = changes.waiting[row] ?? {}
            if (status !== "ok" && Object.keys(values).some(key => newer[key] === undefined))
                changes.refused(row, status, values)
            changes.sendNext()
        }
    }
}
