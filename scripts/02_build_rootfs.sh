#!/usr/bin/env bash
# Phase 1, step 2: build the TensorOS initramfs.
#
#   static BusyBox + minimal glibc runtime + rootfs_overlay/ (incl. /init)
#   -> $BUILD_DIR/initramfs.cpio.gz
#
# Idempotent: BusyBox is downloaded and built once (make rebuilds only on
# config changes); the rootfs staging tree is recreated from scratch each run.
#
# Environment overrides:
#   BUILD_DIR, JOBS        see common.sh
#   BUSYBOX_VERSION        default 1.36.1
#   BUSYBOX_SHA256         expected tarball checksum

source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

BUSYBOX_VERSION="${BUSYBOX_VERSION:-1.36.1}"
BUSYBOX_SHA256="${BUSYBOX_SHA256:-b8cc24c9574d809e7279c3be349795c5d5ceb6fdf19ca709f80cde50e47de314}"
BUSYBOX_URL="https://busybox.net/downloads/busybox-${BUSYBOX_VERSION}.tar.bz2"

DL_DIR="$BUILD_DIR/dl"
BB_SRC="$BUILD_DIR/busybox-${BUSYBOX_VERSION}"
TOOLS_DIR="$BUILD_DIR/tools"
ROOTFS="$BUILD_DIR/rootfs"
OVERLAY="$REPO_DIR/rootfs_overlay"
OUT="$BUILD_DIR/initramfs.cpio.gz"
KSRC="$BUILD_DIR/linux"

mkdir -p "$DL_DIR" "$TOOLS_DIR"

# --- 1. BusyBox source ------------------------------------------------------------
tarball="$DL_DIR/busybox-${BUSYBOX_VERSION}.tar.bz2"
if [[ ! -f "$tarball" ]]; then
  log "Downloading $BUSYBOX_URL"
  wget -q -O "$tarball.part" "$BUSYBOX_URL"
  mv "$tarball.part" "$tarball"
fi
echo "$BUSYBOX_SHA256  $tarball" | sha256sum -c --quiet - \
  || die "Checksum mismatch for $tarball (delete it to re-download)"

if [[ ! -d "$BB_SRC" ]]; then
  log "Extracting BusyBox $BUSYBOX_VERSION"
  tar -xjf "$tarball" -C "$BUILD_DIR"
fi

# --- 2. Configure + build BusyBox (static) ----------------------------------------------
cd "$BB_SRC"
log "Configuring BusyBox (defconfig + static)"
make -s defconfig >/dev/null   # prints every option with its default; noise
set_bb() {  # set_bb SYMBOL y|n
  sed -i -E "/^(# )?CONFIG_$1[ =]/d" .config
  if [[ "$2" == y ]]; then echo "CONFIG_$1=y" >> .config
  else echo "# CONFIG_$1 is not set" >> .config; fi
}
set_bb STATIC y
# 'tc' doesn't build against kernel headers >= 6.8 (CBQ was removed). Not needed.
set_bb TC n
# SHA hardware-accel asm fails to build with some toolchains; plain C is fine here.
set_bb SHA1_HWACCEL n
set_bb SHA256_HWACCEL n
{ yes "" || true; } | make -s oldconfig >/dev/null   # '|| true': yes dies of SIGPIPE under pipefail

grep -qx 'CONFIG_STATIC=y' .config || die "BusyBox CONFIG_STATIC did not stick"

log "Building BusyBox with $JOBS jobs"
make -s -j"$JOBS" busybox 2>&1 | grep -vE 'warning: Using .* in statically linked' || true
[[ -x busybox ]] || die "BusyBox build failed"
file busybox | grep -q 'statically linked' || die "busybox is not statically linked"

