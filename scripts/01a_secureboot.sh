#!/usr/bin/env bash
# Phase 3 step 5: Secure Boot. Fetch the Microsoft-signed boot shim and the
# signing tools, and create the TensorOS signing key (only once).
#
# How a TensorOS USB boots with Secure Boot on:
#   firmware -> shim (signed by Microsoft; trusted by every PC)
#            -> GRUB (signed with the TensorOS key)  -> Linux kernel (same key)
#            -> kernel modules (same key, enforced by the kernel itself)
# A PC trusts the TensorOS key once its owner enrolls it in shim's key list
# ("MOK"): on the first boot shim can't verify GRUB, opens MokManager, and the
# user picks "Enroll key from disk" -> TENSOROS -> TensorOS-key.cer. Once per PC.
#
#   -> $SB_KEY_DIR (default $BUILD_DIR/keys)   created once, NEVER regenerated:
#        $SB_KEY_NAME.key   private key. Keep it private: whoever has it can sign
#                           software that every PC which enrolled the key trusts.
#                           Never copy it into the repo or onto a USB drive.
#        $SB_KEY_NAME.crt   certificate (PEM)
#        $SB_KEY_NAME.cer   certificate (DER): the file users enroll
#        $SB_KEY_NAME.pem   key + certificate, for kernel module signing
#   -> $BUILD_DIR/secureboot/
#        shimx64.efi, mmx64.efi   Ubuntu's shim (Microsoft-signed) and MokManager
#        grub.sbat                GRUB's SBAT revocation metadata (from Ubuntu's signed
#                                 GRUB of the same version as the GRUB we build from)
#        bin/sbsign, bin/sbverify, python/   signing tools, virt-fw-vars (QEMU tests)
#
# No sudo needed: packages are downloaded and unpacked, not installed.
#
# Environment overrides:
#   SB_KEY_DIR   where the signing key lives (default $BUILD_DIR/keys)
#   SB_KEY_NAME  default tensoros-dev. A release key (Phase 4) gets its own name;
#                PCs that enrolled the dev key then have to enroll the new one.

source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

SB_KEY_DIR="${SB_KEY_DIR:-$BUILD_DIR/keys}"
SB_KEY_NAME="${SB_KEY_NAME:-tensoros-dev}"
SB="$BUILD_DIR/secureboot"
CACHE="$BUILD_DIR/cache/secureboot"
PKGS="shim-signed grub-efi-amd64-signed sbsigntool python3-virt-firmware"

for t in apt-get dpkg-deb openssl objcopy; do
  command -v "$t" >/dev/null || die "$t not found"
done
python3 -c 'import cryptography' 2>/dev/null || die "python3-cryptography missing (sudo apt install python3-cryptography)"

# --- 1. Packages (downloaded into the cache, unpacked into $SB) --------------------------
mkdir -p "$CACHE"
for p in $PKGS; do
  ver="$(apt-cache policy "$p" | awk '/Candidate:/ {print $2}')"
  [[ -n "$ver" && "$ver" != "(none)" ]] || die "Package $p not found (sudo apt update?)"
  ls "$CACHE/${p}_"*.deb >/dev/null 2>&1 && [[ -f "$CACHE/.ver-$p" && "$(cat "$CACHE/.ver-$p")" == "$ver" ]] && continue
  log "Downloading $p $ver"
  rm -f "$CACHE/${p}_"*.deb
  (cd "$CACHE" && apt-get download -q "$p=$ver" >/dev/null) || die "apt-get download $p=$ver failed"
  echo "$ver" > "$CACHE/.ver-$p"
done

rm -rf "$SB"; mkdir -p "$SB/x" "$SB/bin"
for p in $PKGS; do dpkg-deb -x "$CACHE/${p}_"*.deb "$SB/x"; done
install -m 0644 "$SB/x/usr/lib/shim/shimx64.efi.signed.latest" "$SB/shimx64.efi"
install -m 0644 "$SB/x/usr/lib/shim/mmx64.efi" "$SB/mmx64.efi"
install -m 0755 "$SB/x/usr/bin/sbsign" "$SB/x/usr/bin/sbverify" "$SB/bin/"
mkdir -p "$SB/python"; cp -a "$SB/x/usr/lib/python3/dist-packages/virt" "$SB/python/"
"$SB/bin/sbsign" --help >/dev/null 2>&1 || die "sbsign doesn't run (missing libraries?)"

