#!/usr/bin/env bash
# Phase 3: build the stage-1 initramfs (static BusyBox + stage1/init).
#
#   -> $BUILD_DIR/initramfs.cpio.gz   (a few MB; GRUB loads it with the kernel)
#   -> $BUILD_DIR/busybox-static      (also installed into the rootfs, for cttyhack)
#
# Stage 1 only finds the TENSOROS partition, mounts tensoros/rootfs.squashfs
# with a RAM overlay and switch_roots into the real /init (see stage1/init).
#
# Idempotent: BusyBox is downloaded and built once.
#
# Environment overrides:
#   BUILD_DIR, JOBS        see common.sh
#   BUSYBOX_VERSION        default 1.36.1
#   BUSYBOX_SHA256         expected tarball checksum
#   SOURCE_DATE_EPOCH      timestamp for BusyBox's build banner and every file in
#                          the cpio (default: the repo's last commit), so two
#                          builds of the same inputs give the same bytes
#                          (scripts/repro_check.sh compares them)

source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

BUSYBOX_VERSION="${BUSYBOX_VERSION:-1.36.1}"
BUSYBOX_SHA256="${BUSYBOX_SHA256:-b8cc24c9574d809e7279c3be349795c5d5ceb6fdf19ca709f80cde50e47de314}"
BUSYBOX_URL="https://busybox.net/downloads/busybox-${BUSYBOX_VERSION}.tar.bz2"

DL_DIR="$BUILD_DIR/dl"
BB_SRC="$BUILD_DIR/busybox-${BUSYBOX_VERSION}"
TOOLS_DIR="$BUILD_DIR/tools"
STAGE1="$BUILD_DIR/stage1"
OUT="$BUILD_DIR/initramfs.cpio.gz"
KSRC="$BUILD_DIR/linux"

mkdir -p "$DL_DIR" "$TOOLS_DIR"
SOURCE_DATE_EPOCH="${SOURCE_DATE_EPOCH:-$(git -c safe.directory="$REPO_DIR" -C "$REPO_DIR" log -1 --format=%ct 2>/dev/null || true)}"
[[ "$SOURCE_DATE_EPOCH" =~ ^[0-9]+$ ]] || die "SOURCE_DATE_EPOCH not set and no git history to take it from"
export SOURCE_DATE_EPOCH

# --- 1. BusyBox (static) -----------------------------------------------------------------
tarball="$DL_DIR/busybox-${BUSYBOX_VERSION}.tar.bz2"
if [[ ! -f "$tarball" ]]; then
  log "Downloading $BUSYBOX_URL"
  wget -q -O "$tarball.part" "$BUSYBOX_URL"
  mv "$tarball.part" "$tarball"
fi
echo "$BUSYBOX_SHA256  $tarball" | sha256sum -c --quiet - \
  || die "Checksum mismatch for $tarball (delete it to re-download)"
[[ -d "$BB_SRC" ]] || { log "Extracting BusyBox $BUSYBOX_VERSION"; tar -xjf "$tarball" -C "$BUILD_DIR"; }

cd "$BB_SRC"
# Rebuilt when the timestamp changes too (it is in BusyBox's banner).
if [[ ! -x busybox ]] || ! grep -qx 'CONFIG_STATIC=y' .config 2>/dev/null \
   || [[ "$(cat .tensoros-epoch 2>/dev/null)" != "$SOURCE_DATE_EPOCH" ]]; then
  log "Configuring BusyBox (defconfig + static)"
  make -s defconfig >/dev/null
  set_bb() {  # set_bb SYMBOL y|n
    sed -i -E "/^(# )?CONFIG_$1[ =]/d" .config
    if [[ "$2" == y ]]; then echo "CONFIG_$1=y" >> .config; else echo "# CONFIG_$1 is not set" >> .config; fi
  }
  set_bb STATIC y
  set_bb TC n                  # doesn't build against kernel headers >= 6.8; not needed
  set_bb SHA1_HWACCEL n        # asm fails with some toolchains
  set_bb SHA256_HWACCEL n
  { yes "" || true; } | make -s oldconfig >/dev/null
  log "Building BusyBox with $JOBS jobs"
  make -s -j"$JOBS" busybox 2>&1 | grep -vE 'warning: Using .* in statically linked' || true
  echo "$SOURCE_DATE_EPOCH" > .tensoros-epoch
fi
[[ -x busybox ]] && file busybox | grep -q 'statically linked' || die "static BusyBox build failed"
install -m 0755 busybox "$BUILD_DIR/busybox-static"

# --- 2. gen_init_cpio (device nodes without root) ------------------------------------------
GEN_INIT_CPIO="$TOOLS_DIR/gen_init_cpio"
if [[ ! -x "$GEN_INIT_CPIO" || "$KSRC/usr/gen_init_cpio.c" -nt "$GEN_INIT_CPIO" ]]; then
  [[ -f "$KSRC/usr/gen_init_cpio.c" ]] || die "Kernel source not found; run 01_build_kernel.sh first"
  gcc -O2 -o "$GEN_INIT_CPIO" "$KSRC/usr/gen_init_cpio.c"
fi

# --- 3. Assemble stage 1 (recreated every run) ----------------------------------------------
log "Assembling stage-1 initramfs"
rm -rf "$STAGE1"
mkdir -p "$STAGE1"/{bin,sbin,proc,sys,dev,run,newroot}
install -m 0755 "$BB_SRC/busybox" "$STAGE1/bin/busybox"
# Only the applets stage 1 uses.
for a in sh mount umount mkdir cat cut sleep findfs blkid switch_root setsid cttyhack ls dmesg echo losetup; do
  ln -s busybox "$STAGE1/bin/$a"
done
sed 's/\r$//' "$REPO_DIR/stage1/init" > "$STAGE1/init"
chmod 0755 "$STAGE1/init"
sh -n "$STAGE1/init" || die "stage1/init has a syntax error"

# --- 4. Package -----------------------------------------------------------------------
# Same bytes for the same inputs: fixed timestamps, sorted names, inode numbers
# renumbered (--reproducible), no name or time in the gzip header (-n).
if command -v zstd >/dev/null; then COMPRESS="zstd -q -T0 -19"; else COMPRESS="gzip -9 -n"; fi
find "$STAGE1" -exec touch -h -d "@$SOURCE_DATE_EPOCH" {} +
{
  "$GEN_INIT_CPIO" -t "$SOURCE_DATE_EPOCH" <(printf 'dir /dev 0755 0 0\nnod /dev/console 0600 0 0 c 5 1\nnod /dev/null 0666 0 0 c 1 3\n')
  (cd "$STAGE1" && find . -mindepth 1 | LC_ALL=C sort | cpio --quiet -o -H newc --owner=+0:+0 --reproducible)
} | $COMPRESS > "$OUT.part"
mv "$OUT.part" "$OUT"
log "Done: $OUT ($(du -h "$OUT" | cut -f1), ${COMPRESS%% *})"
