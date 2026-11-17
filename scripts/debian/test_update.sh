#!/usr/bin/env bash
# D4 end-to-end test: OS updates with automatic rollback, in QEMU (Secure Boot on).
#
#   build a signed update bundle -> a test image that carries it -> four boots:
#     1. copy A: a tampered bundle is refused; the real one goes into copy B
#     2. copy B: it was confirmed (now the normal copy); install again into A
#     3. copy A: deliberately not confirmed (an update that fails to start)
#     4. GRUB went back to copy B by itself, and TensorOS reports the rollback
# Each boot does its step and reboots; QEMU's -no-reboot ends each run, and
# grubenv on the test image carries the next step to the next run.

source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
S="$REPO_DIR/scripts"
IMG="$BUILD_DIR/debian/usb/tensoros-debian-test.img"

out=$(bash "$S/debian/30_update.sh" "v0.4-dev update test $(date -u '+%H%M%S')") || die "building the update bundle failed"
bundle=$(printf '%s\n' "$out" | head -1)
rm -f "$BUILD_DIR"/debian/updates/tensoros-v0.4-dev_update_test_1.tar
log "Update bundle: $bundle"
TEST_UPDATE="$bundle" bash "$S/debian/20_usb.sh" >/dev/null || die "building the test image failed"

fail=0
step() {   # step <n> <GRUB hotkey> <description>
  log "Boot $1: $3"
  USB_IMAGE="$IMG" SECURE_BOOT=ms GRUB_KEY=$2 SMOKE_TIMEOUT=900 bash "$S/run_qemu.sh" --usb --smoke > "$BUILD_DIR/debian/update-boot$1.log" 2>&1
  local rc=$?
  sed 's/\x1b\[[0-9;]*[A-Za-z]//g' "$BUILD_DIR/qemu-smoke.log" | tr -d '\r' | grep -a 'SMOKE:' \
    | sed 's/.*tensor-selftest\[[0-9]*\]: //; s/^/    /' | cut -c1-170
  if [[ $rc != 0 ]]; then warn "boot $1 FAILED (log: $BUILD_DIR/debian/update-boot$1.log)"; fail=1; return 1; fi
}
# Boot 1 picks the update self-test entry; later boots take the default entry,
# which runs the step stored in grubenv.
step 1 a "install the update (tamper check first)" \
  && step 2 g "the new copy runs and is confirmed; install a second update" \
  && step 3 g "the second update 'fails to start' (not confirmed)" \
  && step 4 g "automatic rollback to the working copy"
rm -f "$bundle"
[[ $fail == 0 ]] && log "Update test PASSED: install, confirm, tampering refused, automatic rollback" || die "Update test FAILED"
