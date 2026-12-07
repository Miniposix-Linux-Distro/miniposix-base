.POSIX:
# Miniposix top-level Makefile (POSIX make compatible where possible)
# Host GNU make is allowed for convenience.

ROOT := $(CURDIR)
BUILD_DIR := $(ROOT)/build
ROOTFS := $(BUILD_DIR)/rootfs
ISO := $(BUILD_DIR)/miniposix-base-x86_64.iso
EDITION ?=

SHELL := /bin/sh

.PHONY: all clean kernel userland iso test toolchain libc init network crypto packages native rootfs image prepare lint edition

all: prepare toolchain kernel libc userland init network crypto native rootfs image

prepare:
	$(SHELL) $(ROOT)/scripts/00-prepare-host.sh

toolchain: prepare
	$(SHELL) $(ROOT)/scripts/01-build-cross-toolchain.sh

kernel: toolchain
	$(SHELL) $(ROOT)/scripts/02-build-kernel.sh

libc: toolchain
	$(SHELL) $(ROOT)/scripts/03-build-libc.sh

userland: libc
	$(SHELL) $(ROOT)/scripts/04-build-userland.sh

init: libc
	$(SHELL) $(ROOT)/scripts/05-build-init.sh

network: libc
	$(SHELL) $(ROOT)/scripts/06-build-network.sh

crypto: libc
	$(SHELL) $(ROOT)/scripts/07-build-crypto.sh

packages: crypto
	$(SHELL) $(ROOT)/scripts/10-build-packages.sh

native: libc
	$(SHELL) $(ROOT)/scripts/11-build-native-toolchain.sh

rootfs: kernel userland init network crypto packages native
	$(SHELL) $(ROOT)/scripts/08-populate-rootfs.sh

image: kernel rootfs
	$(SHELL) $(ROOT)/scripts/09-create-image.sh

iso: image

test:
	$(SHELL) $(ROOT)/tests/qemu-run.sh $(ISO)

edition:
	@test -n "$(EDITION)" || { echo "usage: make edition EDITION=console|ice" >&2; exit 2; }
	$(SHELL) $(ROOT)/scripts/12-build-edition.sh "$(EDITION)"

lint:
	shellcheck -s sh $(ROOT)/scripts/*.sh $(ROOT)/scripts/pkg $(ROOT)/scripts/12-build-edition.sh $(ROOT)/packages/*/build $(ROOT)/editions/*/packages/*/build $(ROOT)/rootfs-overlay/usr/bin/pkg $(ROOT)/rootfs-overlay/usr/sbin/miniposix-install $(ROOT)/rootfs-overlay/usr/sbin/useradd $(ROOT)/rootfs-overlay/usr/sbin/userdel $(ROOT)/rootfs-overlay/etc/s6-linux-init/skel/* $(ROOT)/rootfs-overlay/etc/s6-rc/*/run $(ROOT)/rootfs-overlay/etc/s6-rc/*/finish $(ROOT)/rootfs-overlay/etc/s6-rc/*/up $(ROOT)/rootfs-overlay/etc/s6-rc/*/up.sh $(ROOT)/tools/initramfs/init $(ROOT)/tests/*.sh

clean:
	rm -rf $(BUILD_DIR)

distclean: clean
	@echo "distclean: build artifacts removed"
