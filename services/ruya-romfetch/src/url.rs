//! Where the helper fetches from (ADR-048 A14 points 1 and 3): one host, two URL schemes, both
//! checked against the real repositories on 2026-11-30 (RUY-1417):
//!
//! - a dat: `https://raw.githubusercontent.com/libretro/libretro-database/master/metadat/<set>/<libretro name>.dat`,
//!   for example `.../metadat/no-intro/Nintendo%20-%20Nintendo%20Entertainment%20System.dat`
//!   (3 231 338 bytes) and `.../metadat/redump/Sony%20-%20PlayStation.dat` (3 945 098 bytes);
//! - a thumbnail: `https://raw.githubusercontent.com/libretro-thumbnails/<libretro name, spaces as _>/master/Named_Boxarts|Named_Snaps|Named_Titles/<title>.png`,
//!   for example `.../libretro-thumbnails/Nintendo_-_Nintendo_Entertainment_System/master/Named_Boxarts/Super%20Mario%20Bros.%20%28World%29.png`,
//!   and `.../Named_Boxarts/Advanced%20Dungeons%20_%20Dragons%20-%20DragonStrike%20%28USA%29.png`
//!   for the dat's "Advanced Dungeons & Dragons - DragonStrike (USA)".
//!
//! A thumbnail's file name is the title with each of ``&*/:`<>?\|`` replaced by `_` (the
//! repositories' own rule, [`thumbnail_name`]). Every path segment built from a name is
//! percent-encoded byte by byte, everything but `A-Z a-z 0-9 - . _ ~`, so no name can add a
//! segment, a query or a fragment.

use ruya_romfetch_wire::request::{ArtKind, Request};
use ruya_systems::DatSet;

/// The one host the helper connects to.
pub const HOST: &str = "raw.githubusercontent.com";
/// The hosts the helper may connect to: its unit passes exactly these as the ExecStart
/// arguments (`tests/units.rs`), and the HTTPS client refuses a URL of any other host
/// ([`crate::fetch`]).
pub const ALLOWED_HOSTS: [&str; 1] = [HOST];

/// A thumbnail kind's folder in a libretro-thumbnails repository.
fn folder(kind: ArtKind) -> &'static str {
    match kind {
        ArtKind::Boxart => "Named_Boxarts",
        ArtKind::Snap => "Named_Snaps",
        ArtKind::Title => "Named_Titles",
    }
}

/// Every byte but `A-Z a-z 0-9 - . _ ~` as `%XX` (uppercase hex).
pub fn percent_encode(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for b in s.bytes() {
        if b.is_ascii_alphanumeric() || matches!(b, b'-' | b'.' | b'_' | b'~') {
            out.push(char::from(b));
        } else {
            out.push_str(&format!("%{b:02X}"));
        }
    }
    out
}

/// A thumbnail's file name without `.png`: the title with each of ``&*/:`<>?\|`` as `_`.
pub fn thumbnail_name(title: &str) -> String {
    title
        .chars()
        .map(|c| if "&*/:`<>?\\|".contains(c) { '_' } else { c })
        .collect()
}

/// The dat of a system by its libretro name and set (the set's folder is the name systems.toml
/// writes, `no-intro` or `redump`).
pub fn dat_url(libretro: &str, set: DatSet) -> String {
    format!(
        "https://{HOST}/libretro/libretro-database/master/metadat/{}/{}.dat",
        set.as_str(),
        percent_encode(libretro)
    )
}

/// A thumbnail of a title of a system by its libretro name.
pub fn art_url(libretro: &str, kind: ArtKind, title: &str) -> String {
    format!(
        "https://{HOST}/libretro-thumbnails/{}/master/{}/{}.png",
        percent_encode(&libretro.replace(' ', "_")),
        folder(kind),
        percent_encode(&thumbnail_name(title))
    )
}

/// The longest body that can be a git symlink to a file name (the real ones are about 30 bytes).
pub const SYMLINK_MAX: usize = 256;

/// The file a thumbnail's body names, when the body is not an image but a git symlink stored as a
/// text blob (RUY-1854): libretro-thumbnails makes `Final Fantasy VII (USA) (Disc 1).png` a link
/// to `Final Fantasy VII (USA).png`, and `raw.githubusercontent.com` serves the link's text, 27
/// bytes of `text/plain`, with status 200.
///
/// Only a plain name of the same folder qualifies: at most [`SYMLINK_MAX`] bytes, printable ASCII
/// (a PNG starts with the non-ASCII byte 0x89, so an image never does), no `/` or `\`, ending in
/// `.png` with a stem. Anything else is `None`, and the body goes to the image vetting as it is.
pub fn symlink_name(body: &[u8]) -> Option<&str> {
    if body.len() > SYMLINK_MAX || !body.iter().all(|b| matches!(b, b' '..=b'~')) {
        return None;
    }
    let name = std::str::from_utf8(body).ok()?;
    let stem = name.strip_suffix(".png")?;
    (!stem.is_empty() && !name.contains(['/', '\\'])).then_some(name)
}

