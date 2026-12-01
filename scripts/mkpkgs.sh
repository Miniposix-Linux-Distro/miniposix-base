#!/usr/bin/env bash
# Builds build/repo: the package repository that ships inside the image and
# serves both `pkg-base install system` and `pkg-base repair`. The same layout
# is what a remote repository (git) has to contain.
#
#   index.tsv             name \t version \t deps \t essential \t group \t desc
#   pkgs/NAME/MANIFEST    type \t mode \t path \t target
#   pkgs/NAME/PKGINFO     the index.tsv line of this package
#   pkgs/NAME/files/...   payload mirrored onto /
set -euo pipefail

REPO="$(cd "$(dirname "$0")/.." && pwd)"
B="$REPO/build"
ROOTFS="$B/rootfs"
OUT="$B/repo"
VER="${LIPOS_VERSION:-0.1}"

[ -d "$ROOTFS" ] || { echo "mkpkgs: $ROOTFS missing, run scripts/build.sh" >&2; exit 1; }

rm -rf "$OUT"
mkdir -p "$OUT/pkgs"
PKG_NAMES=()

mkpkg() {
  local name=$1 pkgver=$2 deps=$3 ess=$4 group=$5 desc=$6
  shift 6
  local dst="$OUT/pkgs/$name" p
  rm -rf "$dst"
  mkdir -p "$dst/files"

  for p in "$@"; do
    if [ ! -e "$ROOTFS$p" ]; then
      echo "    ! $name: $p is missing, skipped"
      continue
    fi
    mkdir -p "$dst/files$(dirname "$p")"
    cp -a "$ROOTFS$p" "$dst/files$p"
  done

  # the package database and the repository cache never belong to a package
  rm -rf "$dst/files/var/lib/pkg" "$dst/files/var/cache/pkg"

  (
    cd "$dst/files"
    find . -mindepth 1 -printf '%y\t%m\t%p\t%l\n'
  ) | awk -F'\t' 'BEGIN{OFS="\t"} {
        p = $3; sub(/^\./, "", p); if (p == "") p = "/"
        t = $4; if (t == "") t = "-"
        print $1, $2, p, t
      }' | LC_ALL=C sort -t$'\t' -k3,3 > "$dst/MANIFEST"

  printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$name" "$pkgver" "$deps" "$ess" "$group" "$desc" > "$dst/PKGINFO"
  # one value per file: no ambiguous field parsing anywhere later on
  printf '%s\n' "$pkgver" > "$dst/VERSION"
  printf '%s\n' "$deps" > "$dst/DEPS"
  printf '%s\n' "$ess" > "$dst/ESS"
  printf '%s\n' "$group" > "$dst/GROUP"
  PKG_NAMES+=("$name")
  echo "    $name-$pkgver: $(grep -c '' "$dst/MANIFEST") entries"
}

echo "==> packages"
mkpkg lipos-base "$VER" "" 1 system \
  "LipOS userland: init, shell, applets and configuration" \
  /bin /sbin /usr /etc /root /home /var /dev /proc /sys /run /tmp /mnt

mkpkg lipos-kernel "$VER" "lipos-base" 1 system \
  "LipOS kernel (vmlinuz)" \
  /boot/vmlinuz

mkpkg lipos-boot "$VER" "lipos-base,lipos-kernel" 1 system \
  "UEFI boot loader (BOOTX64.EFI)" \
  /boot/EFI

echo "==> index"
{
  for n in "${PKG_NAMES[@]}"; do
    cat "$OUT/pkgs/$n/PKGINFO"
  done
} | LC_ALL=C sort > "$OUT/index.tsv"

echo "==> installed database in the image"
DB="$ROOTFS/var/lib/pkg"
rm -rf "$DB"
mkdir -p "$DB/db"
for n in "${PKG_NAMES[@]}"; do
  mkdir -p "$DB/db/$n"
  cp "$OUT/pkgs/$n/MANIFEST" "$DB/db/$n/MANIFEST"
  cp "$OUT/pkgs/$n/VERSION" "$DB/db/$n/VERSION"
  cp "$OUT/pkgs/$n/DEPS" "$DB/db/$n/DEPS"
  cp "$OUT/pkgs/$n/GROUP" "$DB/db/$n/GROUP"
  cp "$OUT/pkgs/$n/ESS" "$DB/db/$n/ESS"
  printf '%s\n' local > "$DB/db/$n/REPO"
done
printf '%s\n' "${PKG_NAMES[@]}" > "$DB/world"

mkdir -p "$ROOTFS/var/cache/pkg"
rm -rf "$ROOTFS/var/cache/pkg/repo"
cp -a "$OUT" "$ROOTFS/var/cache/pkg/repo"

echo "==> $OUT ($(du -sh "$OUT" | cut -f1), $(grep -c '' "$OUT/index.tsv") packages)"
