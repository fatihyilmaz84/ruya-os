import QtQuick
import QtTest
import RuyaShell

// The shell's art fetcher (RUY-1480, ADR-015 A3.4): RuyaKit's ArtPalette reads no network itself; the
// shell registers ShellArtFetcher for http and https in ShellKit::install() (the test host calls it as
// main.cpp does). `artServer` (tst_main.cpp) serves a red PNG, an oversize body and a 404 on 127.0.0.1.
// The path had no test before, and read nothing: ArtPalette was built without its engine (see ArtPalette.h).
Item {
    id: host
    width: 640
    height: 360

    SignalSpy {
        id: sampledSpy
        target: ArtPalette
        signalName: "sampled"
    }

    TestCase {
        name: "ArtFetch"
        when: windowShown

        function init() {
            verify(windowGuard.ensureActive() === "", windowGuard.ensureActive())
            sampledSpy.clear()
        }

        function test_http_art_comes_through_the_shell_fetcher() {
            const source = artServer.url("/a.png")
            verify(source.length > 0, "the local server listens")
            compare(Object.keys(ArtPalette.colorsOf(source)).length, 0, "not known at first")
            tryCompare(sampledSpy, "count", 1, 10000)
            compare(sampledSpy.signalArguments[0][0], source)
            const c = ArtPalette.colorsOf(source).color
            verify(c !== undefined && c.r > c.g + 0.2 && c.r > c.b + 0.2, "the served picture's red: " + c)
            verify(ArtPalette.bandOf(source, 16 / 9).ok, "and its band (the top bar's light)")
        }

        // A body over the cap and a 404 end as empty art, silently, and leave nothing loading. (Over a
        // slow link the shell aborts the download above ShellArtFetcher.MaxDownloadBytes; on loopback the
        // body is all there at once, and the kit refuses bytes over ArtPalette.MaxArtBytes.)
        function test_an_oversize_or_missing_picture_stays_empty() {
            failOnWarning(/ruya-shell|RuyaKit/)
            const big = artServer.url("/big.png")
            const missing = artServer.url("/missing.png")
            verify(big.length > 0, "the local server listens")
            ArtPalette.colorsOf(big)
            ArtPalette.colorsOf(missing)
            verify(ArtPalette.pending >= 2, "both are loading")
            tryCompare(ArtPalette, "pending", 0, 10000)
            compare(Object.keys(ArtPalette.colorsOf(big)).length, 0, "an oversize body is refused")
            compare(Object.keys(ArtPalette.colorsOf(missing)).length, 0, "a 404 gives nothing")
            compare(sampledSpy.count, 0, "nothing was sampled")
        }
    }
}
