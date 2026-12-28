import QtQuick
import QtTest
import RuyaShell
import "support"

// RUY-2297, RUY-2330 (02 §1.12 "Pull"): a drive with games that was pulled is plugged in again: one toast, when its games can
// be played, and nothing wrong said on the way.
Item {
    id: host
    width: 1280
    height: 720

    SignalSpy { id: addedSpy; target: Storage; signalName: "driveAdded" }

    DriveAwayCase {
        id: tc
        name: "DriveBack"

        function test_a_return_is_one_toast_data() {
            return [{ tag: "with its games", detail: "SANDISK · 2 games are back" }, { tag: "the service is late", late: true, detail: "SANDISK · 2 games are back" },
                    { tag: "another drive", other: true, detail: "KINGSTON" }]
        }
        function test_a_return_is_one_toast(data) {
            start()
            pull()
            tryVerify(() => said.length === 1, 3000)
            quiet()
            clearToasts()
            if (data.other) {
                GameData.mockSwapDrive("vol-stick")
                Storage.mockSwapVolume("vol-stick", "KINGSTON")
                Storage.mockPlugStick()
            } else {
                if (!data.late)
                    GameData.mockSetDrives({ "vol-stick": "free" })
                plugIn()
            }
            if (data.late) {
                // LocationDrives knows the drive by its file system before the location is there.
                GameDrives.volumeOf = { [place]: "vol-stick" }
                GameDrives.drivesCall = 0
                tryVerify(() => GameDriveAway.arrivals.length === 1, 3000)
                compare(said, [], "not before they can be played")
                GameData.mockSetDrives({ "vol-stick": "free" })
            }
            tryVerify(() => said.length === 1, 3000)
            quiet()
            compare(said, ["Drive inserted|" + data.detail])
        }
        function test_two_drives_of_one_name_have_their_size() {
            start()
            GameData.mockSetDriveFacts("vol-card", { name: "SANDISK", size: 128e9 })
            GameData.mockSetDrives({ "vol-stick": "free", "vol-card": "free" })
            GameData.addLocation("vol-card")
            tryVerify(() => GameDrives.locations.length === 2, 3000)
            const size = GameDrives.record(place).size
            pull()
            tryVerify(() => said.length === 1, 3000)
            compare(said[0], "SANDISK (" + Storage.formatBytes(size) + ") was unplugged|2 games can't be played now")
            compare(GameDriveText.nameAmong({ id: "a", name: "A drive with a name that is far too long", size: 128e9 },
                                            [{ id: "b", name: "A drive with a name that is far too long", size: 64e9 }]), "A drive with a name… (128 GB)")
            compare(GameDriveText.nameAmong({ id: "a", name: "X", size: 0 }, [{ id: "b", name: "X", size: 64e9 }]), "X", "a size that is not known")
        }
        // Every step between the plug and the library's answer: no word of a game that is gone, and no toast before its card.
        function test_a_return_says_nothing_wrong_on_the_way() {
            start()
            shelve()
            openGames()
            pull()
            place_(false)
            tryVerify(() => said.length === 1, 3000)
            quiet()
            clearToasts()
            comeBack()
            tryVerify(() => GameDriveAway.arrivals.length === 1, 3000, "the drive is announced, and its toast waits")
            compare([gameCard().stateText, gameCard().detail, said.length], ["Unavailable", "On SANDISK", 0], "the library does not have them yet")
            compare(InstallationText.romPlayReason(Library.item(quest)), "Connect SANDISK to play this game.")
            place_(true)
            compare([gameCard().stateText, gameCard().detail], ["", ""])
            tryVerify(() => said.length === 1, 1000)
            compare(said, ["Drive inserted|SANDISK · 2 games are back"])
        }
        // The drive goes again while its toast waits, and is back before the service has answered: one drive, one toast.
        function test_a_drive_pulled_again_in_the_wait() {
            start()
            shelve()
            pull()
            place_(false)
            tryVerify(() => said.length === 1, 3000)
            quiet()
            comeBack()
            tryVerify(() => GameDriveAway.arrivals.length === 1, 3000)
            verify(GameDrives.returning(place))
            clearToasts()
            addedSpy.clear()
            GameData.mockReplyDelay(600)
            Storage.mockUnplug("vol-stick")
            tryVerify(() => !Storage.volumes.some(v => v.id === "vol-stick"))
            verify(!GameDrives.returning(place), "what was waited for went with the drive")
            plugIn()
            tryCompare(addedSpy, "count", 1, 3000)
            compare(GameDriveAway.arrivals.length, 1, "it is announced once")
            GameData.mockReplyDelay(0)
            tryVerify(() => GameDrives.holder("vol-stick") === place && !GameDrives.reading, 3000)
            place_(true)
            tryVerify(() => said.some(t => t.startsWith("Drive inserted")), 3000)
            quiet()
            compare(said.filter(t => t.startsWith("Drive inserted")), ["Drive inserted|SANDISK · 2 games are back"])
        }
        // The drive is back before the library has said a word of the pull: its list of then comes late, and calls nothing gone.
        function test_a_list_from_before_the_return() {
            start()
            shelve()
            pull()
            tryVerify(() => said.length === 1, 3000)
            quiet()
            comeBack()
            compare(InstallationText.romPlayReason(Library.item(quest)), "")
            place_(false)
            compare(InstallationText.romPlayReason(Library.item(quest)), "Connect SANDISK to play this game.")
            place_(true)
            compare(InstallationText.romPlayReason(Library.item(quest)), "")
            tryVerify(() => !GameDrives.settling(place), 1000)
            place_(false)                               // a list of now
            compare(InstallationText.romPlayReason(Library.item(quest)), "This game is no longer on SANDISK.")
        }
        // A loose plug that the library never heard of: its list counts again after the wait, also for one game of several. A
        // drive the library lists no games for has nothing to wait for.
        function test_a_drive_that_was_gone_for_a_moment_settles() {
            start()
            pull()
            quiet()
            comeBack()
            verify(!GameDrives.settling(place), "no games of it are listed")
            shelve()
            pull()
            quiet()
            comeBack()
            verify(GameDrives.settling(place) && !GameDrives.returning(place))
            openGames()
            const drawn = findChild(gameCard(), "artCardDetail")
            Library.mockSetRomPlace([quest], place, false)      // e2 is still there
            tryVerify(() => InstallationText.unavailable(Library.item(quest)))
            compare(InstallationText.romPlayReason(Library.item(quest)), "Connect SANDISK to play this game.")
            compare([drawn.visible, drawn.text], [true, "On SANDISK"])
            tryVerify(() => !GameDrives.settling(place), GameDrives.settleWait.interval + 2000)
            compare([drawn.visible, gameCard().stateText], [false, "Unavailable"], "the card names no drive that is there")
            compare(InstallationText.romPlayReason(Library.item(quest)), "This game is no longer on SANDISK.")
        }
        // The library never has them back: it is waited for once, and then said as it is.
        function test_a_return_without_the_library_ends() {
            start()
            shelve()
            pull()
            place_(false)
            tryVerify(() => said.length === 1, 3000)
            const before = GameDrives.backWait.interval
            GameDrives.backWait.interval = 300
            comeBack()
            verify(GameDrives.returning(place))
            tryVerify(() => !GameDrives.returning(place), 2000)
            GameDrives.backWait.interval = before
            compare(InstallationText.romPlayReason(Library.item(quest)), "This game is no longer on SANDISK.")
        }
        // LocationDrives fails after the drive is back: the service's word counts, and the game can be played.
        function test_a_return_that_location_drives_does_not_tell() {
            start()
            shelve()
            pull()
            tryVerify(() => InstallationText.unavailable(Library.item(quest)))
            quiet()
            GameDrives.statesFailed = true
            verify(InstallationText.unavailable(Library.item(quest)), "it is away for the service too")
            GameDrives.locations = GameDrives.locations.map(l => Object.assign({}, l, { present: true }))
            verify(!InstallationText.unavailable(Library.item(quest)))
            GameDrives.statesFailed = false
        }
    }
}