# --- 3. glibc test program ----------------------------------------------------------
# A small dynamically linked C++ program: proves the loader, libc, libm,
# libstdc++ and libgcc_s in the initramfs actually work.
GLIBC_TEST="$TOOLS_DIR/tensoros-glibc-test"
cat > "$TOOLS_DIR/glibc_test.cpp" <<'EOF'
#include <gnu/libc-version.h>
#include <cmath>
#include <iostream>
#include <string>
#include <stdexcept>
int main() {
  try { throw std::runtime_error("unwind"); }        // exercises libgcc_s
  catch (const std::exception &) {}
  std::string v = gnu_get_libc_version();          // libc
  double r = std::sqrt(2.0);                       // libm
  std::cout << "OK (glibc " << v << ", sqrt2=" << r << ")" << std::endl;  // libstdc++
  return r > 1.41 && r < 1.42 ? 0 : 1;
}
EOF
g++ -O2 -o "$GLIBC_TEST" "$TOOLS_DIR/glibc_test.cpp"

# --- 4. gen_init_cpio (lets us create /dev/console without root) ----------------
GEN_INIT_CPIO="$TOOLS_DIR/gen_init_cpio"
if [[ ! -x "$GEN_INIT_CPIO" || "$KSRC/usr/gen_init_cpio.c" -nt "$GEN_INIT_CPIO" ]]; then
  [[ -f "$KSRC/usr/gen_init_cpio.c" ]] || die "Kernel source not found; run 01_build_kernel.sh first"
  gcc -O2 -o "$GEN_INIT_CPIO" "$KSRC/usr/gen_init_cpio.c"
fi

# --- 5. Assemble rootfs ----------------------------------------------------------------
log "Assembling rootfs in $ROOTFS"
rm -rf "$ROOTFS"
mkdir -p "$ROOTFS"/{bin,sbin,etc,proc,sys,dev,tmp,run,root,lib,lib64,usr/bin,usr/sbin,usr/lib,var/log}
chmod 1777 "$ROOTFS/tmp"
chmod 0700 "$ROOTFS/root"

make -s CONFIG_PREFIX="$ROOTFS" install >/dev/null
rm -f "$ROOTFS/linuxrc"

# Copy a library (resolving symlinks) to the same path inside the rootfs.
copy_lib() {
  local src="$1"
  [[ -e "$src" ]] || die "Library not found: $src"
  mkdir -p "$ROOTFS$(dirname "$src")"
  cp -L "$src" "$ROOTFS$src"
}

log "Adding glibc runtime from the build host"
install -m 0755 "$GLIBC_TEST" "$ROOTFS/usr/bin/tensoros-glibc-test"
# Everything the test program links against (loader, libc, libm, libstdc++, libgcc_s)...
while read -r lib; do
  copy_lib "$lib"
done < <(ldd "$GLIBC_TEST" | grep -oE '/[^ ]+\.so[^ ]*')
# ...plus the libs llama-server and the NVIDIA userspace driver commonly need.
LIBDIR="$(dirname "$(ldd "$GLIBC_TEST" | grep -oE '/[^ ]+/libc\.so\.6')")"
for extra in libpthread.so.0 libdl.so.2 librt.so.1 libresolv.so.2; do
  copy_lib "$LIBDIR/$extra"
done

log "Applying overlay from $OVERLAY"
cp -a "$OVERLAY/." "$ROOTFS/"
find "$ROOTFS" -name '.gitkeep' -delete
chmod 0755 "$ROOTFS/init" "$ROOTFS/usr/share/udhcpc/default.script"
# The repo may have been edited on Windows; strip any CRLFs from text files.
sed -i 's/\r$//' "$ROOTFS/init" "$ROOTFS/usr/share/udhcpc/default.script" "$ROOTFS"/etc/*
touch "$ROOTFS/etc/resolv.conf"

# --- 6. Package -----------------------------------------------------------------
log "Packaging $OUT"
# Archive 1: device nodes (needs no root thanks to gen_init_cpio).
# Archive 2: the rootfs tree, owned by root.
# The kernel unpacks concatenated cpio archives in order.
{
  "$GEN_INIT_CPIO" <(printf 'dir /dev 0755 0 0\nnod /dev/console 0600 0 0 c 5 1\nnod /dev/null 0666 0 0 c 1 3\n')
  (cd "$ROOTFS" && find . -mindepth 1 | LC_ALL=C sort | cpio --quiet -o -H newc --owner=+0:+0)
} | gzip -9 > "$OUT.part"
mv "$OUT.part" "$OUT"

log "Done: $OUT ($(du -h "$OUT" | cut -f1)), rootfs $(du -sh "$ROOTFS" | cut -f1) uncompressed"