/// The URL of a file in the same folder as `url`'s (a symlink's target; `name` is percent-encoded
/// like every name built here, so it stays one segment).
pub fn sibling_url(url: &str, name: &str) -> String {
    let folder = url.rsplit_once('/').map_or(url, |(folder, _)| folder);
    format!("{folder}/{}", percent_encode(name))
}

/// The URL of a request.
pub fn url_of(request: &Request) -> String {
    match request {
        Request::Dat { system, set } => dat_url(&system.libretro, *set),
        Request::Art {
            system,
            kind,
            title,
        } => art_url(&system.libretro, *kind, title),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use ruya_systems::Systems;

    fn systems() -> Systems {
        Systems::parse(
            r#"
[[system]]
id = "nes"
name = "Nintendo Entertainment System"
libretro = "Nintendo - Nintendo Entertainment System"
dat = "no-intro"

[[system]]
id = "psx"
name = "PlayStation"
libretro = "Sony - PlayStation"
dat = "redump"
"#,
        )
        .unwrap()
    }

    fn url(line: &str) -> String {
        url_of(&Request::parse(line.as_bytes(), &systems()).unwrap())
    }

    /// A request's URL is its system's (these asserts were in the request's tests until the
    /// request moved to `ruya-romfetch-wire`, RUY-1423).
    #[test]
    fn a_request_names_its_url() {
        assert_eq!(
            url("dat psx\n"),
            "https://raw.githubusercontent.com/libretro/libretro-database/master/metadat/redump/Sony%20-%20PlayStation.dat"
        );
        assert_eq!(
            url("art nes boxart Advanced Dungeons & Dragons - DragonStrike (USA)\n"),
            "https://raw.githubusercontent.com/libretro-thumbnails/Nintendo_-_Nintendo_Entertainment_System/master/Named_Boxarts/Advanced%20Dungeons%20_%20Dragons%20-%20DragonStrike%20%28USA%29.png"
        );
    }

    /// A title with path separators stays one file name in one path segment.
    #[test]
    fn a_title_with_path_separators_stays_in_its_segment() {
        assert_eq!(
            url("art nes title ../../a/b\\c:d\n"),
            "https://raw.githubusercontent.com/libretro-thumbnails/Nintendo_-_Nintendo_Entertainment_System/master/Named_Titles/.._.._a_b_c_d.png"
        );
        for title in ["/", "..", "a/b", "C:\\x"] {
            let url = url(&format!("art nes title {title}\n"));
            let file = url.rsplit_once("/Named_Titles/").unwrap().1;
            assert!(!file.contains(['/', '\\']), "{file}");
        }
    }

    /// The URLs checked against the repositories on 2026-11-30 (each answered 200).
    #[test]
    fn the_recorded_dat_urls_are_built() {
        assert_eq!(
            dat_url("Nintendo - Nintendo Entertainment System", DatSet::NoIntro),
            "https://raw.githubusercontent.com/libretro/libretro-database/master/metadat/no-intro/Nintendo%20-%20Nintendo%20Entertainment%20System.dat"
        );
        assert_eq!(
            dat_url("Sony - PlayStation", DatSet::Redump),
            "https://raw.githubusercontent.com/libretro/libretro-database/master/metadat/redump/Sony%20-%20PlayStation.dat"
        );
    }

    #[test]
    fn the_recorded_thumbnail_urls_are_built() {
        let nes = "Nintendo - Nintendo Entertainment System";
        let base = "https://raw.githubusercontent.com/libretro-thumbnails/Nintendo_-_Nintendo_Entertainment_System/master";
        for (kind, folder) in [
            (ArtKind::Boxart, "Named_Boxarts"),
            (ArtKind::Snap, "Named_Snaps"),
            (ArtKind::Title, "Named_Titles"),
        ] {
            assert_eq!(
                art_url(nes, kind, "Super Mario Bros. (World)"),
                format!("{base}/{folder}/Super%20Mario%20Bros.%20%28World%29.png")
            );
        }
        assert_eq!(
            art_url(nes, ArtKind::Boxart, "Advanced Dungeons & Dragons - DragonStrike (USA)"),
            format!("{base}/Named_Boxarts/Advanced%20Dungeons%20_%20Dragons%20-%20DragonStrike%20%28USA%29.png")
        );
        assert_eq!(
            art_url("Sony - PlayStation", ArtKind::Boxart, "Crash Bandicoot (USA)"),
            "https://raw.githubusercontent.com/libretro-thumbnails/Sony_-_PlayStation/master/Named_Boxarts/Crash%20Bandicoot%20%28USA%29.png"
        );
    }

    #[test]
    fn every_listed_character_becomes_an_underscore() {
        assert_eq!(
            thumbnail_name("a&b*c/d:e`f<g>h?i\\j|k"),
            "a_b_c_d_e_f_g_h_i_j_k"
        );
        assert_eq!(
            thumbnail_name("Pok\u{e9}mon \"Red\""),
            "Pok\u{e9}mon \"Red\""
        );
    }

    /// No title or name can leave its path segment: no `/`, `?`, `#`, `%` or `..` segment
    /// survives, and every byte outside the unreserved set is escaped.
    #[test]
    fn a_name_never_leaves_its_segment() {
        let url = art_url("../x/y", ArtKind::Snap, "../../etc/passwd?q=1#frag %2F\\..");
        assert_eq!(
            url,
            "https://raw.githubusercontent.com/libretro-thumbnails/..%2Fx%2Fy/master/Named_Snaps/.._.._etc_passwd_q%3D1%23frag%20%252F_...png"
        );
        let tail = url
            .strip_prefix("https://raw.githubusercontent.com/")
            .unwrap();
        assert_eq!(tail.split('/').count(), 5, "{tail}");
        assert!(!tail.contains(['?', '#']), "{tail}");
        assert_eq!(percent_encode("\u{e9}\u{1}"), "%C3%A9%01");
        assert_eq!(percent_encode("Az09-._~"), "Az09-._~");
        let dat = dat_url("a/../b?c", DatSet::NoIntro);
        assert!(
            dat.ends_with("/metadat/no-intro/a%2F..%2Fb%3Fc.dat"),
            "{dat}"
        );
    }

    /// The real blob of 2026-12-17: 27 bytes, no newline.
    #[test]
    fn a_symlink_body_names_a_file_of_the_same_folder() {
        assert_eq!(
            symlink_name(b"Final Fantasy VII (USA).png"),
            Some("Final Fantasy VII (USA).png")
        );
        let disc1 = art_url(
            "Sony - PlayStation",
            ArtKind::Boxart,
            "Final Fantasy VII (USA) (Disc 1)",
        );
        assert_eq!(
            sibling_url(&disc1, "Final Fantasy VII (USA).png"),
            "https://raw.githubusercontent.com/libretro-thumbnails/Sony_-_PlayStation/master/Named_Boxarts/Final%20Fantasy%20VII%20%28USA%29.png"
        );
        // The name stays one segment, whatever it holds.
        let url = sibling_url(&disc1, "a?b#c%2F...png");
        assert!(
            url.ends_with("/Named_Boxarts/a%3Fb%23c%252F...png"),
            "{url}"
        );
    }

    #[test]
    fn a_body_that_is_not_a_plain_png_name_is_no_symlink() {
        let long = format!("{}.png", "a".repeat(SYMLINK_MAX));
        for body in [
            &b""[..],
            b".png",
            b"Game.jpg",
            b"Game.png\n",
            b"../Game.png",
            b"dir/Game.png",
            b"dir\\Game.png",
            b"Game\x00.png",
            b"Game\x7f.png",
            "Pok\u{e9}mon.png".as_bytes(),
            b"\x89PNG\r\n\x1a\n.png",
            long.as_bytes(),
        ] {
            assert_eq!(symlink_name(body), None, "{body:?}");
        }
    }

    #[test]
    fn the_one_host_is_the_allow_list() {
        assert_eq!(ALLOWED_HOSTS, ["raw.githubusercontent.com"]);
        for kind in ArtKind::ALL {
            assert_eq!(ArtKind::from_word(kind.as_str()), Some(kind));
            assert!(art_url("S", kind, "T").starts_with(&format!("https://{HOST}/")));
        }
        assert_eq!(ArtKind::from_word("Boxart"), None);
        assert!(dat_url("S", DatSet::Redump).starts_with(&format!("https://{HOST}/")));
    }
}
