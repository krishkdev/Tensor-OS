#!/usr/bin/env bash
# Unit tests for tensor-update (Debian base, D4): bundle verification, A/B slot
# choice and grubenv handling. No root, no VM: the boot partition is a temporary
# directory, `mount` is a stub, and the signing key is a throwaway one.
# The four-boot QEMU test (scripts/debian/test_update.sh) still covers GRUB.
#
#   bash tests/test_update.sh
# Needs: openssl, GNU tar, sha256sum (the tools tensor-update uses).

set -uo pipefail
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
UPDATE="${TENSOR_UPDATE:-$REPO/debian/overlay/usr/lib/tensoros/tensor-update}"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
pass=0; fail=0
ok()  { echo "  PASS  $1"; pass=$((pass + 1)); }
bad() { echo "  FAIL  $1"; [ -n "${OUT:-}" ] && echo "        out: $OUT"; fail=$((fail + 1)); }

# Throwaway keys: the "TensorOS" key the OS trusts, and a foreign one.
mkkey() { openssl req -new -x509 -newkey rsa:2048 -nodes -sha256 -days 1 -subj "/CN=$1/" \
            -keyout "$T/$1.key" -out "$T/$1.crt" 2>/dev/null && openssl x509 -in "$T/$1.crt" -outform DER -out "$T/$1.cer"; }
mkkey trusted && mkkey foreign || { echo "openssl failed"; exit 1; }

# Stubs: remounting the boot partition is a no-op here.
mkdir -p "$T/bin"
printf '#!/bin/sh\nexit 0\n' > "$T/bin/mount"; chmod +x "$T/bin/mount"

# bundle <name> <key> [extra-file]: like scripts/debian/30_update.sh
bundle() {
  local w="$T/w-$1"; rm -rf "$w"; mkdir -p "$w"
  echo "kernel $1" > "$w/vmlinuz"; echo "initrd $1" > "$w/initrd.img"; echo "rootfs $1" > "$w/filesystem.squashfs"
  echo "test $1" > "$w/version"
  (cd "$w" && sha256sum vmlinuz initrd.img filesystem.squashfs version > manifest)
  openssl dgst -sha256 -sign "$T/$2.key" -out "$w/manifest.sig" "$w/manifest"
  local files="manifest manifest.sig version vmlinuz initrd.img filesystem.squashfs"
  if [ -n "${3:-}" ]; then echo "unsigned payload" > "$w/$3"; files="$files $3"; fi
  tar --owner=0 --group=0 -C "$w" -cf "$T/$1.tar" $files
}

# medium <booted slot> [grubenv lines...]: a fresh boot partition, copy a installed
medium() {
  local cur=$1; shift
  rm -rf "$T/m"; mkdir -p "$T/m/boot/grub" "$T/m/live-a"
  echo old > "$T/m/live-a/filesystem.squashfs"; echo 'set slot_version="old"' > "$T/m/live-a/version.cfg"
  { echo "# GRUB Environment Block"; for l in "$@"; do echo "$l"; done; } > "$T/m/boot/grub/grubenv"
  local s; s=$(wc -c < "$T/m/boot/grub/grubenv")
  head -c $((1024 - s)) /dev/zero | tr '\0' '#' >> "$T/m/boot/grub/grubenv"
  echo "BOOT_IMAGE=/live-$cur/vmlinuz boot=live live-media-path=/live-$cur noeject" > "$T/cmdline"
}
run() {
  OUT=$(env PATH="$T/bin:$PATH" TENSOROS_TEST=1 TENSOROS_MEDIUM="$T/m" TENSOROS_CMDLINE="$T/cmdline" \
        TENSOROS_UPDATE_CERT="$T/trusted.cer" sh "$UPDATE" "$@" 2>&1); RC=$?
}
genv() { sed -n "s/^$1=//p" "$T/m/boot/grub/grubenv"; }

