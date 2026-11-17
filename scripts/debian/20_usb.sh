#!/usr/bin/env bash
# D1: put the Debian-based TensorOS on a USB layout.
#
#   -> $BUILD_DIR/debian/usb/boot/   files for the FAT32 "TENSOROS" partition:
#        EFI/BOOT/BOOTX64.EFI   Debian's shim (signed by Microsoft)
#        EFI/BOOT/grubx64.efi   Debian's GRUB (signed by Debian)
#        EFI/BOOT/mmx64.efi     MokManager (for the NVIDIA key in D2)
#        EFI/debian/grub.cfg    finds this partition, loads boot/grub/grub.cfg
#        live-a/   vmlinuz, initrd.img, filesystem.squashfs, version.cfg   (the OS: copy A)
#        live-b/   empty until the first update (tensor update)
#        boot/grub/grubenv   which copy boots (see debian/boot/grub.cfg)
#        tensoros.id, LICENSES/
#      Every PC with Secure Boot on trusts this chain as it is: no key to enroll.
#   -> $BUILD_DIR/debian/usb/tensoros-debian-test.img
#        MBR test image for QEMU: boot partition + an ext4 TENSOR_DATA partition
#        with the test config, the test SSH key and the small test model.
#
# Environment overrides: VERSION (default v0.4-dev), TEST_MODEL, TEST_GPU_LAYERS.

source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

VERSION="${VERSION:-v0.4-dev}"
TEST_MODEL="${TEST_MODEL:-Qwen3-1.7B-Q8_0.gguf}"
TEST_GPU_LAYERS="${TEST_GPU_LAYERS:-auto}"
D="$BUILD_DIR/debian"
OUT="$D/usb"
BOOTDIR="$OUT/boot"
TESTIMG="$OUT/tensoros-debian-test.img"

for f in "$D/vmlinuz" "$D/initrd.img" "$D/filesystem.squashfs"; do
  [[ -f "$f" ]] || die "Missing $f; run scripts/debian/10_rootfs.sh"
done
for t in mkfs.vfat mcopy mke2fs sfdisk; do command -v "$t" >/dev/null || die "$t not found"; done

