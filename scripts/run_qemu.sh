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
#   SECURE_BOOT (--usb): 1 (default) = Secure Boot on, Microsoft keys, TensorOS key
#                enrolled; 0 = off; nokey = on, key NOT enrolled: shim must refuse GRUB
#                and open MokManager; tamper = on, kernel swapped for an unsigned one:
#                GRUB must refuse it. --smoke checks the refusals too. ms = on, only
#                Microsoft's keys, nothing enrolled, and it must boot normally (the
#                Debian base: Debian's signed chain needs no enrollment).
#   FIRMWARE (--usb): uefi (default) or bios = legacy BIOS boot (SeaBIOS)
#   USB_IMAGE (--usb): the stick to boot (default: the test image from 06_build_usb.sh)
#   NO_KVM=1: software emulation (slow; but no KVM SMM bug under WSL2, so UEFI runtime services work)

source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

KERNEL="$BUILD_DIR/bzImage"
INITRD="$BUILD_DIR/initramfs.cpio.gz"
ISO="$BUILD_DIR/tensoros-${VERSION:-v0.1}.iso"
USBIMG="${USB_IMAGE:-$BUILD_DIR/usb/tensoros-usb-test.img}"
OVMF_CODE=/usr/share/OVMF/OVMF_CODE_4M.fd
OVMF_VARS_TEMPLATE=/usr/share/OVMF/OVMF_VARS_4M.fd
OVMF_SB_CODE=/usr/share/OVMF/OVMF_CODE_4M.secboot.fd
OVMF_SB_VARS=/usr/share/OVMF/OVMF_VARS_4M.ms.fd     # Microsoft keys enrolled, Secure Boot on
SB_PY="$BUILD_DIR/secureboot/python"
SB_KEY="${SB_KEY_DIR:-$BUILD_DIR/keys}/${SB_KEY_NAME:-tensoros-dev}"
TENSOROS_MOK_OWNER=6e8f0b44-6a1b-4c43-9d2e-7c1f3a5b9e10   # owner GUID for the test MOK entry
FIRMWARE="${FIRMWARE:-uefi}"
SECURE_BOOT="${SECURE_BOOT:-1}"
[[ "$FIRMWARE" == bios ]] && SECURE_BOOT=0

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
    STICK="$USBIMG"
    case "$SECURE_BOOT" in
      0) # Fresh UEFI variable store each run, so no stale boot entries.
         cp "$OVMF_VARS_TEMPLATE" "$BUILD_DIR/OVMF_VARS.fd"
         FW=(-drive "if=pflash,format=raw,readonly=on,file=$OVMF_CODE"
             -drive "if=pflash,format=raw,file=$BUILD_DIR/OVMF_VARS.fd") ;;
      1|nokey|tamper|ms)
         # Secure Boot on, with Microsoft's keys (like a store-bought PC). The
         # secure-boot OVMF build needs SMM, which needs the q35 machine.
         [[ -f "$OVMF_SB_CODE" && -f "$OVMF_SB_VARS" ]] || die "OVMF Secure Boot firmware not found (apt install ovmf)"
         if [[ "$SECURE_BOOT" == nokey || "$SECURE_BOOT" == ms ]]; then
           # Only Microsoft's keys, nothing enrolled: what a store-bought PC has.
           cp "$OVMF_SB_VARS" "$BUILD_DIR/OVMF_VARS.fd"
         else
           # TensorOS key already enrolled in shim's list (what MokManager does
           # on a real PC's first boot), so the self-test runs unattended.
           [[ -f "$SB_KEY.crt" && -d "$SB_PY" ]] || die "Missing $SB_KEY.crt or $SB_PY; run scripts/01a_secureboot.sh"
           python3 -I -c 'import sys, runpy; sys.path.insert(0, sys.argv.pop(1)); sys.argv[0] = "virt-fw-vars"; runpy.run_module("virt.firmware.vars", run_name="__main__")' \
             "$SB_PY" -i "$OVMF_SB_VARS" -o "$BUILD_DIR/OVMF_VARS.fd" --add-mok "$TENSOROS_MOK_OWNER" "$SB_KEY.crt" >/dev/null 2>&1 \
             || die "Couldn't enroll the TensorOS key into the OVMF variable store"
         fi
         FW=(-machine q35,smm=on -global driver=cfi.pflash01,property=secure,value=on
             -drive "if=pflash,format=raw,readonly=on,file=$OVMF_SB_CODE"
             -drive "if=pflash,format=raw,file=$BUILD_DIR/OVMF_VARS.fd")
         if [[ "$SECURE_BOOT" == tamper ]]; then
           # Same stick, but the kernel replaced by an unsigned copy: GRUB must refuse it.
           STICK="$BUILD_DIR/usb/tamper-test.img"
           cp --sparse=always "$USBIMG" "$STICK"
           MTOOLS_SKIP_CHECK=1 mcopy -o -i "$STICK@@1M" "$KERNEL" ::/boot/bzImage
         fi ;;
      *) die "SECURE_BOOT must be 0, 1, ms, nokey or tamper" ;;
    esac
    [[ "$FIRMWARE" == bios ]] && FW=()   # SeaBIOS, QEMU's default firmware
    MEDIA=("${FW[@]}"
           -device qemu-xhci,id=xhci
           -drive "if=none,id=usbstick,format=raw,file=$STICK"
           -device usb-storage,bus=xhci.0,drive=usbstick,removable=on,bootindex=0)
    HOTKEY="${GRUB_KEY:-z}"   # w = Wi-Fi self-test (simulated radios)
    # Secure Boot OVMF uses SMM; under WSL2's nested KVM, a running kernel's SMM
    # calls crash QEMU. Entry y is z with efi=noruntime (the boot chain is still
    # fully verified before Linux starts).
    [[ "$SECURE_BOOT" != 0 && -z "${GRUB_KEY:-}" ]] && grep -qi microsoft /proc/version && HOTKEY=y
    MEM_DEFAULT=6G; CPUS_DEFAULT=4; TIMEOUT_DEFAULT=900
    [[ "$SECURE_BOOT" == nokey || "$SECURE_BOOT" == tamper ]] && TIMEOUT_DEFAULT=90 ;;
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
if [[ -r /dev/kvm && -w /dev/kvm && "${NO_KVM:-0}" != 1 ]]; then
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

