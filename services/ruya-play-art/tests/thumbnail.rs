//! A ROM thumbnail vetted in memory (ADR-048 A14 point 3, RUY-1423): the slots' rules from bytes,
//! any shape, one lossless WebP that fits [`THUMBNAIL_SIDE`], never upscaled.

mod common;

use common::*;
use image::ImageFormat;
use ruya_play_art::{
    codes, decode_count, vet_thumbnail, THUMBNAIL_MAX_BYTES, THUMBNAIL_MAX_SOURCE, THUMBNAIL_SIDE,
};

fn webp_dims(webp: &[u8]) -> (u32, u32) {
    assert!(
        webp.starts_with(b"RIFF") && &webp[8..12] == b"WEBP",
        "a WebP"
    );
    let img = image::load_from_memory_with_format(webp, ImageFormat::WebP).expect("decodes");
    (img.width(), img.height())
}

#[test]
fn a_png_of_any_shape_becomes_one_webp_that_fits() {
    // A box (portrait), a screen (4:3) and a wide title: kept as they are, never upscaled.
    for (w, h) in [(256, 360), (160, 144), (640, 120)] {
        let out = vet_thumbnail(&png(w, h)).expect("vetted");
        assert_eq!(webp_dims(&out), (w, h));
    }
    // Larger than the square: scaled down to fit, the shape kept.
    let out = vet_thumbnail(&png(2000, 1000)).expect("vetted");
    assert_eq!(webp_dims(&out), (THUMBNAIL_SIDE, THUMBNAIL_SIDE / 2));
}

#[test]
fn only_a_png_is_a_thumbnail() {
    // The URL names a .png: anything else is a magic mismatch, never decoded.
    for bytes in [jpeg(64, 64), webp(64, 64)] {
        let before = decode_count();
        let r = vet_thumbnail(&bytes).unwrap_err();
        assert_eq!(r.code, codes::MAGIC_MISMATCH, "{}", r.message);
        assert_eq!(decode_count(), before);
    }
    assert_eq!(
        vet_thumbnail(b"<svg xmlns=\"http://www.w3.org/2000/svg\"/>")
            .unwrap_err()
            .code,
        codes::SVG
    );
    assert_eq!(
        vet_thumbnail(b"not an image").unwrap_err().code,
        codes::FORMAT_UNSUPPORTED
    );
}

#[test]
fn a_thumbnail_over_its_caps_never_reaches_a_decoder() {
    let before = decode_count();
    let side = THUMBNAIL_MAX_SOURCE + 1;
    let r = vet_thumbnail(&png_bomb(side, 16)).unwrap_err();
    assert_eq!(r.code, codes::DIMENSIONS_TOO_LARGE, "{}", r.message);
    assert_eq!(decode_count(), before, "refused from the header");
    let big = vec![0u8; THUMBNAIL_MAX_BYTES as usize + 1];
    assert_eq!(vet_thumbnail(&big).unwrap_err().code, codes::FILE_TOO_LARGE);
    assert_eq!(
        vet_thumbnail(&png(8, 8)).unwrap_err().code,
        codes::TOO_SMALL
    );
}

#[test]
fn a_cut_png_is_refused() {
    let full = png(64, 64);
    let cut = &full[..full.len() - 20];
    assert_eq!(vet_thumbnail(cut).unwrap_err().code, codes::CORRUPT);
}
