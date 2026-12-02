# musl-cross-make config for Miniposix x86_64
TARGET = x86_64-linux-musl
# OUTPUT is set by scripts/01-build-cross-toolchain.sh
# OUTPUT = $(PWD)/build/toolchain

# Versions - known-good defaults; override via env or edit as needed.
# musl-cross-make ships known versions in sources/; leave unset to use defaults
# unless pinning is required. For reproducibility we pin common stable choices.
# BINUTILS_VER =
# GCC_VER =
# MUSL_VER =
# LINUX_VER =

# Build options
# Static toolchain pieces where possible; musl-cross-make handles details.
GCC_CONFIG += --disable-multilib
