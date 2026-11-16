#!/usr/bin/env bash
# Boot TensorOS in headless QEMU.
#
# Usage:
#   scripts/run_qemu.sh            boot bzImage + initramfs directly, with the USB test
#                                  image attached as a disk (read-only snapshot) for the
#                                  OS image and data partition; serial console (Ctrl-A X quits)
#   scripts/run_qemu.sh --smoke    automated boot test (tensoros.smoke=1); exits 0 only if
#                                  /init reports TENSOROS_SMOKE_PASS with no kernel panic
#   scripts/run_qemu.sh --iso      boot the ISO through BIOS GRUB (press 's' at the menu
#                                  for the serial console); --iso --smoke tests it
#   scripts/run_qemu.sh --usb      boot the USB test image (06_build_usb.sh) through UEFI
#                                  firmware (OVMF) from an emulated USB 3 stick, like the
#                                  laptop does. Press 's' at the menu for the serial console.
#                                  --usb --smoke runs the full API self-test (tensoros.smoke=api)
#   scripts/run_qemu.sh -- ARGS    extra arguments passed straight to QEMU
#
# Environment overrides:
#   QEMU_MEM (default 1G; 6G with --usb, to fit the model), QEMU_CPUS (default 2; 4 with --usb),
#   KERNEL_APPEND (extra cmdline, direct boot only), HOST_PORT (default 8080 -> guest 8080),
#   SMOKE_TIMEOUT (default 120s; 900s with --usb), VERSION (default v0.1, picks the ISO)
#   QEMU_CPU (default host; e.g. Westmere = no AVX, to test old CPUs),
#   GRUB_KEY (--usb: menu hotkey, default z; w = Wi-Fi self-test)

source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

KERNEL="$BUILD_DIR/bzImage"
INITRD="$BUILD_DIR/initramfs.cpio.gz"
ISO="$BUILD_DIR/tensoros-${VERSION:-v0.1}.iso"
USBIMG="$BUILD_DIR/usb/tensoros-usb-test.img"
OVMF_CODE=/usr/share/OVMF/OVMF_CODE_4M.fd
OVMF_VARS_TEMPLATE=/usr/share/OVMF/OVMF_VARS_4M.fd

SMOKE=0
MODE=direct
EXTRA=()
while (($#)); do
  case "$1" in
    --smoke) SMOKE=1 ;;
    --iso) MODE=iso ;;
    --usb) MODE=usb ;;
    --) shift; EXTRA=("$@"); break ;;
    *) die "Unknown argument: $1" ;;
  esac
  shift
done

MEM_DEFAULT=1G; CPUS_DEFAULT=2; TIMEOUT_DEFAULT=120
case "$MODE" in
  iso)
    [[ -f "$ISO" ]] || die "Missing $ISO; run scripts/03_build_iso.sh"
    MEDIA=(-cdrom "$ISO" -boot d)
    HOTKEY=t ;;
  usb)
    [[ -f "$USBIMG" ]] || die "Missing $USBIMG; run scripts/06_build_usb.sh"
    [[ -f "$OVMF_CODE" ]] || die "OVMF UEFI firmware not found (apt install ovmf)"
    # Fresh UEFI variable store each run, so no stale boot entries.
    cp "$OVMF_VARS_TEMPLATE" "$BUILD_DIR/OVMF_VARS.fd"
    MEDIA=(-drive "if=pflash,format=raw,readonly=on,file=$OVMF_CODE"
           -drive "if=pflash,format=raw,file=$BUILD_DIR/OVMF_VARS.fd"
           -device qemu-xhci,id=xhci
           -drive "if=none,id=usbstick,format=raw,file=$USBIMG"
           -device usb-storage,bus=xhci.0,drive=usbstick,removable=on)
    HOTKEY="${GRUB_KEY:-z}"   # w = Wi-Fi self-test (simulated radios)
    MEM_DEFAULT=6G; CPUS_DEFAULT=4; TIMEOUT_DEFAULT=900 ;;
  direct)
    [[ -f "$KERNEL" ]] || die "Missing $KERNEL; run scripts/01_build_kernel.sh"
    [[ -f "$INITRD" ]] || die "Missing $INITRD; run scripts/02b_build_initramfs.sh"
    MEDIA=(-kernel "$KERNEL" -initrd "$INITRD")
    # From v0.3 the OS lives in tensoros/rootfs.squashfs on the TENSOROS
    # partition, so stage 1 needs a disk: attach the USB test image as a virtio
    # disk. snapshot=on: writes go to a temporary file, the image stays unchanged.
    if [[ -f "$USBIMG" ]]; then
      MEDIA+=(-drive "file=$USBIMG,if=virtio,format=raw,snapshot=on")
      MEM_DEFAULT=4G; CPUS_DEFAULT=4; TIMEOUT_DEFAULT=600
    else
      warn "No $USBIMG (run scripts/06_build_usb.sh): stage 1 will not find the OS image"
    fi ;;
