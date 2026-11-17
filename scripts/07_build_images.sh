#!/usr/bin/env bash
# Phase 4: flashable USB images, for Rufus, balenaEtcher, Raspberry Pi Imager or dd.
#
#   -> $BUILD_DIR/images/tensoros-<version>-lite.img.xz    the OS, no model (add your own)
#   -> $BUILD_DIR/images/tensoros-<version>-ready.img.xz   the OS + the default model
#   -> $BUILD_DIR/images/SHA256SUMS
#
# One OS (the files 06_build_usb.sh prepared), two data partitions. Layout (MBR),
# the same as a drive written by write_usb.ps1:
#   (legacy BIOS boot code in the MBR and the gap before partition 1)
#   1. FAT32 "TENSOROS"     the OS (boot partition)
#   2. exFAT "TENSOR_DATA"  tensoros.conf, models/: editable from Windows/macOS
# The data partition is only as big as its contents (+ room), so the image stays
# small. On the first boot TensorOS grows it to the end of the stick (marker file
# .tensoros-expand; see "First boot" in rootfs_overlay/init).
#
# The exFAT partition is filled without root: mkfs.exfat formats it, and a small
# helper VM (our own kernel + BusyBox, in QEMU) copies the files in from an ext4
# image (which mke2fs builds without root) and verifies every file's SHA-256.
#
# Environment overrides:
#   VERSION        default v0.3 (must match 06_build_usb.sh)
#   READY_MODELS   models in the Ready image (default: the default model,
#                  Qwen3-8B-Q4_K_M.gguf); the first one is the one tensoros.conf selects
#   IMAGES         which images to build (default "lite ready")
#   COMPRESS=0     leave the .img files uncompressed (for QEMU tests)
#   BASE=debian    images of the Debian-based TensorOS (scripts/debian/20_usb.sh
#                  output; default version v0.4-dev). UEFI only for now: no
#                  legacy BIOS boot code. The first-boot growing is
#                  tensor-expand.service there.

source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

BASE="${BASE:-appliance}"
if [[ "$BASE" == debian ]]; then
  VERSION="${VERSION:-v0.4-dev}"; USB="$BUILD_DIR/debian/usb"; ID="TensorOS $VERSION (Debian base)"
  CONF="$REPO_DIR/rootfs_overlay/usr/share/tensoros/tensoros.conf.default"; BIOS=0
else
  VERSION="${VERSION:-v0.3}"; USB="$BUILD_DIR/usb"; ID="TensorOS $VERSION"
  CONF="$USB/data/tensoros.conf"; BIOS=1
fi
READY_MODELS="${READY_MODELS:-Qwen3-8B-Q4_K_M.gguf}"
IMAGES="${IMAGES:-lite ready}"
COMPRESS="${COMPRESS:-1}"
OUTDIR="${IMAGES_DIR:-$BUILD_DIR/images}"
WORK="$OUTDIR/.work"
KERNEL="$BUILD_DIR/bzImage"
BUSYBOX="$BUILD_DIR/busybox-static"

need=("$USB/boot/tensoros.id" "$USB/boot-partition-mb" "$CONF" "$KERNEL" "$BUSYBOX")
[[ $BIOS == 1 ]] && need+=("$USB/bios/boot.img" "$USB/bios/core.img")
for f in "${need[@]}"; do
  # (the helper VM uses the stage-1 kernel and BusyBox: 01_build_kernel.sh, 02_build_rootfs.sh)
  [[ -e "$f" ]] || die "Missing $f; run scripts/06_build_usb.sh or scripts/debian/20_usb.sh (and the earlier steps) first"
done
for t in mkfs.vfat mcopy mkfs.exfat mke2fs sfdisk qemu-system-x86_64 cpio xz sha256sum; do
  command -v "$t" >/dev/null || die "$t not found (apt install dosfstools mtools exfatprogs e2fsprogs fdisk qemu-system-x86 cpio xz-utils)"
done
grep -qx "$ID" "$USB/boot/tensoros.id" || die "usb/ was built for $(cat "$USB/boot/tensoros.id"), not $VERSION"
BOOT_PART_MB=$(cat "$USB/boot-partition-mb")
mkdir -p "$OUTDIR" "$WORK"

# --- Helper VM: copies a directory tree into an exFAT partition and verifies it ---------
FILLER="$WORK/filler.cpio.gz"
build_filler() {
  local d="$WORK/filler"
  rm -rf "$d"; mkdir -p "$d/bin" "$d/proc" "$d/sys" "$d/dev" "$d/src" "$d/dst"
  cp "$BUSYBOX" "$d/bin/busybox"
  cat > "$d/init" <<'EOF'
#!/bin/busybox sh
/bin/busybox --install -s /bin
mount -t proc proc /proc; mount -t sysfs sysfs /sys; mount -t devtmpfs devtmpfs /dev
# vda: ext4 with the files, vdb: the freshly formatted exFAT partition
ok=0
if mount -t ext4 -o ro /dev/vda /src && mount -t exfat /dev/vdb /dst; then
  cp -r /src/. /dst/ && sync && umount /dst && mount -t exfat -o ro /dev/vdb /dst \
    && (cd /src && find . -type f | sort | xargs sha256sum) > /a \
    && (cd /dst && find . -type f | sort | xargs sha256sum) > /b \
    && cmp /a /b && ok=1
  echo "files: $(wc -l < /a)"
fi
[ "$ok" = 1 ] && echo FILL_OK || echo FILL_FAILED
umount /dst /src 2>/dev/null
poweroff -f
EOF
  chmod +x "$d/init"
  (cd "$d" && find . | cpio -o -H newc --quiet | gzip -1) > "$FILLER"
}
build_filler

