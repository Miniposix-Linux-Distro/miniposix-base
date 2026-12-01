//! Boot screen: logo slightly above the centre, thin progress bar near the bottom.
//!
//! `no_std` and dependency free so the same code paints through the UEFI GOP in the
//! loader and through `/dev/fb0` in PID1.  Geometry is expressed in fractions of the
//! screen so it looks identical under any resolution.

#![no_std]

pub const BG: [u8; 3] = [0x0E, 0x0F, 0x12];
pub const FG: [u8; 3] = [0xE8, 0xEA, 0xED];
pub const TRACK: [u8; 3] = [0x23, 0x26, 0x2C];
pub const ERR: [u8; 3] = [0x8C, 0x3B, 0x3B];

/// A surface we can paint single pixels on.
pub trait Canvas {
    fn dimensions(&self) -> (u32, u32);
    fn set(&mut self, x: u32, y: u32, rgb: [u8; 3]);
}

#[derive(Clone, Copy, Debug)]
pub struct Layout {
    pub w: u32,
    pub h: u32,
    pub logo_side: u32,
    pub logo_x: u32,
    pub logo_y: u32,
    pub bar_x: u32,
    pub bar_y: u32,
    pub bar_w: u32,
    pub bar_h: u32,
}

impl Layout {
    pub fn new(w: u32, h: u32) -> Self {
        let side = (w / 6)
            .min(h / 4)
            .max(40)
            .min(w.saturating_sub(16))
            .min(h.saturating_sub(16));
        let bar_h = (h / 200).max(3);
        let bar_y = (h * 905 / 1000).min(h.saturating_sub(bar_h + 8));
        Layout {
            w,
            h,
            logo_side: side,
            logo_x: w.saturating_sub(side) / 2,
            // 42 % of the height: "a little above the centre".
            logo_y: (h * 42 / 100).saturating_sub(side / 2),
            bar_x: w / 12,
            bar_w: w - 2 * (w / 12),
            bar_y,
            bar_h,
        }
    }
}

fn blend(fg: [u8; 3], bg: [u8; 3], alpha: u32) -> [u8; 3] {
    let inv = 255 - alpha;
    [
        ((fg[0] as u32 * alpha + bg[0] as u32 * inv) / 255) as u8,
        ((fg[1] as u32 * alpha + bg[1] as u32 * inv) / 255) as u8,
        ((fg[2] as u32 * alpha + bg[2] as u32 * inv) / 255) as u8,
    ]
}

fn fill<C: Canvas>(c: &mut C, x: u32, y: u32, w: u32, h: u32, rgb: [u8; 3]) {
    let (cw, ch) = c.dimensions();
    let x1 = x.saturating_add(w).min(cw);
    let y1 = y.saturating_add(h).min(ch);
    let mut yy = y;
    while yy < y1 {
        let mut xx = x;
        while xx < x1 {
            c.set(xx, yy, rgb);
            xx += 1;
        }
        yy += 1;
    }
}

/// Fills the whole screen with the boot background.
pub fn paint_bg<C: Canvas>(c: &mut C) {
    let (w, h) = c.dimensions();
    fill(c, 0, 0, w, h, BG);
}

/// Monogram test in normalised coordinates: a thin ring around a bold "L".
fn inside(u: f32, v: f32) -> bool {
    let r2 = u * u + v * v;
    // ring 0.415..0.5 without sqrt
    if r2 >= 0.415 * 0.415 && r2 <= 0.25 {
        return true;
    }
    // vertical stroke of the L
    if u >= -0.115 && u <= 0.015 && v >= -0.235 && v <= 0.235 {
        return true;
    }
    // horizontal stroke of the L
    if u >= -0.115 && u <= 0.215 && v >= 0.115 && v <= 0.235 {
        return true;
    }
    false
}

/// Draws the logo with 3x3 supersampling so the edges are clean.
pub fn paint_logo<C: Canvas>(c: &mut C, l: &Layout) {
    let side = l.logo_side;
    if side == 0 {
        return;
    }
    let s = side as f32;
    let mut py = 0;
    while py < side {
        let mut px = 0;
        while px < side {
            let mut cov = 0u32;
            let mut sy = 0;
            while sy < 3 {
                let mut sx = 0;
                while sx < 3 {
                    let fx = (px as f32 + (sx as f32 + 0.5) / 3.0) / s - 0.5;
                    let fy = (py as f32 + (sy as f32 + 0.5) / 3.0) / s - 0.5;
                    if inside(fx, fy) {
                        cov += 1;
                    }
                    sx += 1;
                }
                sy += 1;
            }
            if cov > 0 {
                let alpha = cov * 255 / 9;
                c.set(l.logo_x + px, l.logo_y + py, blend(FG, BG, alpha));
            }
            px += 1;
        }
        py += 1;
    }
}

/// Track plus filled part.  `progress` in 0.0..=1.0, no percentage text anywhere.
pub fn paint_bar<C: Canvas>(c: &mut C, l: &Layout, progress: f32) {
    let p = if progress < 0.0 {
        0.0
    } else if progress > 1.0 {
        1.0
    } else {
        progress
    };
    fill(c, l.bar_x, l.bar_y, l.bar_w, l.bar_h, TRACK);
    let filled = (l.bar_w as f32 * p) as u32;
    if filled > 0 {
        fill(c, l.bar_x, l.bar_y, filled.min(l.bar_w), l.bar_h, FG);
    }
}

/// Full repaint: background, logo, bar.
pub fn paint_all<C: Canvas>(c: &mut C, l: &Layout, progress: f32) {
    paint_bg(c);
    paint_logo(c, l);
    paint_bar(c, l, progress);
}

/// The bar turns red and stays there: no text, no percentages.
pub fn paint_error<C: Canvas>(c: &mut C, l: &Layout) {
    fill(c, l.bar_x, l.bar_y, l.bar_w, l.bar_h, ERR);
}