esac
TIMEOUT="${SMOKE_TIMEOUT:-$TIMEOUT_DEFAULT}"

APPEND="console=ttyS0 panic=-1 ${KERNEL_APPEND:-}"
ACCEL=()
if [[ -r /dev/kvm && -w /dev/kvm ]]; then
  # QEMU_CPU picks an older CPU model to test CPUs without AVX2/AVX, e.g.
  # QEMU_CPU=Westmere (SSE4.2, no AVX) or QEMU_CPU=SandyBridge (AVX, no AVX2).
  ACCEL=(-enable-kvm -cpu "${QEMU_CPU:-host}")
else
  warn "KVM unavailable; using software emulation (slow, boot timings not representative)"
fi

QEMU=(qemu-system-x86_64
  "${ACCEL[@]}"
  -m "${QEMU_MEM:-$MEM_DEFAULT}" -smp "${QEMU_CPUS:-$CPUS_DEFAULT}"
  "${MEDIA[@]}"
  -nographic -no-reboot
  -netdev "user,id=net0,hostfwd=tcp::${HOST_PORT:-8080}-:8080"
  -device virtio-net-pci,netdev=net0
  "${EXTRA[@]}")

if [[ "$SMOKE" == 0 ]]; then
  case "$MODE" in
    iso) log "Booting $ISO (press 's' at the GRUB menu for the serial console; Ctrl-A X to quit)"; exec "${QEMU[@]}" ;;
    usb) log "Booting $USBIMG via UEFI (press 's' at the GRUB menu for the serial console; Ctrl-A X to quit)"; exec "${QEMU[@]}" ;;
  esac
  log "Booting TensorOS (Ctrl-A X to quit)"
  exec "${QEMU[@]}" -append "$APPEND"
fi

LOG="$BUILD_DIR/qemu-smoke.log"
set +e
if [[ "$MODE" == direct ]]; then
  log "Smoke test: booting with tensoros.smoke=1 (log: $LOG)"
  timeout "$TIMEOUT" "${QEMU[@]}" -append "$APPEND tensoros.smoke=1" </dev/null >"$LOG" 2>&1
  rc=$?
else
  log "Smoke test: booting $MODE image, selecting GRUB hotkey '$HOTKEY' (log: $LOG, timeout ${TIMEOUT}s)"
  # Keep pressing the hotkey on the serial line until GRUB picks it up (keys sent
  # before GRUB starts are dropped; UEFI firmware takes a few seconds). Extra
  # keystrokes are ignored, because the self-test never reads the console.
  { for _ in $(seq 1 30); do sleep 0.5; printf '%s' "$HOTKEY"; done; } \
    | timeout "$TIMEOUT" "${QEMU[@]}" >"$LOG" 2>&1
  rc=${PIPESTATUS[1]}
fi
set -e

sed -n '/_____/,$p' "$LOG" | tr -d '\r' | grep -av '^\[ *[0-9.]*\] '
if grep -aq 'Kernel panic' "$LOG"; then
  die "Kernel panic during boot (see $LOG)"
elif grep -aq 'TENSOROS_SMOKE_PASS' "$LOG"; then
  log "Smoke test PASSED"
elif [[ "$rc" == 124 ]]; then
  die "Timed out after ${TIMEOUT}s (see $LOG)"
else
  die "Smoke test FAILED (see $LOG)"
fi
