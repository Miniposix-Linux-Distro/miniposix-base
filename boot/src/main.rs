#![no_std]
#![no_main]

//! UEFI loader for LipOS.
//!
//! 1. paints the boot screen (logo + progress bar) into the GOP framebuffer,
//! 2. reads `/vmlinuz` from the ESP,
//! 3. loads it through the kernel's EFI stub with the root filesystem
//!    described on the command line,
//! 4. starts it.  PID1 then continues the same progress bar through `/dev/fb0`.

extern crate alloc;

mod gop;

use alloc::vec::Vec;
use core::time::Duration;
use gop::GopCanvas;
use splash::Canvas;
use uefi::boot::{self, LoadImageSource};
use uefi::cstr16;
use uefi::entry;
use uefi::fs::FileSystem;
use uefi::prelude::*;
use uefi::proto::loaded_image::LoadedImage;
use uefi::proto::media::fs::SimpleFileSystem;

/// The root partition is found by its GPT name, so the image can be rebuilt
/// (and the loader recompiled) without chasing a random PARTUUID.
const CMDLINE: &str = concat!(
    "root=PARTLABEL=LIPOS_ROOT rootfstype=btrfs rootwait rw init=/sbin/init ",
    "console=tty0 console=ttyS0,115200n8 ",
    "quiet loglevel=3 vt.global_cursor_default=0"
);

#[entry]
fn main() -> Status {
    if uefi::helpers::init().is_err() {
        return Status::ABORTED;
    }

    let mut canvas = match GopCanvas::new() {
        Some(c) => c,
        None => {
            // No graphics mode: the kernel will still boot, just without a splash.
            boot::stall(Duration::from_secs(1));
            return Status::UNSUPPORTED;
        }
    };
    let (w, h) = canvas.dimensions();
    let layout = splash::Layout::new(w, h);
    splash::paint_all(&mut canvas, &layout, 0.04);

    let kernel = match read_kernel() {
        Some(k) => k,
        None => {
            splash::paint_error(&mut canvas, &layout);
            boot::stall(Duration::from_secs(5));
            return Status::NOT_FOUND;
        }
    };
    splash::paint_bar(&mut canvas, &layout, 0.35);

    let child = match boot::load_image(
        boot::image_handle(),
        LoadImageSource::FromBuffer {
            buffer: &kernel,
            file_path: None,
        },
    ) {
        Ok(handle) => handle,
        Err(_) => {
            splash::paint_error(&mut canvas, &layout);
            boot::stall(Duration::from_secs(5));
            return Status::LOAD_ERROR;
        }
    };
    splash::paint_bar(&mut canvas, &layout, 0.60);

    // The command line must stay alive until StartImage: the kernel reads it
    // from LoadedImage::LoadOptions while starting, so no early drop here.
    let mut options: Vec<u8> = Vec::with_capacity(CMDLINE.len() * 2 + 2);
    for unit in CMDLINE.encode_utf16() {
        options.extend_from_slice(&unit.to_le_bytes());
    }
    options.extend_from_slice(&[0, 0]);
    if let Ok(mut loaded) = boot::open_protocol_exclusive::<LoadedImage>(child) {
        // SAFETY: `options` outlives start_image below.
        unsafe { loaded.set_load_options(options.as_ptr(), options.len() as u32) };
    }
    splash::paint_bar(&mut canvas, &layout, 0.78);

    let status = match boot::start_image(child) {
        Ok(()) => Status::SUCCESS,
        Err(_) => {
            splash::paint_error(&mut canvas, &layout);
            boot::stall(Duration::from_secs(5));
            Status::LOAD_ERROR
        }
    };
    // Kernel took over; only reached when StartImage failed.
    drop(options);
    status
}

fn read_kernel() -> Option<Vec<u8>> {
    let handle = boot::get_handle_for_protocol::<SimpleFileSystem>().ok()?;
    let sfs = boot::open_protocol_exclusive::<SimpleFileSystem>(handle).ok()?;
    let mut fs = FileSystem::new(sfs);
    fs.read(cstr16!("\\vmlinuz")).ok()
}