# The shim must really be Microsoft-signed, or no PC with Secure Boot on boots it.
"$SB/bin/sbverify" --list "$SB/shimx64.efi" | grep -q "Microsoft Corporation UEFI CA" \
  || die "shimx64.efi is not signed by the Microsoft UEFI CA"

# GRUB's SBAT: shim refuses a GRUB without it (and with an outdated one). Ours is
# built from the same Ubuntu GRUB package as Ubuntu's signed one, so it carries
# the same entries, plus one naming TensorOS as the builder.
grub_bin_ver="$(dpkg-query -W -f '${Version}' grub-efi-amd64-bin 2>/dev/null)" \
  || die "grub-efi-amd64-bin not installed (sudo apt install grub-efi-amd64-bin)"
grub_signed_ver="$(cat "$CACHE/.ver-grub-efi-amd64-signed")"
[[ "$grub_signed_ver" == *"+$grub_bin_ver" ]] \
  || die "GRUB versions differ: grub-efi-amd64-bin $grub_bin_ver vs signed $grub_signed_ver (sudo apt upgrade grub-efi-amd64-bin)"
objcopy -O binary --only-section=.sbat "$SB/x/usr/lib/grub/x86_64-efi-signed/grubx64.efi.signed" /dev/stdout \
  | tr -d '\0' > "$SB/grub.sbat"
grep -q '^grub,' "$SB/grub.sbat" || die "No SBAT data in Ubuntu's signed GRUB"
printf 'grub.tensoros,1,TensorOS,grub2,%s,local-build\n' "$grub_bin_ver" >> "$SB/grub.sbat"
rm -rf "$SB/x"

# --- 2. The signing key (once) ---------------------------------------------------------------
K="$SB_KEY_DIR/$SB_KEY_NAME"
if [[ ! -f "$K.key" ]]; then
  log "Creating signing key $K (RSA 2048, 10 years)"
  mkdir -p "$SB_KEY_DIR"; chmod 700 "$SB_KEY_DIR"
  ( umask 077
    # codeSigning only. NOT the "module signing only" OID 1.3.6.1.4.1.2312.16.1.2:
    # shim refuses boot loaders signed by a certificate carrying it. RSA 2048
    # because that's what every firmware and MokManager handles.
    openssl req -new -x509 -newkey rsa:2048 -nodes -sha256 -days 3650 \
      -subj "/CN=TensorOS development signing key/O=TensorOS/" \
      -addext "basicConstraints=critical,CA:FALSE" \
      -addext "keyUsage=digitalSignature" \
      -addext "extendedKeyUsage=codeSigning" \
      -keyout "$K.key" -out "$K.crt" 2>/dev/null ) || die "openssl failed"
fi
[[ -f "$K.crt" ]] || die "$K.key exists but $K.crt is missing"
openssl x509 -in "$K.crt" -noout -text | grep -q '1.3.6.1.4.1.2312.16.1.2' \
  && die "$K.crt has the module-signing-only usage, which shim refuses for boot loaders. Make a new key (other name, or delete $SB_KEY_DIR if nobody enrolled it yet)."
openssl x509 -in "$K.crt" -outform DER -out "$K.cer"
( umask 077; cat "$K.key" "$K.crt" > "$K.pem" )
chmod 600 "$K.key" "$K.pem"

log "Done:"
log "  shim       : $SB/shimx64.efi (Microsoft-signed, Ubuntu shim-signed $(cat "$CACHE/.ver-shim-signed"))"
log "  signing key: $K.key  <- private, keep it off the repo and USB drives"
log "  enroll file: $K.cer  (SHA-1 $(openssl x509 -in "$K.crt" -noout -fingerprint -sha1 | cut -d= -f2))"
