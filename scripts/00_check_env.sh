#!/usr/bin/env bash
# Phase 1, step 0: check that the WSL host has everything the build needs.
# Prints the exact apt command for anything missing. Exits 1 if packages are missing.

source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

PKGS=(build-essential bc bison flex libssl-dev libelf-dev cpio xorriso isolinux
      grub-pc-bin grub-common grub-efi-amd64-bin mtools qemu-system-x86 ovmf git wget
      mmdebstrap uidmap squashfs-tools zstd exfatprogs dosfstools cmake ninja-build pkg-config)

. /etc/os-release
log "Host: $PRETTY_NAME, kernel $(uname -r), $(nproc) CPUs, $(free -g | awk '/Mem:/{print $2}') GB RAM"
log "BUILD_DIR: $BUILD_DIR ($(df -h "$BUILD_DIR" | awk 'NR==2{print $4}') free, $(stat -f -c %T "$BUILD_DIR") fs)"

if [[ -r /dev/kvm && -w /dev/kvm ]]; then
  log "KVM: available (QEMU will be fast)"
elif [[ -e /dev/kvm ]]; then
  warn "KVM: /dev/kvm exists but you can't use it. Fix: sudo usermod -aG kvm $USER, then 'wsl --shutdown'"
else
  warn "KVM: not available, QEMU will use slow software emulation"
fi

missing=()
for p in "${PKGS[@]}"; do
  dpkg -s "$p" >/dev/null 2>&1 || missing+=("$p")
done

if ((${#missing[@]})); then
  warn "Missing packages: ${missing[*]}"
  echo "  sudo apt update && sudo apt install -y ${missing[*]}"
  exit 1
fi
log "All ${#PKGS[@]} required packages are installed"
