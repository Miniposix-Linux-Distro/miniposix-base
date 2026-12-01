//! Paints the boot screen straight into the UEFI GOP framebuffer.

use splash::Canvas;
use uefi::boot;
use uefi::proto::console::gop::{GraphicsOutput, PixelFormat};

pub struct GopCanvas {
    fb: *mut u8,
    size: usize,
    w: u32,
    h: u32,
    stride: u32,
    bgr: bool,
}

impl GopCanvas {
    pub fn new() -> Option<GopCanvas> {
        let handle = boot::get_handle_for_protocol::<GraphicsOutput>().ok()?;
        let mut gop = boot::open_protocol_exclusive::<GraphicsOutput>(handle).ok()?;
        let info = gop.current_mode_info();
        if info.pixel_format() == PixelFormat::BltOnly {
            return None;
        }
        let (w, h) = info.resolution();
        let stride = info.stride();
        let bgr = info.pixel_format() == PixelFormat::Bgr;

        let (fb, size) = {
            let mut fb = gop.frame_buffer();
            (fb.as_mut_ptr(), fb.size())
        };

        Some(GopCanvas {
            fb,
            size,
            w: w as u32,
            h: h as u32,
            stride: stride as u32,
            bgr,
        })
    }
}

impl Canvas for GopCanvas {
    fn dimensions(&self) -> (u32, u32) {
        (self.w, self.h)
    }

    fn set(&mut self, x: u32, y: u32, rgb: [u8; 3]) {
        if x >= self.w || y >= self.h {
            return;
        }
        let off = (y as usize * self.stride as usize + x as usize) * 4;
        if off + 3 >= self.size {
            return;
        }
        // SAFETY: the framebuffer stays mapped until ExitBootServices, which the
        // kernel does after taking over from this image.
        unsafe {
            let p = self.fb.add(off);
            if self.bgr {
                *p = rgb[2];
                *p.add(1) = rgb[1];
                *p.add(2) = rgb[0];
            } else {
                *p = rgb[0];
                *p.add(1) = rgb[1];
                *p.add(2) = rgb[2];
            }
            *p.add(3) = 0xFF;
        }
    }
}
