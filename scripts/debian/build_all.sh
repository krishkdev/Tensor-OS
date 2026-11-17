#!/usr/bin/env bash
# Build TensorOS on the Debian 13 base, then run the QEMU self-test with Secure
# Boot on and nothing enrolled (Debian's signed boot chain).
#
#   bash scripts/debian/build_all.sh            build + test
#   SKIP_TEST=1 bash scripts/debian/build_all.sh   build only
#
# Reuses the AI engine built by the stage-1 scripts (llama.cpp, NVIDIA userspace,
# models): 05_build_llama.sh, 04_build_nvidia.sh, fetch_model.sh. Each step skips
# work that's already done.

source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
S="$REPO_DIR/scripts"
step() { log "=== $1"; shift; bash "$@" || die "step failed: $*"; }

[[ -d "$BUILD_DIR/llama-stage" ]]  || step "llama-server (CUDA, Vulkan, all CPUs)" "$S/05_build_llama.sh"
[[ -d "$BUILD_DIR/nvidia-stage" ]] || step "NVIDIA userspace" "$S/04_build_nvidia.sh"
step "models"              "$S/fetch_model.sh"
step "NVIDIA modules for Debian's kernel (signed)" "$S/debian/05_nvidia.sh"
step "Debian 13 rootfs"    "$S/debian/10_rootfs.sh"
step "USB layout + test image" "$S/debian/20_usb.sh"
if [[ "${SKIP_TEST:-0}" != 1 ]]; then
  USB_IMAGE="$BUILD_DIR/debian/usb/tensoros-debian-test.img" SECURE_BOOT=ms \
    step "QEMU self-test (Secure Boot on, nothing enrolled)" "$S/run_qemu.sh" --usb --smoke
fi
log "All done: $BUILD_DIR/debian/usb/"
