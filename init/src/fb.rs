//! `/dev/fb0` canvas: PID1 keeps painting the boot screen after the kernel
//! handed over the framebuffer, so the bar keeps moving while services start.

use splash::{paint_all, Canvas, Layout};

pub struct Screen {
    ptr: *mut u8,
    len: usize,
    w: u32,
    h: u32,
    stride: u32,
    layout: Layout,
}

fn read_u32(path: &str) -> Option<u32> {
    std::fs::read_to_string(path).ok()?.trim().parse().ok()
}

impl Screen {
    pub fn open() -> Option<Screen> {
        let base = "/sys/class/graphics/fb0";
        let vs = std::fs::read_to_string(format!("{base}/virtual_size")).ok()?;
        let (w, h) = vs.trim().split_once(',')?;
        let w: u32 = w.parse().ok()?;
        let h: u32 = h.parse().ok()?;
        if w == 0 || h == 0 {
            return None;
        }
        let bpp = read_u32(&format!("{base}/bits_per_pixel"))?;
        if bpp != 32 {
            return None; // only XRGB8888 is painted; anything else boots text-only
        }
        let stride = read_u32(&format!("{base}/stride")).unwrap_or(w * 4);
        if stride < w * 4 {
            return None;
        }
        let len = stride as usize * h as usize;

        let path = std::ffi::CString::new("/dev/fb0").ok()?;
        let fd = unsafe { libc::open(path.as_ptr(), libc::O_RDWR) };
        if fd < 0 {
            return None;
        }
        let ptr = unsafe {
            libc::mmap(
                std::ptr::null_mut(),
                len,
                libc::PROT_READ | libc::PROT_WRITE,
                libc::MAP_SHARED,
                fd,
                0,
            )
        };
        unsafe { libc::close(fd) };
        if ptr == libc::MAP_FAILED {
            return None;
        }

        Some(Screen {
            ptr: ptr as *mut u8,
            len,
            w,
            h,
            stride,
            layout: Layout::new(w, h),
        })
    }

    pub fn paint(&mut self, progress: f32) {
        let layout = self.layout;
        paint_all(self, &layout, progress);
    }

    /// Wipes the boot screen and gives the console a clean page.
    pub fn hand_over_console(&mut self) {
        let _ = self.clear_framebuffer();
        for tty in ["/dev/tty1", "/dev/tty0"] {
            let Ok(path) = std::ffi::CString::new(tty) else {
                continue;
            };
            let fd = unsafe { libc::open(path.as_ptr(), libc::O_WRONLY) };
            if fd >= 0 {
                let seq = b"\x1b[2J\x1b[H\x1b[?25h";
                unsafe { libc::write(fd, seq.as_ptr() as *const _, seq.len()) };
                unsafe { libc::close(fd) };
                break;
            }
        }
    }

    fn clear_framebuffer(&mut self) -> std::io::Result<()> {
        let (w, h) = (self.w, self.h);
        splash::paint_bg(self);
        let _ = (w, h);
        Ok(())
    }
}

impl Canvas for Screen {
    fn dimensions(&self) -> (u32, u32) {
        (self.w, self.h)
    }

    fn set(&mut self, x: u32, y: u32, rgb: [u8; 3]) {
        if x >= self.w || y >= self.h {
            return;
        }
        let off = y as usize * self.stride as usize + x as usize * 4;
        if off + 3 >= self.len {
            return;
        }
        unsafe {
            let p = self.ptr.add(off);
            // XRGB8888 little endian: B, G, R, X
            *p = rgb[2];
            *p.add(1) = rgb[1];
            *p.add(2) = rgb[0];
            *p.add(3) = 0xFF;
        }
    }
}

impl Drop for Screen {
    fn drop(&mut self) {
        unsafe { libc::munmap(self.ptr as *mut libc::c_void, self.len) };
    }
}
