#!/usr/bin/env bash
# Phase 1, step 3: package bzImage + initramfs into a bootable GRUB ISO.
#
#   -> $BUILD_DIR/tensoros-$VERSION.iso
#
# Boots from legacy BIOS always, and from UEFI too when grub-efi-amd64-bin is
# installed. The image is hybrid, so it can be written straight to a USB stick.
#
# Environment overrides:
#   BUILD_DIR       see common.sh
#   VERSION         default v0.1
#   ISO_MAX_MB      fail if the ISO is bigger than this (default 100, the Phase 1 budget)

source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

VERSION="${VERSION:-v0.1}"
ISO_MAX_MB="${ISO_MAX_MB:-100}"
KERNEL="$BUILD_DIR/bzImage"
INITRD="$BUILD_DIR/initramfs.cpio.gz"
ISO_ROOT="$BUILD_DIR/iso_root"
ISO="$BUILD_DIR/tensoros-${VERSION}.iso"

[[ -f "$KERNEL" ]] || die "Missing $KERNEL; run scripts/01_build_kernel.sh"
[[ -f "$INITRD" ]] || die "Missing $INITRD; run scripts/02_build_rootfs.sh"
command -v grub-mkrescue >/dev/null || die "grub-mkrescue not found (apt install grub-common)"
command -v xorriso       >/dev/null || die "xorriso not found (apt install xorriso)"

PLATFORMS=()
[[ -d /usr/lib/grub/i386-pc ]] && PLATFORMS+=(i386-pc)
[[ -d /usr/lib/grub/x86_64-efi ]] && PLATFORMS+=(x86_64-efi)
((${#PLATFORMS[@]})) || die "No GRUB platform files found (apt install grub-pc-bin grub-efi-amd64-bin)"
if [[ ! " ${PLATFORMS[*]} " == *" x86_64-efi "* ]]; then
  warn "No UEFI support: most modern PCs need it to boot from USB. Fix: sudo apt install -y grub-efi-amd64-bin"
fi
log "GRUB platforms: ${PLATFORMS[*]}"

# --- Stage the ISO tree (recreated every run) --------------------------------------
rm -rf "$ISO_ROOT"
mkdir -p "$ISO_ROOT/boot/grub"
cp "$KERNEL" "$ISO_ROOT/boot/bzImage"
cp "$INITRD" "$ISO_ROOT/boot/initramfs.cpio.gz"
sed -e "s/@VERSION@/${VERSION}/g" -e 's/\r$//' "$REPO_DIR/configs/grub.cfg" > "$ISO_ROOT/boot/grub/grub.cfg"

# --- Build ------------------------------------------------------------------------
log "Building $ISO"
rm -f "$ISO"
# grub-mkrescue picks up every platform installed under /usr/lib/grub by itself.
grub-mkrescue -o "$ISO" "$ISO_ROOT" -- -volid "TENSOROS_${VERSION//./_}" 2>"$BUILD_DIR/grub-mkrescue.log" \
  || { cat "$BUILD_DIR/grub-mkrescue.log" >&2; die "grub-mkrescue failed"; }

size_mb=$(( $(stat -c %s "$ISO") / 1024 / 1024 ))
(( size_mb <= ISO_MAX_MB )) || die "ISO is ${size_mb}MB, over the ${ISO_MAX_MB}MB budget"

log "Done: $ISO (${size_mb}MB, ${PLATFORMS[*]})"
log "Test it:       scripts/run_qemu.sh --iso"
log "Write to USB:  from Windows, use Rufus in 'DD image' mode or balenaEtcher (WSL can't see USB drives)"
