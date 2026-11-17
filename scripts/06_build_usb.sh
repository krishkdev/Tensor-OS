#!/usr/bin/env bash
# Phase 2: prepare everything that goes on a TensorOS USB drive.
#
#   -> $BUILD_DIR/usb/boot/   files for the FAT32 "TENSOROS" boot partition
#        EFI/BOOT/BOOTX64.EFI  shim (Microsoft-signed) -> grubx64.efi (TensorOS-signed GRUB, menu embedded)
#        TensorOS-key.cer, SECURE-BOOT.txt   key to enroll for Secure Boot, and how
#        boot/bzImage, boot/initramfs.cpio.gz (stage 1), tensoros/rootfs.squashfs (the OS), tensoros.id
#   -> $BUILD_DIR/usb/bios/   boot.img + core.img: legacy BIOS boot code, written to the
#        drive's first sector and the gap before partition 1 (not files on a partition)
#   -> $BUILD_DIR/usb/data/   initial contents of the "TENSOR_DATA" partition
#        tensoros.conf, models/ (the default model + extras if WITH_MODEL=1)
#   -> $BUILD_DIR/usb/tensoros-usb-test.img
#        a small MBR disk image with the same layout for QEMU testing. Its data
#        partition is ext4 (buildable without root); real drives use exFAT.
#
# Writing an actual USB drive happens from Windows: scripts/write_usb.ps1.
#
# Environment overrides:
#   VERSION      default v0.3
#   WITH_MODEL   1 = put the models below (from $BUILD_DIR/models) on the data partition (default 1)
#   MODEL_FILE   the model tensoros.conf selects (default Qwen3-8B-Q4_K_M.gguf)
#   EXTRA_MODELS more models on real drives (default Qwen3-1.7B-Q8_0.gguf, for quick tests)
#   TEST_MODEL   the only model on the QEMU test image (default Qwen3-1.7B-Q8_0.gguf: a VM runs it on its CPU)
#   TEST_GPU_LAYERS  GPU_LAYERS for the QEMU test image (default auto: QEMU has no GPU,
#                    so this exercises the CPU fallback; "all" must refuse to start)

source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

VERSION="${VERSION:-v0.3}"
WITH_MODEL="${WITH_MODEL:-1}"
MODEL_FILE="${MODEL_FILE:-Qwen3-8B-Q4_K_M.gguf}"
EXTRA_MODELS="${EXTRA_MODELS-Qwen3-1.7B-Q8_0.gguf}"
TEST_MODEL="${TEST_MODEL:-Qwen3-1.7B-Q8_0.gguf}"
TEST_GPU_LAYERS="${TEST_GPU_LAYERS:-auto}"
KERNEL="$BUILD_DIR/bzImage"
INITRD="$BUILD_DIR/initramfs.cpio.gz"
ROOTFS_IMG="$BUILD_DIR/rootfs.squashfs"
OUT="$BUILD_DIR/usb"
BOOTDIR="$OUT/boot"
DATADIR="$OUT/data"
TESTIMG="$OUT/tensoros-usb-test.img"
SB="$BUILD_DIR/secureboot"
SB_KEY="${SB_KEY_DIR:-$BUILD_DIR/keys}/${SB_KEY_NAME:-tensoros-dev}"

[[ -f "$KERNEL" ]] || die "Missing $KERNEL; run scripts/01_build_kernel.sh"
[[ -f "$INITRD" ]] || die "Missing $INITRD; run scripts/02b_build_initramfs.sh"
[[ -f "$ROOTFS_IMG" ]] || die "Missing $ROOTFS_IMG; run scripts/02_build_rootfs.sh"
[[ -d /usr/lib/grub/x86_64-efi ]] || die "UEFI GRUB not installed (sudo apt install grub-efi-amd64-bin)"
for t in grub-mkimage mkfs.vfat mcopy mmd mke2fs sfdisk; do
  command -v "$t" >/dev/null || die "$t not found (apt install grub-efi-amd64-bin dosfstools mtools e2fsprogs fdisk)"
done

rm -rf "$OUT"
mkdir -p "$BOOTDIR/EFI/BOOT" "$BOOTDIR/boot" "$DATADIR/models" "$DATADIR/.tensoros"

# --- Boot partition contents ------------------------------------------------------------
# UEFI boot chain (works with Secure Boot on or off; see 01a_secureboot.sh):
#   EFI/BOOT/BOOTX64.EFI  shim, signed by Microsoft
#   EFI/BOOT/grubx64.efi  GRUB, signed with the TensorOS key (shim loads this name)
#   EFI/BOOT/mmx64.efi    MokManager: shim opens it when GRUB's key isn't enrolled yet
#   TensorOS-key.cer      the certificate users enroll there ("Enroll key from disk")
# No fbx64.efi on purpose: shim's fallback would add boot entries to the PC's firmware.
[[ -f "$SB/shimx64.efi" && -f "$SB/grub.sbat" ]] || die "Missing $SB; run scripts/01a_secureboot.sh"
[[ -f "$SB_KEY.key" ]] || die "Missing signing key $SB_KEY.key; run scripts/01a_secureboot.sh"
sign() {  # sign <in> <out>: Authenticode-sign an EFI binary with the TensorOS key, then check it
  "$SB/bin/sbsign" --key "$SB_KEY.key" --cert "$SB_KEY.crt" --output "$2" "$1" >/dev/null 2>&1 || die "sbsign $1 failed"
  "$SB/bin/sbverify" --cert "$SB_KEY.crt" "$2" >/dev/null 2>&1 || die "$2: signature doesn't verify"
}

