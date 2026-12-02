# Miniposix

Minimalist POSIX.1-2024-oriented Linux distribution for **x86_64**, built from source with a strict separation between host build tools and target rootfs contents.

## Goals

- **Target rootfs:** no `systemd`, no GNU userland, no `glibc`, no Python/Perl/Ruby/Node interpreters.
- **Target libc/userland:** `musl`, `sbase`, `ubase`, `dash` (`/bin/sh`), `nawk`, `bmake`-friendly tooling avoided at runtime, `libarchive` (`bsdtar`).
- **Init/service stack:** `skalibs` -> `execline` -> `s6` -> `s6-linux-init` -> `mdevd`.
- **Boot:** Limine 8.x+ producing a hybrid BIOS+UEFI ISO with Linux kernel + initramfs.
- **Package format:** KISS-style recipes with a minimal POSIX `sh` package manager.

## Host Dependencies

Host machine may use these for bootstrapping/cross-compilation/image creation:

- POSIX `sh`, `awk`, `sed`, `grep`, `find`, `patch`, `tar`, `xz`, `gzip`, `cpio`
- `git`, `curl` or `wget`, `sha256sum`, `file`
- `gcc`, `g++`, `make` (GNU make allowed on host), `bison`, `flex`, `bc`, `perl`
- `xorriso`, `mtools` (for ISO/UEFI image creation)
- `qemu-system-x86_64`, `ovmf` (for testing, optional)
- `shellcheck` (for script validation)

On Debian/Ubuntu:

```sh
sudo apt-get install build-essential git curl wget file patch \
  bc bison flex libelf-dev libssl-dev perl xz-utils gzip cpio \
  xorriso mtools shellcheck qemu-system-x86 ovmf
```

## Repository Layout

See the task specification. Key directories:

- `scripts/` - POSIX `sh` build pipeline (`set -eu`, shellcheck-clean).
- `config/` - kernel and musl-cross-make config.
- `packages/` - KISS-style package recipes (`build`, `sources`, `checksums`, `version`).
- `rootfs-overlay/` - static files copied into target rootfs.
- `patches/` - unified diffs applied with `patch -p1`.
- `boot/` - Limine configuration.
- `tests/` - QEMU smoke test and POSIX test harness.

## Build Pipeline

```sh
# Full build (creates build/miniposix-x86_64.iso)
make

# Or step by step
make prepare
make toolchain
make kernel
make libc
make userland
make init
make network
make crypto
make rootfs
make image

# Lint scripts
make lint

# Boot in QEMU (serial console)
make test

# Clean build artifacts
make clean
```

Build artifacts are placed under `build/` (ignored by git). Logs are written to `build/logs/` with timestamps.

## Build Stages

| Stage | Script | Output | Success Criteria |
|---|---|---|---|
| 0 | `00-prepare-host.sh` | `build/` dirs | required host tools present |
| 1 | `01-build-cross-toolchain.sh` | `build/toolchain/bin/x86_64-linux-musl-gcc` | static test binary compiles and runs |
| 2 | `02-build-kernel.sh` | `build/boot/vmlinuz`, headers in `build/rootfs/usr/include` | `file` reports Linux kernel x86-64 boot executable |
| 3 | `03-build-libc.sh` | musl headers + `libc.a` in rootfs | static link against musl works |
| 4 | `04-build-userland.sh` | sbase, ubase, dash, nawk, bsdtar | binaries present and statically linked |
| 5 | `05-build-init.sh` | skalibs/execline/s6/s6-linux-init/mdevd | `build/rootfs/sbin/init` exists and executable |
| 6 | `06-build-network.sh` | sdhcp, iproute2 | binaries installed |
| 7 | `07-build-crypto.sh` | LibreSSL | `openssl`/libs installed (static) |
| 8 | `08-populate-rootfs.sh` | populated rootfs, s6-rc compiled db | rootfs overlay applied, init configured |
| 9 | `09-create-image.sh` | `build/miniposix-x86_64.iso` | ISO boots in QEMU BIOS and UEFI |

## Reproducibility & Integrity

- All HTTP/HTTPS downloads are verified with `sha256sum`.
- Git sources are pinned to exact commit hashes.
- Patches are unified diff (`diff -u`) and applied with `patch -p1`.
- Scripts are idempotent: rerunning a stage should skip completed work or rebuild cleanly.
- All `scripts/*.sh` must pass `shellcheck -s sh` with zero errors/warnings.

## Package Manager (`pkg`)

Minimal KISS-compatible package manager in POSIX `sh` at `/usr/bin/pkg`:

- `pkg build <name>` - fetch, verify, build with recipe into `DESTDIR`, pack `.tar.gz`
- `pkg install <name>` - install package and record manifest in `/var/db/pkg/installed/<name>/manifest`
- `pkg remove <name>` - remove files listed in manifest (reverse order)
- `pkg checksum <name>` - verify/generate checksums for sources
- `pkg list` - list installed packages and versions

## Licenses

This repository's build scripts/configuration are MIT licensed (see `LICENSE`).
Built components retain their upstream licenses (GPL-2.0-only for Linux kernel,
MIT for musl, MIT for sbase/ubase/sdhcp, BSD for dash/nawk/libarchive variants as applicable,
ISC for skarnet stack, etc.). Verify upstream license files when distributing images.

## Testing

```sh
# Boot test (serial to stdio, exits on kernel panic/poweroff)
sh tests/qemu-run.sh build/miniposix-x86_64.iso

# Open POSIX Test Suite (requires built rootfs/toolchain)
sh tests/posix-tests.sh
```

## Notes

- Target binaries are built with `-static` against musl.
- `/bin/sh` is `dash` (symlinked).
- `resolv.conf` is managed as `/etc/resolv.conf -> /run/resolv.conf` for runtime DHCP updates.
- The ISO includes serial console (`ttyS0,115200`) for headless/QEMU use.