# --- Debian's signed boot files (downloaded and verified by apt) -----------------------------
BF="$BUILD_DIR/cache/debian-boot"
if [[ ! -f "$BF/x/usr/lib/shim/shimx64.efi.signed" || ! -f "$BF/x/usr/lib/grub/x86_64-efi-signed/grubx64.efi.signed" ]]; then
  log "Downloading Debian's signed shim and GRUB"
  rm -rf "$BF"; deb_download "$BF" shim-signed shim-helpers-amd64-signed grub-efi-amd64-signed
  for f in "$BF"/*.deb; do dpkg-deb -x "$f" "$BF/x"; done
fi

rm -rf "$OUT"; mkdir -p "$BOOTDIR/EFI/BOOT" "$BOOTDIR/EFI/debian" "$BOOTDIR/boot/grub" "$BOOTDIR/LICENSES"
cp "$BF/x/usr/lib/shim/shimx64.efi.signed" "$BOOTDIR/EFI/BOOT/BOOTX64.EFI"
cp "$BF/x/usr/lib/shim/mmx64.efi.signed" "$BOOTDIR/EFI/BOOT/mmx64.efi"
cp "$BF/x/usr/lib/grub/x86_64-efi-signed/grubx64.efi.signed" "$BOOTDIR/EFI/BOOT/grubx64.efi"
# No fbx64.efi: shim's fallback would add boot entries to the PC's firmware.
cat > "$BOOTDIR/EFI/debian/grub.cfg" <<'EOF'
search --no-floppy --file --set=root /tensoros.id
set prefix=($root)/boot/grub
configfile $prefix/grub.cfg
EOF
sed -e "s/@VERSION@/$VERSION/g" -e 's/\r$//' "$REPO_DIR/debian/boot/grub.cfg" > "$BOOTDIR/boot/grub/grub.cfg"
# Two copies of the OS (D4): the build goes into copy A; copy B stays empty
# until the first update (tensor update). grubenv tells GRUB which to boot.
SLOT_LABEL="$VERSION (built $(date -u '+%Y-%m-%d %H:%M'))"
mkdir -p "$BOOTDIR/live-a"
cp "$D/vmlinuz" "$BOOTDIR/live-a/vmlinuz"
cp "$D/initrd.img" "$BOOTDIR/live-a/initrd.img"
cp "$D/filesystem.squashfs" "$BOOTDIR/live-a/filesystem.squashfs"
printf 'set slot_version="%s"\n' "$SLOT_LABEL" > "$BOOTDIR/live-a/version.cfg"
# GRUB's settings block: exactly 1024 bytes, padded with '#'.
printf '# GRUB Environment Block\nslot=a\n' > "$BOOTDIR/boot/grub/grubenv"
head -c $(( 1024 - $(wc -c < "$BOOTDIR/boot/grub/grubenv") )) /dev/zero | tr '\0' '#' >> "$BOOTDIR/boot/grub/grubenv"
printf 'TensorOS %s (Debian base)\n' "$VERSION" > "$BOOTDIR/tensoros.id"
# The TensorOS key, for NVIDIA PCs with Secure Boot on (the NVIDIA driver is
# signed with it): `tensor nvidia enroll` on TensorOS, or MokManager's
# "Enroll key from disk" with this file.
SB_KEY="${SB_KEY_DIR:-$BUILD_DIR/keys}/${SB_KEY_NAME:-tensoros-dev}"
[[ -f "$SB_KEY.cer" ]] || die "Missing $SB_KEY.cer; run scripts/01a_secureboot.sh"
cp "$SB_KEY.cer" "$BOOTDIR/TensorOS-key.cer"
sed 's/$/\r/' > "$BOOTDIR/SECURE-BOOT.txt" <<EOF
TensorOS and Secure Boot
========================

TensorOS boots with Secure Boot on, on any PC: its boot chain is Debian's,
which every PC trusts. Nothing to do.

Only on PCs with an NVIDIA GPU: TensorOS's NVIDIA driver is signed with the
TensorOS key, and with Secure Boot on the PC must trust that key once.
Without it, TensorOS still works, on the CPU, and says so.

The easy way: on TensorOS's status screen press n (or run: tensor nvidia enroll),
then reboot. A blue screen appears before TensorOS starts:
  "Perform MOK management" -> Enroll MOK -> Continue -> Yes ->
  password: tensoros -> Reboot.

Or from the blue screen directly: Enroll key from disk -> TENSOROS ->
TensorOS-key.cer -> Continue -> Yes -> Reboot.

The key's SHA-1 fingerprint (MokManager shows it under "View key"):
$(openssl x509 -inform DER -in "$SB_KEY.cer" -noout -fingerprint -sha1 | cut -d= -f2)

To remove it later: MokManager (or Linux "mokutil --delete") can delete it.
With Secure Boot off, none of this is needed.
EOF
# Licenses of what the stick redistributes (the same as stage 1).
for p in "nvidia-stage usr/share/doc/nvidia-driver/LICENSE NVIDIA-driver-LICENSE.txt" \
         "llama-stage usr/share/doc/cuda/EULA.txt NVIDIA-CUDA-EULA.txt" \
         "llama-stage usr/share/doc/llama.cpp/LICENSE llama.cpp-LICENSE.txt"; do
  set -- $p
  [[ -f "$BUILD_DIR/$1/$2" ]] && sed 's/\r*$/\r/' "$BUILD_DIR/$1/$2" > "$BOOTDIR/LICENSES/$3"
done
sed 's/\r*$/\r/' "$REPO_DIR/docs/third-party.md" > "$BOOTDIR/LICENSES/README.txt"

boot_mb=$(du -sm "$BOOTDIR" | cut -f1)
# Room for two copies of the OS plus one being installed, with headroom for growth.
BOOT_PART_MB=$(( boot_mb * 3 + 512 )); (( BOOT_PART_MB < 2048 )) && BOOT_PART_MB=2048
echo "$BOOT_PART_MB" > "$OUT/boot-partition-mb"

# --- QEMU test image -----------------------------------------------------------------------
log "Building QEMU test image"
data="$OUT/.data"; rm -rf "$data"; mkdir -p "$data/models" "$data/ssh" "$data/.tensoros-test"
ln "$BUILD_DIR/models/$TEST_MODEL" "$data/models/$TEST_MODEL" 2>/dev/null || cp "$BUILD_DIR/models/$TEST_MODEL" "$data/models/$TEST_MODEL"
# The update self-test (scripts/debian/test_update.sh) installs this bundle.
if [[ -n "${TEST_UPDATE:-}" ]]; then
  [[ -f "$TEST_UPDATE" ]] || die "TEST_UPDATE=$TEST_UPDATE not found"
  ln "$TEST_UPDATE" "$data/.tensoros-test/update.tar" 2>/dev/null || cp "$TEST_UPDATE" "$data/.tensoros-test/update.tar"
fi
sed -e 's/\r$//' -e "s|^MODEL=.*|MODEL=models/$TEST_MODEL|" -e "s|^GPU_LAYERS=.*|GPU_LAYERS=$TEST_GPU_LAYERS|" \
  "$REPO_DIR/rootfs_overlay/usr/share/tensoros/tensoros.conf.default" > "$data/tensoros.conf"
TEST_KEY="$BUILD_DIR/test-ssh/id_ed25519"
[[ -f "$TEST_KEY" ]] || { mkdir -p "$(dirname "$TEST_KEY")"; ssh-keygen -q -t ed25519 -N '' -C tensoros-selftest -f "$TEST_KEY"; }
cp "$TEST_KEY.pub" "$data/ssh/authorized_keys"; cp "$TEST_KEY" "$data/.tensoros-test/ssh_key"

SECT=2048
data_mb=$(( $(du -smL "$data" | cut -f1) + 512 ))
boot_sectors=$(( BOOT_PART_MB * 2048 )); data_sectors=$(( data_mb * 2048 ))
bp="$OUT/.boot.part"; dp="$OUT/.data.part"; rm -f "$bp" "$dp" "$TESTIMG"
truncate -s $(( boot_sectors * 512 )) "$bp"; mkfs.vfat -F 32 -n TENSOROS "$bp" >/dev/null
MTOOLS_SKIP_CHECK=1 mcopy -s -i "$bp" "$BOOTDIR"/* ::/
mke2fs -q -t ext4 -L TENSOR_DATA -d "$data" "$dp" "${data_mb}M"
truncate -s $(( (SECT + boot_sectors + data_sectors) * 512 )) "$TESTIMG"
sfdisk -q "$TESTIMG" <<EOF
label: dos
start=$SECT, size=$boot_sectors, type=c, bootable
start=$(( SECT + boot_sectors )), size=$data_sectors, type=83
EOF
dd if="$bp" of="$TESTIMG" bs=1M seek=$(( SECT / 2048 )) conv=notrunc,sparse status=none
dd if="$dp" of="$TESTIMG" bs=1M seek=$(( (SECT + boot_sectors) / 2048 )) conv=notrunc,sparse status=none
rm -f "$bp" "$dp"; rm -rf "$data"

log "Done:"
log "  boot partition files : $BOOTDIR ($(du -sh "$BOOTDIR" | cut -f1); partition ${BOOT_PART_MB} MB)"
log "  QEMU test image      : $TESTIMG"
log "  Test: USB_IMAGE=$TESTIMG SECURE_BOOT=ms scripts/run_qemu.sh --usb --smoke"
