//! Image helpers for `copy X Y W H` region cropping, frame validation, and `stale()` region diffing.

use std::io::Cursor;

use base64::Engine;
use base64::engine::general_purpose::STANDARD;
use image::{ImageFormat, ImageReader};

pub const MAX_PIXELS: u64 = 16_000_000;

/// Decode JPEG header/pixels and enforce the 16M pixel cap.
pub fn validate_jpeg(jpeg: &[u8]) -> Result<(u32, u32), String> {
    let reader = ImageReader::with_format(Cursor::new(jpeg), ImageFormat::Jpeg);
    let img = reader.decode().map_err(|e| format!("invalid jpeg: {e}"))?;
    let (w, h) = (img.width(), img.height());
    if (w as u64) * (h as u64) > MAX_PIXELS {
        return Err("frame too large".into());
    }
    Ok((w, h))
}

/// Crop `(x, y, w, h)` from a JPEG frame and encode as base64 PNG.
pub fn crop_png(jpeg: &[u8], x: i64, y: i64, w: i64, h: i64) -> Option<(String, u32, u32)> {
    let img = ImageReader::with_format(Cursor::new(jpeg), ImageFormat::Jpeg)
        .decode()
        .ok()?;
    let x1 = x.clamp(0, img.width() as i64) as u32;
    let y1 = y.clamp(0, img.height() as i64) as u32;
    let x2 = (x + w).clamp(0, img.width() as i64) as u32;
    let y2 = (y + h).clamp(0, img.height() as i64) as u32;
    if x2.saturating_sub(x1) < 2 || y2.saturating_sub(y1) < 2 {
        return None;
    }
    let crop = img.crop_imm(x1, y1, x2 - x1, y2 - y1).to_rgb8();
    let (cw, ch) = (crop.width(), crop.height());
    let mut out = Vec::new();
    crop.write_to(&mut Cursor::new(&mut out), ImageFormat::Png).ok()?;
    Some((STANDARD.encode(out), cw, ch))
}

/// Compare two JPEGs in a box `(x1, y1) .. (x2, y2)` padded by 8 px to detect `stale_target`.
pub fn region_changed(a: &[u8], b: &[u8], x1: i64, y1: i64, x2: i64, y2: i64) -> bool {
    if a == b {
        return false;
    }
    let Ok(ia) = ImageReader::with_format(Cursor::new(a), ImageFormat::Jpeg).decode() else {
        return true;
    };
    let Ok(ib) = ImageReader::with_format(Cursor::new(b), ImageFormat::Jpeg).decode() else {
        return true;
    };
    if ia.width() != ib.width() || ia.height() != ib.height() {
        return true;
    }
    let bx1 = (x1.min(x2) - 8).clamp(0, ia.width() as i64) as u32;
    let by1 = (y1.min(y2) - 8).clamp(0, ia.height() as i64) as u32;
    let bx2 = (x1.max(x2) + 9).clamp(0, ia.width() as i64) as u32;
    let by2 = (y1.max(y2) + 9).clamp(0, ia.height() as i64) as u32;
    if bx2 <= bx1 || by2 <= by1 {
        return false;
    }
    let ca = ia.crop_imm(bx1, by1, bx2 - bx1, by2 - by1).to_rgb8();
    let cb = ib.crop_imm(bx1, by1, bx2 - bx1, by2 - by1).to_rgb8();
    ca.as_raw() != cb.as_raw()
}

/// Detect whether two full frames differ materially (mean absolute channel delta > threshold).
pub fn frame_moved(a: &[u8], b: &[u8], min_diff: f64) -> bool {
    if a == b {
        return false;
    }
    let Ok(ia) = ImageReader::with_format(Cursor::new(a), ImageFormat::Jpeg).decode() else {
        return true;
    };
    let Ok(ib) = ImageReader::with_format(Cursor::new(b), ImageFormat::Jpeg).decode() else {
        return true;
    };
    if ia.width() != ib.width() || ia.height() != ib.height() {
        return true;
    }
    let ra = ia.to_rgb8();
    let rb = ib.to_rgb8();
    let raw_a = ra.as_raw();
    let raw_b = rb.as_raw();
    if raw_a.is_empty() {
        return false;
    }
    // Stride sample for low CPU overhead (<1ms even on Retina screenshots).
    let step = (raw_a.len() / 20_000).max(1);
    let mut sum = 0u64;
    let mut count = 0u64;
    let mut i = 0usize;
    while i < raw_a.len() {
        sum += (raw_a[i] as i32 - raw_b[i] as i32).unsigned_abs() as u64;
        count += 1;
        i += step;
    }
    (sum as f64) / (count as f64) >= min_diff
}

#[cfg(test)]
mod tests {
    use super::*;
    use image::{Rgb, RgbImage};

    fn make_jpeg(r: u8, g: u8, b: u8) -> Vec<u8> {
        let img = RgbImage::from_pixel(32, 32, Rgb([r, g, b]));
        let mut buf = Vec::new();
        img.write_to(&mut Cursor::new(&mut buf), ImageFormat::Jpeg).unwrap();
        buf
    }

    #[test]
    fn validates_crops_and_detects_movement() {
        let a = make_jpeg(10, 20, 30);
        let b = make_jpeg(200, 200, 200);
        assert_eq!(validate_jpeg(&a).unwrap(), (32, 32));
        let (png_b64, w, h) = crop_png(&a, 2, 2, 10, 12).unwrap();
        assert_eq!((w, h), (10, 12));
        assert!(!png_b64.is_empty());
        assert!(!region_changed(&a, &a, 10, 10, 10, 10));
        assert!(region_changed(&a, &b, 10, 10, 10, 10));
        assert!(!frame_moved(&a, &a, 1.0));
        assert!(frame_moved(&a, &b, 1.0));
    }
}