if [[ "$MODE" == usb && ( "$SECURE_BOOT" == nokey || "$SECURE_BOOT" == tamper ) ]]; then
  # Negative tests: the boot chain must stop before Linux starts.
  if grep -aq 'EFI stub\|kernel -> /init' "$LOG"; then
    die "Secure Boot test '$SECURE_BOOT': Linux started, but it must have been refused (see $LOG)"
  fi
  case "$SECURE_BOOT" in
    nokey)  want='Security Violation\|Verification failed\|Shim UEFI key management' ;;
    tamper) want='bad shim signature\|Security Violation\|load the kernel first' ;;
  esac
  if grep -aq "$want" "$LOG"; then
    log "Secure Boot test '$SECURE_BOOT' PASSED: refused: $(grep -ao "$want" "$LOG" | head -1)"
    exit 0
  fi
  die "Secure Boot test '$SECURE_BOOT': no refusal message found (see $LOG)"
fi

sed -n '/_____/,$p' "$LOG" | tr -d '\r' | grep -av '^\[ *[0-9.]*\] '
if [[ "$MODE" == usb && ( "$SECURE_BOOT" == 1 || "$SECURE_BOOT" == ms ) ]] && ! grep -aq 'Secure Boot: on' "$LOG"; then
  die "Booted, but TensorOS didn't report Secure Boot as on (see $LOG)"
fi
if grep -aq 'Kernel panic' "$LOG"; then
  die "Kernel panic during boot (see $LOG)"
elif grep -aq 'TENSOROS_SMOKE_PASS' "$LOG"; then
  log "Smoke test PASSED"
elif [[ "$rc" == 124 ]]; then
  die "Timed out after ${TIMEOUT}s (see $LOG)"
else
  die "Smoke test FAILED (see $LOG)"
fi
