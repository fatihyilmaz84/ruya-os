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
