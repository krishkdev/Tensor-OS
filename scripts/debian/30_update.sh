#!/usr/bin/env bash
# D4: a signed OS update bundle, installable with `tensor update apply`.
#
#   -> $BUILD_DIR/debian/updates/tensoros-<version>.tar containing
#        vmlinuz, initrd.img, filesystem.squashfs   (from 10_rootfs.sh)
#        version                                    one line, shown in the boot menu
#        manifest       SHA-256 of every file above
#        manifest.sig   signature of the manifest with the TensorOS key
#
# TensorOS installs a bundle only if the signature checks out against the
# TensorOS certificate built into the running OS, and every file matches the
# manifest. (Dev key for now; the release key, kept offline, comes with Phase 4.)
#
# Usage: bash scripts/debian/30_update.sh ["version text"]
#        (default: "<VERSION> (built <UTC date and time>)")

source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

VERSION="${VERSION:-v0.4-dev}"
D="$BUILD_DIR/debian"
SB_KEY="${SB_KEY_DIR:-$BUILD_DIR/keys}/${SB_KEY_NAME:-tensoros-dev}"
LABEL="${1:-$VERSION (built $(date -u '+%Y-%m-%d %H:%M'))}"
[[ "$LABEL" =~ ^[A-Za-z0-9\ ._+():-]{1,80}$ ]] || die "version text may only use letters, digits, spaces and . _ + ( ) : - (max 80)"
for f in vmlinuz initrd.img filesystem.squashfs; do [[ -f "$D/$f" ]] || die "Missing $D/$f; run scripts/debian/10_rootfs.sh"; done
[[ -f "$SB_KEY.key" ]] || die "Missing the signing key $SB_KEY.key"

W="$D/updates/.work"; rm -rf "$W"; mkdir -p "$W"
for f in vmlinuz initrd.img filesystem.squashfs; do ln "$D/$f" "$W/$f" 2>/dev/null || cp "$D/$f" "$W/$f"; done
printf '%s\n' "$LABEL" > "$W/version"
(cd "$W" && sha256sum vmlinuz initrd.img filesystem.squashfs version > manifest)
openssl dgst -sha256 -sign "$SB_KEY.key" -out "$W/manifest.sig" "$W/manifest" || die "signing failed"
openssl dgst -sha256 -verify <(openssl x509 -in "$SB_KEY.crt" -pubkey -noout) -signature "$W/manifest.sig" "$W/manifest" >/dev/null \
  || die "the signature doesn't verify"
name="tensoros-$(printf '%s' "$LABEL" | tr -c 'A-Za-z0-9._-' '_' | tr -s '_' | sed 's/_$//').tar"
# Small files first: tensor update reads the manifest before the big image.
tar --owner=0 --group=0 --numeric-owner -C "$W" -cf "$D/updates/$name" manifest manifest.sig version vmlinuz initrd.img filesystem.squashfs
rm -rf "$W"
echo "$D/updates/$name"
log "Done: $D/updates/$name ($(du -h "$D/updates/$name" | cut -f1)): \"$LABEL\", signed by $(openssl x509 -in "$SB_KEY.crt" -noout -subject -nameopt multiline | sed -n 's/^ *commonName *= //p')"
