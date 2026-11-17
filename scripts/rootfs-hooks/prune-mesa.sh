#!/bin/sh
# mmdebstrap customize hook (02_build_rootfs.sh): keep only the Mesa Vulkan
# drivers TensorOS uses. Usage: prune-mesa.sh <rootfs>
#   RADV (AMD) and ANV (Intel, Gen 9 / Skylake and newer): kept, visible to the
#     Vulkan loader.
#   lavapipe (software Vulkan): kept, but its driver file moves out of the
#     loader's search path. Only the QEMU self-test points VK_DRIVER_FILES at it,
#     so a real machine can never run the model on "software GPU" by accident.
#   Everything else (NVK for NVIDIA, virtio, Asahi, Haswell-era Intel, ...): removed.
set -eu
R=$1
ICD=$R/usr/share/vulkan/icd.d
[ -d "$ICD" ] || { echo "prune-mesa: $ICD missing (mesa-vulkan-drivers not installed?)" >&2; exit 1; }

mkdir -p "$R/usr/share/tensoros/vulkan-test"
lvp=$(ls "$ICD"/lvp_icd*.json 2>/dev/null | head -1)
[ -n "$lvp" ] || { echo "prune-mesa: no lavapipe driver file" >&2; exit 1; }
mv "$lvp" "$R/usr/share/tensoros/vulkan-test/lvp_icd.json"

for j in "$ICD"/*.json; do
  case "${j##*/}" in
    radeon_icd*|intel_icd*) continue ;;
  esac
  lib=$(sed -n 's/.*"library_path": *"\([^"]*\)".*/\1/p' "$j")
  rm -f "$j"
  case "$lib" in
    /*) rm -f "$R$lib" ;;
    ?*) rm -f "$R/usr/lib/x86_64-linux-gnu/$lib" ;;
  esac
done
ls "$ICD"/radeon_icd*.json "$ICD"/intel_icd*.json >/dev/null || { echo "prune-mesa: RADV or ANV driver file missing" >&2; exit 1; }
echo "prune-mesa: Vulkan drivers kept: $(ls "$ICD" | tr '\n' ' ')(+ lavapipe for the self-test)"
