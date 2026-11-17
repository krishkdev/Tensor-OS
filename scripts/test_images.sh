#!/usr/bin/env bash
# End-to-end test of the flashable images (07_build_images.sh) in QEMU, the way a
# user gets them: an image written to a bigger USB stick.
#
#   1. Build a test "Ready" image (uncompressed, with the small test model: the VM
#      runs it on its CPU) into $BUILD_DIR/images-test.
#   2. "Flash" it onto a 12 GB virtual stick. First boot (UEFI, Secure Boot on):
#      the data partition must grow to the end of the stick, keep its files, and
#      the full API self-test must pass.
#   3. Second boot of the same stick through legacy BIOS: the boot code must have
#      survived the partition change, nothing grows again, self-test passes.
#   4. Same image on a VM with too little RAM to hold the data: it must not grow,
#      must say why, and must still boot (2 GB is also too little to run the model,
#      so the API part of that self-test is expected to fail).
#
# BASE=debian tests the Debian-based images (D5): Secure Boot with Microsoft's
# keys only (no enrollment), and no legacy BIOS step (those images are UEFI only).

source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
S="$REPO_DIR/scripts"
T="$BUILD_DIR/images-test"
TEST_MODEL="${TEST_MODEL:-Qwen3-1.7B-Q8_0.gguf}"
STICK="$T/stick.img"
BASE="${BASE:-appliance}"; export BASE
if [[ $BASE == debian ]]; then VERSION="${VERSION:-v0.4-dev}"; SB=ms; else VERSION="${VERSION:-v0.3}"; SB=1; fi
export VERSION

IMAGES_DIR="$T" IMAGES=ready COMPRESS=0 READY_MODELS="$TEST_MODEL" bash "$S/07_build_images.sh" || die "image build failed"
IMG="$T/tensoros-$VERSION-ready.img"

p2() { sfdisk -d "$1" | awk '/start=/ {n++} n == 2 && /start=/ {gsub(/[ ,]/, " "); for (i = 1; i <= NF; i++) { if ($i == "start=") s = $(i+1); if ($i == "size=") z = $(i+1) } print s, z; exit}'; }
smoke() {  # smoke <log name> <env...>: boot the stick, run the API self-test
  local name=$1; shift
  local rc=0
  env USB_IMAGE="$STICK" "$@" bash "$S/run_qemu.sh" --usb --smoke > "$T/$name.log" 2>&1 || rc=$?
  cat "$BUILD_DIR/qemu-smoke.log" >> "$T/$name.log"   # the whole serial console
  return $rc
}
banner_data() { sed 's/\x1b\[[0-9;]*[A-Za-z]//g' "$T/$1.log" | grep -a 'data partition  :' | head -1; }

fail=0
check() { if eval "$2"; then log "PASS  $1"; else warn "FAIL  $1"; fail=1; fi; }

# --- 2. First boot on a 12 GB stick ----------------------------------------------------
cp --sparse=always "$IMG" "$STICK"; truncate -s 12G "$STICK"
read -r s0 z0 < <(p2 "$STICK")
log "First boot (UEFI, Secure Boot on) on a 12 GB stick; data partition: $(( z0 / 2048 )) MB"
rc=0; smoke first SECURE_BOOT=$SB QEMU_MEM=8G || rc=$?
read -r s1 z1 < <(p2 "$STICK")
total=$(( $(stat -c %s "$STICK") / 512 ))
log "  $(banner_data first)"
check "first boot self-test passed" '[[ $rc == 0 ]]'
check "data partition grew to the end of the stick ($(( z1 / 2048 )) MB)" '[[ $s1 == "$s0" && $(( s1 + z1 )) -ge $(( total - 2048 )) ]]'
check "boot screen says it grew" 'banner_data first | grep -q "grown to the whole USB stick"'
check "model and config survived (API answered)" 'grep -aq "SMOKE: chat reply" "$T/first.log"'

# --- 3. Second boot (legacy BIOS; Debian images: UEFI again) -------------------------------
if [[ $BASE == debian ]]; then second=(SECURE_BOOT=$SB); what="UEFI"; else second=(FIRMWARE=bios); what="legacy BIOS"; fi
log "Second boot ($what) of the same stick"
rc=0; smoke second "${second[@]}" QEMU_MEM=8G || rc=$?
read -r s2 z2 < <(p2 "$STICK")
check "$what boot still works after the partition change" '[[ $rc == 0 ]]'
check "nothing grows again (marker gone)" '[[ $z2 == "$z1" ]] && ! banner_data second | grep -q "grown\|not grown"'

# --- 4. Too little RAM ---------------------------------------------------------------------
cp --sparse=always "$IMG" "$STICK"; truncate -s 12G "$STICK"
log "First boot with too little RAM to hold the data"
rc=0; smoke lowram SECURE_BOOT=$SB QEMU_MEM=2048M SMOKE_TIMEOUT=${LOWRAM_TIMEOUT:-420} || rc=$?
read -r s3 z3 < <(p2 "$STICK")
log "  $(banner_data lowram)"
check "low RAM: TensorOS still booted (no panic)" 'grep -aq "kernel -> /init\|data partition  :" "$T/lowram.log" && ! grep -aq "Kernel panic" "$T/lowram.log"'
check "low RAM: partition left as it was" '[[ $z3 == "$z0" ]]'
check "low RAM: boot screen says why" 'banner_data lowram | grep -q "not grown to the whole stick yet"'

rm -f "$STICK"
[[ $fail == 0 ]] && log "All image tests PASSED" || die "Image tests FAILED (logs: $T/*.log)"