echo "tensor-update tests"
bundle good trusted
bundle foreign foreign
bundle extra trusted zz.squashfs        # live-boot mounts every *.squashfs in the slot
cp "$T/good.tar" "$T/tampered.tar"
w="$T/w-good"; echo "evil" > "$w/filesystem.squashfs"
tar --owner=0 --group=0 -C "$w" -cf "$T/tampered.tar" manifest manifest.sig version vmlinuz initrd.img filesystem.squashfs

medium a
run apply "$T/good.tar"
[[ $RC == 0 && "$(genv next)" == b && "$(genv state)" == pending && -f "$T/m/live-b/filesystem.squashfs" ]] \
  && ok "signed bundle goes into the other copy, pending" || bad "apply good bundle (rc=$RC)"
grep -q 'slot_version="test good"' "$T/m/live-b/version.cfg" 2>/dev/null && ok "version.cfg written" || bad "version.cfg"
[[ "$(cat "$T/m/live-a/filesystem.squashfs")" == old ]] && ok "running copy untouched" || bad "running copy changed"
[[ "$(wc -c < "$T/m/boot/grub/grubenv")" == 1024 ]] && ok "grubenv stays 1024 bytes" || bad "grubenv size $(wc -c < "$T/m/boot/grub/grubenv")"

run apply "$T/good.tar"
[[ $RC != 0 && $OUT == *"already waiting"* ]] && ok "second apply while pending refused" || bad "apply while pending (rc=$RC)"

medium a
run apply "$T/foreign.tar"
[[ $RC != 0 && $OUT == *"SIGNATURE INVALID"* && -z "$(genv state)" && ! -e "$T/m/live-b" ]] \
  && ok "foreign signature refused, nothing changed" || bad "foreign signature (rc=$RC)"

medium a
run apply "$T/tampered.tar"
[[ $RC != 0 && -z "$(genv state)" && ! -e "$T/m/live-b/filesystem.squashfs" ]] \
  && ok "tampered file refused, nothing installed" || bad "tampered bundle (rc=$RC)"

medium a
run apply "$T/extra.tar"
[[ $RC != 0 && $OUT == *"not in its signed manifest"* && -z "$(genv state)" && ! -e "$T/m/live-b/zz.squashfs" ]] \
  && ok "file not in the signed manifest refused" || bad "unlisted file accepted (rc=$RC)"

# Booted the other copy from the menu ("the other installed version"): copy a is
# still the confirmed way back, so an update must not overwrite it.
medium b "slot=a"; mkdir -p "$T/m/live-b"; echo old > "$T/m/live-b/filesystem.squashfs"
run apply "$T/good.tar"
[[ $RC != 0 && $OUT == *"confirmed one"* && -z "$(genv state)" && "$(cat "$T/m/live-a/filesystem.squashfs")" == old ]] \
  && ok "running the non-confirmed copy: refuses to overwrite the confirmed one" || bad "overwrote the confirmed copy (rc=$RC)"

medium b "slot=a" "next=b" "state=trying"
run confirm
[[ $RC == 0 && "$(genv slot)" == b && -z "$(genv next)" && -z "$(genv state)" ]] && ok "confirm: trying copy becomes the slot" || bad "confirm trying"
[[ "$(wc -c < "$T/m/boot/grub/grubenv")" == 1024 ]] && ok "grubenv 1024 bytes after confirm" || bad "grubenv size after confirm"

medium a "slot=a" "next=b" "state=rolledback"
run confirm
[[ "$(genv slot)" == a && -z "$(genv next)" && -z "$(genv state)" ]] && ok "confirm after rollback keeps the working slot" || bad "confirm rolledback"

medium a "slot=a" "next=b" "state=trying"
run confirm
[[ "$(genv state)" == trying ]] && ok "confirm on the wrong copy changes nothing" || bad "confirm on wrong copy"

echo
echo "$pass passed, $fail failed"
[[ $fail == 0 ]]