log "Building GRUB EFI image (signed)"
sed -e "s/@VERSION@/${VERSION}/g" -e 's/\r$//' "$REPO_DIR/configs/grub-usb.cfg" > "$OUT/grub.cfg"
# Every module is built into the image: with Secure Boot on, GRUB refuses to
# load modules from disk. The menu is in a memdisk inside the signed image, so
# it can't be swapped on the USB stick.
rm -rf "$OUT/.memdisk"; mkdir -p "$OUT/.memdisk/boot/grub"
cp "$OUT/grub.cfg" "$OUT/.memdisk/boot/grub/grub.cfg"
tar -C "$OUT/.memdisk" -cf "$OUT/memdisk.tar" boot
grub-mkimage -O x86_64-efi -o "$OUT/grubx64.unsigned.efi" -p '(memdisk)/boot/grub' \
  -m "$OUT/memdisk.tar" --sbat "$SB/grub.sbat" \
  memdisk tar part_msdos part_gpt fat ext2 search search_fs_file linux peimage normal \
  configfile echo test serial terminal efi_gop all_video reboot halt efifwsetup
# peimage: loads the kernel through shim, so a kernel signed with an enrolled
# (MOK) key is accepted. Without it the firmware checks only its own key list
# and refuses the kernel ("cannot load image").
sign "$OUT/grubx64.unsigned.efi" "$BOOTDIR/EFI/BOOT/grubx64.efi"
cp "$SB/shimx64.efi" "$BOOTDIR/EFI/BOOT/BOOTX64.EFI"
cp "$SB/mmx64.efi" "$BOOTDIR/EFI/BOOT/mmx64.efi"
cp "$SB_KEY.cer" "$BOOTDIR/TensorOS-key.cer"
sed 's/$/\r/' > "$BOOTDIR/SECURE-BOOT.txt" <<EOF
TensorOS and Secure Boot
========================

TensorOS boots with Secure Boot on. The first time it boots on a PC, that PC
has to learn the TensorOS signing key once:

1. Boot from this USB stick. A blue screen says "Verification failed" or
   "Security Violation". Press Enter (OK).
2. MokManager opens. Choose "Enroll key from disk".
3. Choose the TENSOROS volume, then the file TensorOS-key.cer.
4. Choose "Continue", then "Yes", then "Reboot".
5. Boot from the USB stick again. From now on TensorOS boots directly.

The key's SHA-1 fingerprint (MokManager can show it under "View key"):
$(openssl x509 -inform DER -in "$SB_KEY.cer" -noout -fingerprint -sha1 | cut -d= -f2)

To remove the key later: MokManager (or Linux "mokutil --delete") can delete it.
With Secure Boot off, none of this is needed.
EOF
sign "$KERNEL" "$BOOTDIR/boot/bzImage"

# Legacy BIOS boot (older PCs, or UEFI PCs in "CSM/Legacy" mode). BIOS reads the
# first sector of the stick (boot.img, 440 bytes of code before the partition
# table), which loads core.img from the gap before partition 1 (sectors 1-2047).
# core.img has the same menu, so both paths boot the same files.
log "Building GRUB BIOS image (legacy boot)"
[[ -f /usr/lib/grub/i386-pc/boot.img ]] || die "BIOS GRUB not installed (sudo apt install grub-pc-bin)"
mkdir -p "$OUT/bios"
grub-mkimage -O i386-pc -o "$OUT/bios/core.img" -p '(memdisk)/boot/grub' -m "$OUT/memdisk.tar" \
  biosdisk memdisk tar part_msdos fat ext2 search search_fs_file linux normal \
  configfile echo test serial terminal reboot halt
cp /usr/lib/grub/i386-pc/boot.img "$OUT/bios/boot.img"
core_bytes=$(stat -c %s "$OUT/bios/core.img")
(( core_bytes <= 2047 * 512 )) || die "core.img ($core_bytes bytes) doesn't fit before partition 1"
rm -rf "$OUT/.memdisk" "$OUT/memdisk.tar" "$OUT/grubx64.unsigned.efi"
cp "$INITRD" "$BOOTDIR/boot/initramfs.cpio.gz"
mkdir -p "$BOOTDIR/tensoros"
cp "$ROOTFS_IMG" "$BOOTDIR/tensoros/rootfs.squashfs"
printf 'TensorOS %s\n' "$VERSION" > "$BOOTDIR/tensoros.id"

