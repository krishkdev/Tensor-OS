#!/usr/bin/env bash
# Phase 2: prepare everything that goes on a TensorOS USB drive.
#
#   -> $BUILD_DIR/usb/boot/   files for the FAT32 "TENSOROS" boot partition
#        EFI/BOOT/BOOTX64.EFI  GRUB (UEFI, standalone, menu embedded)
#        boot/bzImage, boot/initramfs.cpio.gz (stage 1), tensoros/rootfs.squashfs (the OS), tensoros.id
#   -> $BUILD_DIR/usb/data/   initial contents of the "TENSOR_DATA" partition
#        tensoros.conf, models/ (with the test model if WITH_MODEL=1)
#   -> $BUILD_DIR/usb/tensoros-usb-test.img
#        a small MBR disk image with the same layout for QEMU testing. Its data
#        partition is ext4 (buildable without root); real drives use exFAT.
#
# Writing an actual USB drive happens from Windows: scripts/write_usb.ps1.
#
# Environment overrides:
#   VERSION      default v0.3
#   WITH_MODEL   1 = put $BUILD_DIR/models/$MODEL_FILE on the data partition (default 1)
#   MODEL_FILE   default Qwen3-1.7B-Q8_0.gguf
#   TEST_GPU_LAYERS  GPU_LAYERS for the QEMU test image (default auto: QEMU has no GPU,
#                    so this exercises the CPU fallback; "all" must refuse to start)

source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

VERSION="${VERSION:-v0.3}"
WITH_MODEL="${WITH_MODEL:-1}"
MODEL_FILE="${MODEL_FILE:-Qwen3-1.7B-Q8_0.gguf}"
TEST_GPU_LAYERS="${TEST_GPU_LAYERS:-auto}"
KERNEL="$BUILD_DIR/bzImage"
INITRD="$BUILD_DIR/initramfs.cpio.gz"
ROOTFS_IMG="$BUILD_DIR/rootfs.squashfs"
OUT="$BUILD_DIR/usb"
BOOTDIR="$OUT/boot"
DATADIR="$OUT/data"
TESTIMG="$OUT/tensoros-usb-test.img"

[[ -f "$KERNEL" ]] || die "Missing $KERNEL; run scripts/01_build_kernel.sh"
[[ -f "$INITRD" ]] || die "Missing $INITRD; run scripts/02b_build_initramfs.sh"
[[ -f "$ROOTFS_IMG" ]] || die "Missing $ROOTFS_IMG; run scripts/02_build_rootfs.sh"
[[ -d /usr/lib/grub/x86_64-efi ]] || die "UEFI GRUB not installed (sudo apt install grub-efi-amd64-bin)"
for t in grub-mkstandalone mkfs.vfat mcopy mmd mke2fs sfdisk; do
  command -v "$t" >/dev/null || die "$t not found (apt install grub-efi-amd64-bin dosfstools mtools e2fsprogs fdisk)"
done

rm -rf "$OUT"
mkdir -p "$BOOTDIR/EFI/BOOT" "$BOOTDIR/boot" "$DATADIR/models" "$DATADIR/.tensoros"

# --- Boot partition contents ------------------------------------------------------------
log "Building GRUB EFI image"
sed -e "s/@VERSION@/${VERSION}/g" -e 's/\r$//' "$REPO_DIR/configs/grub-usb.cfg" > "$OUT/grub.cfg"
grub-mkstandalone -O x86_64-efi -o "$BOOTDIR/EFI/BOOT/BOOTX64.EFI" \
  --modules="part_msdos part_gpt fat ext2 search search_fs_file linux normal echo serial terminal efi_gop all_video" \
  --locales="" --themes="" --fonts="" \
  "boot/grub/grub.cfg=$OUT/grub.cfg"
cp "$KERNEL" "$BOOTDIR/boot/bzImage"
cp "$INITRD" "$BOOTDIR/boot/initramfs.cpio.gz"
mkdir -p "$BOOTDIR/tensoros"
cp "$ROOTFS_IMG" "$BOOTDIR/tensoros/rootfs.squashfs"
printf 'TensorOS %s\n' "$VERSION" > "$BOOTDIR/tensoros.id"

boot_mb=$(( $(du -sm "$BOOTDIR" | cut -f1) ))
# Room for future, bigger OS updates: at least 2x the current size, min 1 GB.
BOOT_PART_MB=$(( boot_mb * 2 + 256 ))
(( BOOT_PART_MB < 1024 )) && BOOT_PART_MB=1024
echo "$BOOT_PART_MB" > "$OUT/boot-partition-mb"

