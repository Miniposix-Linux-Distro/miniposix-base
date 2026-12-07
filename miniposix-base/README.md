# Miniposix Base (`miniposix-base`)

`miniposix-base` is the clean, minimalist POSIX.1-2024 foundation of the Miniposix ecosystem for **x86_64**. It is the base layer used by derived seasonal editions.

Current season: **W26** (Winter 2026).

## Ecosystem layout

1. **`miniposix-base` (this repository)** — minimal POSIX base: Linux kernel, `musl`, `sbase/ubase`, `dash`, `s6`/`s6-rc`/`s6-linux-init`/`mdevd`, network, `LibreSSL`, `curl`, `git`, `opendoas` (`doas`/`sudo`), native `gcc/binutils`, `pkg`, `miniposix-install`, `fbsplash`.
2. **`miniposix-console-edition` (`W26`)** — console-focused edition built on top of `miniposix-base` (adds `vis`/`vi`, `dropbear`, `abduco`+`dvtm`, monitoring/docs tooling).
3. **`miniposix-ice-edition` (`W26`)** — desktop edition built on top of `miniposix-base` (seasonal `ice` release, `W26`, Skia/Wayland/DRM-oriented graphical stack).

## Design rules

- Target rootfs has no `systemd`, no GNU userland, no `glibc`, no Python/Perl/Ruby/Node runtime dependencies.
- Target binaries are built static where practical (`-static`, musl).
- Build scripts and package recipes are POSIX `sh` (`#!/bin/sh`, `set -eu`, no bashisms, no `sed -i`).
- Host tools may be used for bootstrapping only.

## Build

```sh
# Full base image
make

# Step by step
make prepare
make toolchain
make kernel
make libc
make userland
make init
make network
make crypto
make packages
make native
make rootfs
make image

# Lint (must pass)
make lint

# Boot base ISO in QEMU
make test
```

Base output: `build/miniposix-base-x86_64.iso`.

## Build a derived edition

Edition definitions live under `editions/` and are layered on top of the built `miniposix-base` rootfs.

```sh
# Build base rootfs first
make rootfs

# Build console edition ISO
make edition EDITION=console

# Build ice edition ISO
make edition EDITION=ice
```

Edition outputs:
- `build/miniposix-console-edition-W26-x86_64.iso`
- `build/miniposix-ice-edition-W26-x86_64.iso`

Each edition provides:
- `editions/<name>-edition/edition.conf` (name/codename/version/package list/ISO name)
- optional `editions/<name>-edition/rootfs-overlay/`
- optional `editions/<name>-edition/packages/*` recipes

The edition builder copies the base rootfs, applies overlay, builds/installs edition packages, updates `/etc/os-release`, and repacks a hybrid Limine ISO.

## Package manager (`pkg`)

`pkg` supports signed binary repositories and local source recipes.

Repository config: `/etc/pkg/repositories` (one repo per line):

```text
# name  url  public_key
miniposix-core  https://github.com/Miniposix-Linux-Distro/miniposix-core/releases/latest/download  /etc/pkg/miniposix-core.pub
# miniposix-extra https://github.com/Miniposix-Linux-Distro/miniposix-extra/releases/latest/download /etc/pkg/miniposix-extra.pub
```

Indexes are stored in `/var/lib/pkg/indexes/<repo>/index` and verified against `<repo>/index.sig` with `openssl dgst -sha256 -verify`.

Commands:

```sh
pkg update                 # refresh + verify indexes for all configured repos
pkg search [pattern]       # search all repos (shows source repo)
pkg install <name>         # install from repos (repo priority = file order), fallback to source recipe
pkg upgrade [name]         # upgrade installed package(s) if repo version differs
pkg build <name>           # build local recipe
pkg remove <name>          # remove installed package
pkg list                   # list installed packages
```

## Installed base system highlights

- Boot/init: Limine, `s6` stack, `mdevd`, serial + tty login.
- Userland: `sbase`, `ubase`, `dash`, `nawk`, `bsdtar`/`tar`, `diffutils`, `patch`, `gzip`/`xz`/`zstd`.
- Network/crypto: `iproute2`, `sdhcp`, `LibreSSL`, `curl` (CA bundle), `git` (`git-remote-https`).
- System tools: `util-linux` basics, `e2fsprogs`, `dosfstools`, `doas/sudo`, `vis`/`vi`, `top`.
- Self-hosting: native `gcc/binutils/make` inside target.
- Installer: `miniposix-install` (GPT + FAT32 ESP + ext4 root, BIOS+UEFI Limine).

## Console edition starter packages

`editions/console-edition/packages/` includes static POSIX recipes for:
- `dropbear` — compact SSH client/server (`dbclient`, `dropbearkey`, `scp`, service helper)
- `abduco` — session detach/attach
- `dvtm` — terminal tiling/window manager (pairs with `abduco` as a `tmux`-like workflow)

These are built by `make edition EDITION=console`.

## Repository naming

This source tree is the **`miniposix-base`** project/repository. Derived products (`miniposix-console-edition`, `miniposix-ice-edition`) are built from this base and may live in separate repositories or release pipelines.

## License

See `LICENSE`.