# Licenses of what the stick redistributes, where anyone receiving it sees them
# (NVIDIA's driver license requires giving it to every recipient). Full
# per-package copyright files are inside the OS image (/usr/share/doc).
lic_from_stage() {  # lic_from_stage <stage> <path in stage> <name on the stick>
  [[ -f "$BUILD_DIR/$1/$2" ]] || die "Missing license $BUILD_DIR/$1/$2 (rebuild that stage)"
  sed 's/\r*$/\r/' "$BUILD_DIR/$1/$2" > "$BOOTDIR/LICENSES/$3"
}
mkdir -p "$BOOTDIR/LICENSES"
lic_from_stage nvidia-stage usr/share/doc/nvidia-driver/LICENSE NVIDIA-driver-LICENSE.txt
lic_from_stage llama-stage  usr/share/doc/cuda/EULA.txt         NVIDIA-CUDA-EULA.txt
lic_from_stage llama-stage  usr/share/doc/llama.cpp/LICENSE      llama.cpp-LICENSE.txt
sed 's/\r*$/\r/' "$REPO_DIR/docs/third-party.md" > "$BOOTDIR/LICENSES/README.txt"

boot_mb=$(( $(du -sm "$BOOTDIR" | cut -f1) ))
# Room for future, bigger OS updates: at least 2x the current size, min 1 GB.
BOOT_PART_MB=$(( boot_mb * 2 + 256 ))
(( BOOT_PART_MB < 1024 )) && BOOT_PART_MB=1024
echo "$BOOT_PART_MB" > "$OUT/boot-partition-mb"

# --- Data partition contents ---------------------------------------------------------------
sed 's/\r$//' "$REPO_DIR/rootfs_overlay/usr/share/tensoros/tensoros.conf.default" > "$DATADIR/tensoros.conf"
add_model() {  # add_model <file>: hard link (no extra space) or copy into models/
  local model="$BUILD_DIR/models/$1"
  [[ -f "$model" ]] || die "Model $model not found; run scripts/fetch_model.sh (or WITH_MODEL=0)"
  ln -f "$model" "$DATADIR/models/$1" 2>/dev/null || cp "$model" "$DATADIR/models/$1"
  local lic="${model%.gguf}.LICENSE.txt"
  [[ -s "$lic" ]] || die "No license file for $1 ($lic); run scripts/fetch_model.sh"
  sed 's/\r*$/\r/' "$lic" > "$DATADIR/models/${1%.gguf}.LICENSE.txt"
}
if [[ "$WITH_MODEL" == 1 ]]; then
  add_model "$MODEL_FILE"
  for m in $EXTRA_MODELS; do [[ "$m" == "$MODEL_FILE" ]] || add_model "$m"; done
  sed -i "s|^MODEL=.*|MODEL=models/$MODEL_FILE|" "$DATADIR/tensoros.conf"
fi
rmdir "$DATADIR/.tensoros"   # created by TensorOS on first boot

# --- QEMU test image (MBR: FAT32 boot + ext4 data), no root needed ------------------------
log "Building QEMU test image"
test_model_mb=$(du -smL "$BUILD_DIR/models/$TEST_MODEL" 2>/dev/null | cut -f1)
data_mb=$(( ${test_model_mb:-0} + 512 ))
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
# The VM runs the model on its CPU: only the small test model goes on the test image.
rm -f "$test_data"/models/*
[[ "$WITH_MODEL" == 1 ]] && { ln "$BUILD_DIR/models/$TEST_MODEL" "$test_data/models/$TEST_MODEL" 2>/dev/null \
  || cp "$BUILD_DIR/models/$TEST_MODEL" "$test_data/models/$TEST_MODEL"; }
# Wi-Fi settings for the simulated access point of the Wi-Fi self-test (GRUB
# hotkey w). The normal self-test has them too, and must still pick the cable.
sed -e "s|^GPU_LAYERS=.*|GPU_LAYERS=$TEST_GPU_LAYERS|" \
    -e "s|^MODEL=.*|MODEL=models/$TEST_MODEL|" \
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
# BIOS boot code: 440 bytes into the MBR (the partition table stays), core.img right after.
dd if="$OUT/bios/boot.img" of="$TESTIMG" bs=440 count=1 conv=notrunc status=none
dd if="$OUT/bios/core.img" of="$TESTIMG" bs=512 seek=1 conv=notrunc status=none
rm -f "$mkfs_img" "$data_img"

log "Done:"
log "  boot partition files : $BOOTDIR ($(du -sh "$BOOTDIR" | cut -f1); partition size ${BOOT_PART_MB} MB)"
log "  data partition files : $DATADIR ($(du -sh "$DATADIR" | cut -f1))"
log "  QEMU test image      : $TESTIMG  (scripts/run_qemu.sh --usb --smoke)"
log "  Write a real USB     : from Windows, scripts/write_usb.ps1 (asks before erasing anything)"
