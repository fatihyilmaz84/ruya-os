//! The Library's roles vetted in memory (ADR-063 point 4, RUY-2108): `flatpak-icon`, a square PNG
//! of 128 to 1024 px a side, out as one WebP of at most 512 px, never scaled up.

mod common;

use common::*;
use image::{ExtendedColorType, ImageEncoder, ImageFormat};
use ruya_play_art::{codes, decode_count, vet_role, Role};

const ICON: Role = Role::FlatpakIcon;

fn decoded(webp: &[u8]) -> image::RgbaImage {
    image::load_from_memory_with_format(webp, ImageFormat::WebP)
        .expect("a WebP")
        .to_rgba8()
}

/// Vets `bytes`, which must be refused before a pixel is decoded.
fn refused_unread(bytes: &[u8]) -> &'static str {
    let before = decode_count();
    let code = vet_role(ICON, bytes).unwrap_err().code;
    assert_eq!(decode_count(), before, "{code}: refused from the header");
    code
}

fn rgba_png(side: u32, px: impl Fn(u32) -> [u8; 4]) -> Vec<u8> {
    let raw: Vec<u8> = (0..side * side).flat_map(px).collect();
    let mut out = Vec::new();
    image::codecs::png::PngEncoder::new(&mut out)
        .write_image(&raw, side, side, ExtendedColorType::Rgba8)
        .unwrap();
    out
}

#[test]
fn an_icon_keeps_its_size_up_to_512_and_is_never_scaled_up() {
    for (side, out) in [(128, 128), (256, 256), (512, 512), (513, 512), (1024, 512)] {
        let webp = vet_role(ICON, &png(side, side)).expect("vetted");
        assert_eq!(decoded(&webp).dimensions(), (out, out), "{side}");
    }
}

#[test]
fn an_icon_keeps_its_transparency() {
    let webp = vet_role(ICON, &rgba_png(128, |_| [10, 200, 30, 77])).expect("vetted");
    assert_eq!(decoded(&webp).get_pixel(5, 5).0, [10, 200, 30, 77]);
}

/// The worst a source can make: noise does not compress, and the WebP still fits the role's cap.
#[test]
fn the_largest_webp_of_an_icon_is_under_its_cap() {
    let mut seed = 0x9E37_79B9u32;
    let noise: Vec<u32> = (0..512 * 512)
        .map(|_| {
            seed ^= seed << 13;
            seed ^= seed >> 17;
            seed ^= seed << 5;
            seed
        })
        .collect();
    let source = rgba_png(512, |i| noise[i as usize].to_le_bytes());
    assert!(source.len() <= ICON.limits().max_bytes, "{}", source.len());
    let webp = vet_role(ICON, &source).expect("vetted");
    assert!(webp.len() > 900 * 1024, "noise: {}", webp.len());
    assert!(webp.len() <= ICON.limits().max_webp, "{}", webp.len());
}

#[test]
fn a_size_or_a_shape_that_is_no_icons_is_refused_from_the_header() {
    for side in [64, 127] {
        assert_eq!(refused_unread(&png(side, side)), codes::TOO_SMALL, "{side}");
    }
    assert_eq!(
        refused_unread(&png_bomb(1025, 1025)),
        codes::DIMENSIONS_TOO_LARGE
    );
    for (w, h) in [(256, 128), (128, 256), (256, 250)] {
        assert_eq!(refused_unread(&png(w, h)), codes::ASPECT_RATIO, "{w}x{h}");
    }
    // Within the crate's 1 % it is square: the odd rows are cropped, nothing is stretched.
    let webp = vet_role(ICON, &png(256, 254)).expect("vetted");
    assert_eq!(decoded(&webp).dimensions(), (254, 254));
}

#[test]
fn only_a_whole_still_png_within_the_byte_cap_is_an_icon() {
    for other in [jpeg(256, 256), webp(256, 256)] {
        assert_eq!(refused_unread(&other), codes::MAGIC_MISMATCH);
    }
    assert_eq!(
        refused_unread(b"<svg xmlns=\"http://www.w3.org/2000/svg\"/>"),
        codes::SVG
    );
    assert_eq!(refused_unread(b""), codes::FORMAT_UNSUPPORTED);
    let whole = png(256, 256);
    assert_eq!(
        refused_unread(&whole[..whole.len() - 20]),
        codes::CORRUPT,
        "cut off"
    );
    let mut actl = 2u32.to_be_bytes().to_vec();
    actl.extend_from_slice(&0u32.to_be_bytes());
    assert_eq!(
        refused_unread(&png_insert_before_idat(&whole, &png_chunk(b"acTL", &actl))),
        codes::ANIMATED
    );
    let mut long = whole.clone();
    long.resize(ICON.limits().max_bytes + 1, 0);
    assert_eq!(refused_unread(&long), codes::FILE_TOO_LARGE);
    // The pixels themselves broken: the decoder's error, not a picture.
    let mut broken = whole;
    let at = broken.windows(4).position(|w| w == b"IDAT").unwrap() + 10;
    for b in &mut broken[at..at + 40] {
        *b ^= 0xff;
    }
    assert_eq!(vet_role(ICON, &broken).unwrap_err().code, codes::CORRUPT);
}
