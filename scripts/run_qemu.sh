#!/usr/bin/env bash
# Boot TensorOS (bzImage + initramfs) in headless QEMU.
#
# Usage:
#   scripts/run_qemu.sh            interactive serial console (Ctrl-A X to quit QEMU)
#   scripts/run_qemu.sh --smoke    automated boot test; exits 0 only if /init reports
#                                  TENSOROS_SMOKE_PASS with no kernel panic
#   scripts/run_qemu.sh --iso      boot the ISO through GRUB instead of -kernel/-initrd
#                                  (press 's' at the menu for the serial console);
#                                  combine with --smoke to test the ISO end to end
#   scripts/run_qemu.sh -- ARGS    extra arguments passed straight to QEMU
#
# Environment overrides:
#   QEMU_MEM (default 1G), QEMU_CPUS (default 2), KERNEL_APPEND (extra cmdline, not with --iso),
#   HOST_PORT (default 8080, forwarded to guest port 8080), SMOKE_TIMEOUT (default 120s),
#   VERSION (default v0.1, picks the ISO file)

source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

KERNEL="$BUILD_DIR/bzImage"
INITRD="$BUILD_DIR/initramfs.cpio.gz"
ISO="$BUILD_DIR/tensoros-${VERSION:-v0.1}.iso"

SMOKE=0
USE_ISO=0
EXTRA=()
while (($#)); do
  case "$1" in
    --smoke) SMOKE=1 ;;
    --iso) USE_ISO=1 ;;
    --) shift; EXTRA=("$@"); break ;;
    *) die "Unknown argument: $1" ;;
  esac
  shift
done

if [[ "$USE_ISO" == 1 ]]; then
  [[ -f "$ISO" ]] || die "Missing $ISO; run scripts/03_build_iso.sh"
  MEDIA=(-cdrom "$ISO" -boot d)
else
  [[ -f "$KERNEL" ]] || die "Missing $KERNEL; run scripts/01_build_kernel.sh"
  [[ -f "$INITRD" ]] || die "Missing $INITRD; run scripts/02_build_rootfs.sh"
  MEDIA=(-kernel "$KERNEL" -initrd "$INITRD")
fi

APPEND="console=ttyS0 panic=-1 ${KERNEL_APPEND:-}"
ACCEL=()
if [[ -r /dev/kvm && -w /dev/kvm ]]; then
  ACCEL=(-enable-kvm -cpu host)
else
  warn "KVM unavailable; using software emulation (slow, boot timings not representative)"
fi

QEMU=(qemu-system-x86_64
  "${ACCEL[@]}"
  -m "${QEMU_MEM:-1G}" -smp "${QEMU_CPUS:-2}"
  "${MEDIA[@]}"
  -nographic -no-reboot
  -netdev "user,id=net0,hostfwd=tcp::${HOST_PORT:-8080}-:8080"
  -device virtio-net-pci,netdev=net0
  "${EXTRA[@]}")

if [[ "$SMOKE" == 0 ]]; then
  if [[ "$USE_ISO" == 1 ]]; then
    log "Booting $ISO (press 's' at the GRUB menu for the serial console; Ctrl-A X to quit)"
    exec "${QEMU[@]}"
  fi
  log "Booting TensorOS (Ctrl-A X to quit)"
  exec "${QEMU[@]}" -append "$APPEND"
fi

LOG="$BUILD_DIR/qemu-smoke.log"
set +e
if [[ "$USE_ISO" == 1 ]]; then
  log "Smoke test: booting $ISO, selecting the GRUB self-test entry (log: $LOG)"
  # Keep pressing the self-test hotkey 't' on the serial line until GRUB picks it
  # up (keys sent before GRUB starts are dropped). Extra keystrokes after that are
  # ignored, because the self-test never reads the console.
  { for _ in $(seq 1 10); do sleep 0.5; printf 't'; done; } \
    | timeout "${SMOKE_TIMEOUT:-120}" "${QEMU[@]}" >"$LOG" 2>&1
  rc=${PIPESTATUS[1]}
else
  log "Smoke test: booting with tensoros.smoke=1 (log: $LOG)"
  timeout "${SMOKE_TIMEOUT:-120}" "${QEMU[@]}" -append "$APPEND tensoros.smoke=1" </dev/null >"$LOG" 2>&1
  rc=$?
fi
set -e

sed -n '/_____/,$p' "$LOG" | tr -d '\r'
if grep -aq 'Kernel panic' "$LOG"; then
  die "Kernel panic during boot (see $LOG)"
elif [[ "$rc" == 124 ]]; then
  die "Timed out after ${SMOKE_TIMEOUT:-120}s (see $LOG)"
elif grep -aq 'TENSOROS_SMOKE_PASS' "$LOG"; then
  log "Smoke test PASSED"
else
  die "Smoke test FAILED (see $LOG)"
fi
