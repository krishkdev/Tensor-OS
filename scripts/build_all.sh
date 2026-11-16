#!/usr/bin/env bash
# Build everything for a TensorOS USB drive, in the right order, then run the
# QEMU self-test. Each step is idempotent and skips work that's already done.
#
#   bash scripts/build_all.sh            build + test
#   SKIP_TEST=1 bash scripts/build_all.sh   build only
#
# Steps:
#   00 check host  -> 01 kernel -> 01b driver modules + firmware -> 04 NVIDIA driver -> 05 llama-server
#   -> fetch_model -> 02b stage-1 initramfs -> 02 rootfs.squashfs -> 06 USB files
#   -> QEMU UEFI/USB self-test
# Then write a real drive from Windows with scripts/write_usb.ps1.

source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
S="$REPO_DIR/scripts"

step() { log "=== $1"; shift; bash "$@" || die "step failed: $*"; }

step "check host"            "$S/00_check_env.sh"
step "Secure Boot key, shim" "$S/01a_secureboot.sh"
step "kernel"                "$S/01_build_kernel.sh"
step "kernel modules"        "$S/01b_stage_modules.sh"
step "NVIDIA driver"         "$S/04_build_nvidia.sh"
step "llama-server"          "$S/05_build_llama.sh"
step "model"                 "$S/fetch_model.sh"
step "stage-1 initramfs"     "$S/02b_build_initramfs.sh"
step "root filesystem"       "$S/02_build_rootfs.sh"
step "USB files"             "$S/06_build_usb.sh"
if [[ "${SKIP_TEST:-0}" != 1 ]]; then
  step "QEMU self-test"      "$S/run_qemu.sh" --usb --smoke
fi
log "All done. Write a USB drive from Windows: scripts\\write_usb.ps1 -DiskNumber <n>"
