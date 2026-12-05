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

    Component {
        id: artComponent
        AppArt { width: 320; height: 180; appId: "glow"; appName: "Glow"; glowing: true }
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

        // A glowing remote picture is downloaded once (RUY-1480 round 2): AppArt's Image loads it through the
        // engine's cached network access (ShellNetworkFactory), AppArt asks the palette only once the Image is
        // Ready, and the shell's fetcher reads the cache first, so the server sees one request and the glow still
        // takes the picture's colour. Both for a picture the server lets clients keep for an hour (a CDN) and for
        // one with only a validator (an ETag, no freshness), which Qt asks for again under PreferNetwork and PreferCache.
        function test_a_glowing_remote_picture_is_downloaded_once_data() {
            return [{ tag: "max-age", path: "/glow.png" }, { tag: "etag only", path: "/plain.png" }]
        }
        function test_a_glowing_remote_picture_is_downloaded_once(data) {
            const source = artServer.url(data.path)
            verify(source.length > 0, "the local server listens")
            const art = createTemporaryObject(artComponent, host, { picture: source })
            verify(art !== null)
            tryCompare(art, "imageStatus", Image.Ready, 10000)
            tryVerify(() => art.sampled, 10000, "the palette has the picture's colour")
            tryCompare(ArtPalette, "pending", 0)
            verify(art.glowColor.r > art.glowColor.g + 0.2 && art.glowColor.r > art.glowColor.b + 0.2, "red: " + art.glowColor)
            const hits = artServer.hits(data.path)
            compare(hits, 1, "the Image's download, and the palette read the cache: " + hits + " requests")
        }

        // A picture change too (RUY-1480 round 3): right after `picture` changes the Image still reads Ready for the
        // previous picture, so AppArt waits for `pictureReady` (the new picture loaded) before it asks the palette.
        function test_a_switched_remote_picture_is_downloaded_once() {
            const first = artServer.url("/before.png")
            verify(first.length > 0, "the local server listens")
            const art = createTemporaryObject(artComponent, host, { picture: first })
            verify(art !== null)
            tryCompare(art, "pictureReady", true, 10000)
            tryVerify(() => art.sampled, 10000, "the first picture's colour")
            tryCompare(ArtPalette, "pending", 0)
            art.picture = artServer.url("/after.png")
            verify(!art.pictureReady, "not the previous picture's Ready")
            tryCompare(art, "pictureReady", true, 10000)
            tryVerify(() => art.sampled, 10000, "the new picture's colour")
            tryCompare(ArtPalette, "pending", 0)
            const hits = artServer.hits("/after.png")
            compare(hits, 1, "the Image's download, and the palette read the cache: " + hits + " requests")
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