fill_exfat() {  # fill_exfat <source dir> <exfat partition image>
  local src=$1 part=$2 srcimg="$WORK/src.ext4" mb
  mb=$(du -smL "$src" | cut -f1); mb=$(( mb + mb / 10 + 128 ))   # + ext4 journal and metadata
  rm -f "$srcimg"
  mke2fs -q -t ext4 -d "$src" "$srcimg" "${mb}M"
  local accel=(); [[ -r /dev/kvm && -w /dev/kvm ]] && accel=(-enable-kvm -cpu host)
  timeout 1800 qemu-system-x86_64 "${accel[@]}" -m 512M -nographic -no-reboot \
    -kernel "$KERNEL" -initrd "$FILLER" -append "console=ttyS0 panic=-1 quiet" \
    -drive "file=$srcimg,if=virtio,format=raw,readonly=on" \
    -drive "file=$part,if=virtio,format=raw" </dev/null > "$WORK/filler.log" 2>&1 || true
  rm -f "$srcimg"
  grep -q FILL_OK "$WORK/filler.log" || { tail -n 20 "$WORK/filler.log" >&2; die "Filling the exFAT data partition failed (log: $WORK/filler.log)"; }
}

# --- One image ---------------------------------------------------------------------------
build_image() {  # build_image <lite|ready>
  local kind=$1 name="tensoros-$VERSION-$1" data="$WORK/data-$1" img="$OUTDIR/tensoros-$VERSION-$1.img"
  log "Building $name.img"
  # Data partition contents: the same defaults a write_usb.ps1 drive gets.
  rm -rf "$data"; mkdir -p "$data/models"
  sed 's/\r$//' "$CONF" | sed 's/$/\r/' > "$data/tensoros.conf"   # Notepad-friendly
  if [[ "$kind" == ready ]]; then
    local m first=""
    for m in $READY_MODELS; do
      [[ -f "$BUILD_DIR/models/$m" ]] || die "Model $m not found; run scripts/fetch_model.sh"
      ln -f "$BUILD_DIR/models/$m" "$data/models/$m" 2>/dev/null || cp "$BUILD_DIR/models/$m" "$data/models/$m"
      sed 's/\r*$/\r/' "$BUILD_DIR/models/${m%.gguf}.LICENSE.txt" > "$data/models/${m%.gguf}.LICENSE.txt"
      first=${first:-$m}
    done
    sed -i "s|^MODEL=.*|MODEL=models/$first\r|" "$data/tensoros.conf"
  else
    sed -i "s|^MODEL=.*|MODEL=\r|" "$data/tensoros.conf"
    printf '%s\r\n' "Put .gguf model files here, then set MODEL=models/<file>.gguf in tensoros.conf." \
      "Or on TensorOS: tensor pull Qwen/Qwen3-8B-GGUF Qwen3-8B-Q4_K_M.gguf" > "$data/models/README.txt"
  fi
  # First boot grows this partition to the whole stick, then deletes the marker.
  printf '%s\r\n' "TensorOS: grow this partition to the whole USB stick on the first boot." > "$data/.tensoros-expand"

  # Partition sizes: boot as on a written drive; data = contents + 256 MB.
  local data_mb boot_sectors data_sectors SECT=2048
  data_mb=$(( $(du -smL "$data" | cut -f1) + 256 ))
  boot_sectors=$(( BOOT_PART_MB * 2048 )); data_sectors=$(( data_mb * 2048 ))

  local bootp="$WORK/boot.part" datap="$WORK/data.part"
  rm -f "$bootp" "$datap" "$img"
  truncate -s $(( boot_sectors * 512 )) "$bootp"
  mkfs.vfat -F 32 -n TENSOROS "$bootp" >/dev/null
  MTOOLS_SKIP_CHECK=1 mcopy -s -i "$bootp" "$USB/boot"/* ::/
  truncate -s $(( data_sectors * 512 )) "$datap"
  mkfs.exfat -L TENSOR_DATA "$datap" >/dev/null
  fill_exfat "$data" "$datap"

  truncate -s $(( (SECT + boot_sectors + data_sectors) * 512 )) "$img"
  sfdisk -q "$img" <<EOF
label: dos
start=$SECT, size=$boot_sectors, type=c, bootable
start=$(( SECT + boot_sectors )), size=$data_sectors, type=7
EOF
  dd if="$bootp" of="$img" bs=1M seek=$(( SECT / 2048 )) conv=notrunc,sparse status=none
  dd if="$datap" of="$img" bs=1M seek=$(( (SECT + boot_sectors) / 2048 )) conv=notrunc,sparse status=none
  [[ $BIOS == 1 ]] && dd if="$USB/bios/boot.img" of="$img" bs=440 count=1 conv=notrunc status=none
  [[ $BIOS == 1 ]] && dd if="$USB/bios/core.img" of="$img" bs=512 seek=1 conv=notrunc status=none
  rm -f "$bootp" "$datap"; rm -rf "$data"
  log "  $name.img: $(( $(stat -c %s "$img") / 1048576 )) MB (boot ${BOOT_PART_MB} MB + data ${data_mb} MB)"

  if [[ "$COMPRESS" == 1 ]]; then
    log "  compressing (xz)"
    rm -f "$img.xz"; xz -T0 -6 "$img"
  fi
}

for k in $IMAGES; do
  case "$k" in lite|ready) build_image "$k" ;; *) die "Unknown image '$k' (lite or ready)" ;; esac
done
rm -rf "$WORK"

(cd "$OUTDIR" && sha256sum tensoros-"$VERSION"-*.img* > SHA256SUMS)
log "Done: $OUTDIR"
(cd "$OUTDIR" && ls -la tensoros-"$VERSION"-*.img* SHA256SUMS | awk '{printf "  %8d MB  %s\n", $5/1048576, $9}')
