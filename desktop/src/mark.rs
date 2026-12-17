// LOOP's app icon: an infinity sign in LOOP teal on a dark tile, the same
// dark as the phone's launcher icon. Plain std code, so the build script
// (`build.rs`) can include it to make the .exe icon from the same drawing.

/// The infinity curve (a lemniscate of Bernoulli, with taller loops) as
/// points around a unit box centred on 0.
fn curve() -> Vec<(f32, f32)> {
    let n = 240;
    (0..=n)
        .map(|i| {
            let t = i as f32 / n as f32 * std::f32::consts::TAU;
            let (s, c) = t.sin_cos();
            let d = 1.0 + s * s;
            (c / d, s * c / d * 1.45)
        })
        .collect()
}

fn seg_dist(px: f32, py: f32, a: (f32, f32), b: (f32, f32)) -> (f32, f32) {
    let (dx, dy) = (b.0 - a.0, b.1 - a.1);
    let len = dx * dx + dy * dy;
    let t = if len > 0.0 { (((px - a.0) * dx + (py - a.1) * dy) / len).clamp(0.0, 1.0) } else { 0.0 };
    let (qx, qy) = (a.0 + dx * t, a.1 + dy * t);
    (((px - qx).powi(2) + (py - qy).powi(2)).sqrt(), qx)
}

fn lerp(a: [f32; 3], b: [f32; 3], t: f32) -> [f32; 3] {
    [a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t, a[2] + (b[2] - a[2]) * t]
}

/// The icon as straight (not premultiplied) RGBA, `size` pixels square.
/// With `tile` false the sign stands alone on transparency.
pub fn infinity_rgba(size: u32, tile: bool) -> Vec<u8> {
    let s = size as f32;
    let pts = curve();
    // The sign fills about three quarters of the width; at tiny sizes the
    // line is thicker so it still reads.
    let half_w = s * if tile { 0.34 } else { 0.46 };
    let stroke = (s * if tile { 0.10 } else { 0.13 }).max(2.2);
    let pts: Vec<(f32, f32)> = pts.iter().map(|(x, y)| (s / 2.0 + x * half_w, s / 2.0 + y * half_w)).collect();
    let teal_dark = [0x3a as f32, 0xb0 as f32, 0x9e as f32];
    let teal_light = [0x7f as f32, 0xe3 as f32, 0xd2 as f32];
    let tile_top = [0x26 as f32, 0x28 as f32, 0x2c as f32];
    let tile_bottom = [0x0b as f32, 0x0b as f32, 0x0d as f32];
    let radius = s * 0.23;
    let mut out = vec![0u8; (size * size * 4) as usize];
    for y in 0..size {
        for x in 0..size {
            let (px, py) = (x as f32 + 0.5, y as f32 + 0.5);
            // The tile: a rounded square, softly edged.
            let mut rgb = [0.0f32; 3];
            let mut a = 0.0f32;
            if tile {
                let (qx, qy) = ((px - s / 2.0).abs() - (s / 2.0 - radius), (py - s / 2.0).abs() - (s / 2.0 - radius));
                let outside = (qx.max(0.0).powi(2) + qy.max(0.0).powi(2)).sqrt() + qx.max(qy).min(0.0) - radius;
                a = (0.5 - outside).clamp(0.0, 1.0);
                rgb = lerp(tile_top, tile_bottom, (px + py) / (2.0 * s));
            }
            // The sign: distance to the curve, teal from left to right.
            let mut best = (f32::MAX, 0.0);
            for w in pts.windows(2) {
                let d = seg_dist(px, py, w[0], w[1]);
                if d.0 < best.0 {
                    best = d;
                }
            }
            let cover = (stroke / 2.0 - best.0 + 0.5).clamp(0.0, 1.0);
            if cover > 0.0 {
                let k = ((best.1 - (s / 2.0 - half_w)) / (2.0 * half_w)).clamp(0.0, 1.0);
                let teal = lerp(teal_dark, teal_light, k);
                rgb = if a > 0.0 { lerp(rgb, teal, cover) } else { teal };
                a = a.max(cover);
            }
            let i = ((y * size + x) * 4) as usize;
            out[i] = rgb[0].round() as u8;
            out[i + 1] = rgb[1].round() as u8;
            out[i + 2] = rgb[2].round() as u8;
            out[i + 3] = (a * 255.0).round() as u8;
        }
    }
    out
}

/// An .ico file holding the icon at the sizes Windows asks for.
#[allow(dead_code)]
pub fn ico() -> Vec<u8> {
    let sizes = [16u32, 20, 24, 32, 40, 48, 64, 256];
    let images: Vec<Vec<u8>> = sizes.iter().map(|&n| bmp(n, &infinity_rgba(n, true))).collect();
    let mut out = vec![0, 0, 1, 0];
    out.extend((sizes.len() as u16).to_le_bytes());
    let mut offset = 6 + 16 * sizes.len() as u32;
    for (n, img) in sizes.iter().zip(&images) {
        let d = if *n >= 256 { 0 } else { *n as u8 };
        out.extend([d, d, 0, 0]);
        out.extend(1u16.to_le_bytes());
        out.extend(32u16.to_le_bytes());
        out.extend((img.len() as u32).to_le_bytes());
        out.extend(offset.to_le_bytes());
        offset += img.len() as u32;
    }
    for img in images {
        out.extend(img);
    }
    out
}

/// An icon image in the BMP form .ico files use: BGRA, bottom row first,
/// then a mask of 1-bit rows (unused with alpha, left clear).
fn bmp(n: u32, rgba: &[u8]) -> Vec<u8> {
    let mut out = vec![];
    out.extend(40u32.to_le_bytes());
    out.extend((n as i32).to_le_bytes());
    out.extend((2 * n as i32).to_le_bytes());
    out.extend(1u16.to_le_bytes());
    out.extend(32u16.to_le_bytes());
    out.extend([0u8; 24]);
    for y in (0..n).rev() {
        for x in 0..n {
            let i = ((y * n + x) * 4) as usize;
            out.extend([rgba[i + 2], rgba[i + 1], rgba[i], rgba[i + 3]]);
        }
    }
    let mask_row = n.div_ceil(32) * 4;
    out.extend(vec![0u8; (mask_row * n) as usize]);
    out
}