# --- Data partition contents ---------------------------------------------------------------
sed 's/\r$//' "$REPO_DIR/rootfs_overlay/usr/share/tensoros/tensoros.conf.default" > "$DATADIR/tensoros.conf"
if [[ "$WITH_MODEL" == 1 ]]; then
  model="$BUILD_DIR/models/$MODEL_FILE"
  [[ -f "$model" ]] || die "Model $model not found; run scripts/fetch_model.sh (or WITH_MODEL=0)"
  ln "$model" "$DATADIR/models/$MODEL_FILE" 2>/dev/null || cp "$model" "$DATADIR/models/$MODEL_FILE"
  sed -i "s|^MODEL=.*|MODEL=models/$MODEL_FILE|" "$DATADIR/tensoros.conf"
fi
rmdir "$DATADIR/.tensoros"   # created by TensorOS on first boot

# --- QEMU test image (MBR: FAT32 boot + ext4 data), no root needed ------------------------
log "Building QEMU test image"
data_mb=$(( $(du -sm "$DATADIR" | cut -f1) + 512 ))
SECT=2048                                  # 1 MiB alignment
boot_sectors=$(( BOOT_PART_MB * 2048 ))
data_sectors=$(( data_mb * 2048 ))
total_sectors=$(( SECT + boot_sectors + data_sectors + 2048 ))

mkfs_img="$OUT/.boot.part" ; data_img="$OUT/.data.part"
rm -f "$mkfs_img" "$data_img" "$TESTIMG"
truncate -s $(( boot_sectors * 512 )) "$mkfs_img"
mkfs.vfat -F 32 -n TENSOROS "$mkfs_img" >/dev/null
MTOOLS_SKIP_CHECK=1 mcopy -s -i "$mkfs_img" "$BOOTDIR"/* ::/

# Test copy of the data dir via hard links (no extra disk space). The conf is
# replaced, not edited in place, so the real one keeps the template default.
test_data="$OUT/.data-test"
rm -rf "$test_data"; cp -al "$DATADIR" "$test_data"
rm "$test_data/tensoros.conf"
# Wi-Fi settings for the simulated access point of the Wi-Fi self-test (GRUB
# hotkey w). The normal self-test has them too, and must still pick the cable.
sed -e "s|^GPU_LAYERS=.*|GPU_LAYERS=$TEST_GPU_LAYERS|" \
    -e "s|^WIFI_SSID=.*|WIFI_SSID=TensorOS-Test|" \
    -e "s|^WIFI_PASSWORD=.*|WIFI_PASSWORD=tensoros-test-pass|" \
    "$DATADIR/tensoros.conf" > "$test_data/tensoros.conf"
grep -q "^WIFI_SSID=TensorOS-Test$" "$test_data/tensoros.conf" || die "test config has no WIFI_SSID line (template changed?)"
# SSH self-test: a throwaway key pair (made once, kept in $BUILD_DIR). Its public
# half enables SSH; the private half is ONLY on this test image, so the VM's
# self-test can log in to itself. Real drives never get either.
TEST_KEY="$BUILD_DIR/test-ssh/id_ed25519"
if [[ ! -f "$TEST_KEY" ]]; then
  mkdir -p "$(dirname "$TEST_KEY")"
  ssh-keygen -q -t ed25519 -N '' -C tensoros-selftest -f "$TEST_KEY"
fi
mkdir -p "$test_data/ssh" "$test_data/.tensoros-test"
cp "$TEST_KEY.pub" "$test_data/ssh/authorized_keys"
cp "$TEST_KEY" "$test_data/.tensoros-test/ssh_key"
mke2fs -q -t ext4 -L TENSOR_DATA -d "$test_data" "$data_img" "${data_mb}M"
rm -rf "$test_data"

truncate -s $(( total_sectors * 512 )) "$TESTIMG"
sfdisk -q "$TESTIMG" <<EOF
label: dos
start=$SECT, size=$boot_sectors, type=c, bootable
start=$(( SECT + boot_sectors )), size=$data_sectors, type=83
EOF
dd if="$mkfs_img" of="$TESTIMG" bs=1M seek=$(( SECT / 2048 )) conv=notrunc,sparse status=none
dd if="$data_img" of="$TESTIMG" bs=1M seek=$(( (SECT + boot_sectors) / 2048 )) conv=notrunc,sparse status=none
rm -f "$mkfs_img" "$data_img"

log "Done:"
log "  boot partition files : $BOOTDIR ($(du -sh "$BOOTDIR" | cut -f1); partition size ${BOOT_PART_MB} MB)"
log "  data partition files : $DATADIR ($(du -sh "$DATADIR" | cut -f1))"
log "  QEMU test image      : $TESTIMG  (scripts/run_qemu.sh --usb --smoke)"
log "  Write a real USB     : from Windows, scripts/write_usb.ps1 (asks before erasing anything)"
