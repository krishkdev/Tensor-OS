#!/usr/bin/env bash
# D2: NVIDIA's open kernel modules for Debian 13's kernel, signed with the TensorOS key.
#
#   -> $BUILD_DIR/debian/nvidia/lib/modules/<krel>/updates/nvidia/{nvidia,nvidia-uvm}.ko
#   -> $BUILD_DIR/debian/nvidia/kernel.release   the kernel they're for; 10_rootfs.sh
#      installs exactly this kernel, so modules and kernel always match
#
# Compiled inside a throwaway Debian 13 build environment (mmdebstrap, rootless)
# with Debian's own GCC and Debian's headers for that exact kernel. Signed
# outside it, so the private key never enters any image or build environment.
#
# Why our key: only Ubuntu ships NVIDIA modules pre-signed. Debian's kernel
# trusts every key enrolled in shim's list (MOK) for modules
# (CONFIG_INTEGRITY_MACHINE_KEYRING, no CA requirement), so on an NVIDIA PC with
# Secure Boot on the user enrolls the TensorOS key once. With Secure Boot off,
# Debian loads them as they are.
#
# The NVIDIA userspace (libcuda, nvidia-smi, GSP firmware) is the same as stage 1:
# 04_build_nvidia.sh (nvidia-stage), unmodified NVIDIA files of the same version.

source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

NVIDIA_VERSION="${NVIDIA_VERSION:-620.70.06}"
RUN_FILE="$BUILD_DIR/dl/NVIDIA-Linux-x86_64-${NVIDIA_VERSION}.run"
SB_KEY="${SB_KEY_DIR:-$BUILD_DIR/keys}/${SB_KEY_NAME:-tensoros-dev}"
SIGN_FILE="$BUILD_DIR/linux/scripts/sign-file"   # the kernel's signing tool (any kernel's works)
OUT="$BUILD_DIR/debian/nvidia"
WORK="$BUILD_DIR/debian/nvidia-build"

[[ -f "$RUN_FILE" ]] || die "Missing $RUN_FILE; run scripts/04_build_nvidia.sh (it downloads and verifies it)"
[[ -f "$SB_KEY.key" && -f "$SB_KEY.crt" ]] || die "Missing the signing key $SB_KEY.*; run scripts/01a_secureboot.sh"
[[ -x "$SIGN_FILE" ]] || die "Missing $SIGN_FILE (built with the stage-1 kernel, scripts/01_build_kernel.sh)"
command -v mmdebstrap >/dev/null || die "mmdebstrap not found"

KREL=$(deb_kernel_release)
[[ "$KREL" =~ ^[0-9]+\.[0-9]+\.[0-9]+.*-amd64$ ]] || die "Couldn't find Debian's current kernel version (got '$KREL')"
DEST="$OUT/lib/modules/$KREL/updates/nvidia"
if [[ -f "$DEST/nvidia.ko" && -f "$DEST/nvidia-uvm.ko" && "$(cat "$OUT/nvidia.version" 2>/dev/null)" == "$NVIDIA_VERSION" ]]; then
  log "NVIDIA $NVIDIA_VERSION modules for Debian's kernel $KREL already built"
  exit 0
fi
log "Building NVIDIA $NVIDIA_VERSION open modules for Debian's kernel $KREL"

# Fresh source (kernel-open/) from NVIDIA's package.
rm -rf "$WORK"; mkdir -p "$WORK"
sh "$RUN_FILE" --extract-only --target "$WORK/nv" >/dev/null || die "extracting $RUN_FILE failed"
mkdir -p "$WORK/src/build"; cp -a "$WORK/nv/kernel-open" "$WORK/src/build/"
mkdir -p "$WORK/out"

# The build environment exists only for these hooks (target /dev/null: nothing is kept).
# Debian splits a kernel's headers: linux-headers-<ver>-common holds the source
# headers (NVIDIA's SYSSRC), linux-headers-<ver>-amd64 the config and generated
# files (SYSOUT). With the wrong split NVIDIA's feature checks fail silently.
mmdebstrap --mode=unshare --variant=minbase \
  --keyring="$(deb_keyring_public)" \
  --aptopt='APT::Install-Recommends "false"' \
  --include="build-essential,kmod,linux-headers-$KREL" \
  --customize-hook="sync-in $WORK/src /" \
  --customize-hook="chroot \"\$1\" sh -c 'cd /build/kernel-open && make -j$JOBS SYSSRC=/usr/src/linux-headers-${KREL%-amd64}-common SYSOUT=/usr/src/linux-headers-$KREL modules > /build/make.log 2>&1 || { tail -n 40 /build/make.log; exit 1; }'" \
  --customize-hook="copy-out /build/kernel-open/nvidia.ko /build/kernel-open/nvidia-uvm.ko /build/make.log $WORK/out/" \
  "$DEB_SUITE" /dev/null \
  "deb $DEB_MIRROR $DEB_SUITE main" \
  "deb $DEB_MIRROR $DEB_SUITE-updates main" \
  "deb $DEB_SECURITY $DEB_SUITE-security main" \
  > "$WORK/mmdebstrap.log" 2>&1 \
  || { tail -n 40 "$WORK/mmdebstrap.log" >&2; die "building the NVIDIA modules failed (log: $WORK/mmdebstrap.log)"; }

for m in nvidia nvidia-uvm; do
  [[ -f "$WORK/out/$m.ko" ]] || die "$m.ko was not built (see $WORK/out/make.log)"
  vm=$(modinfo -F vermagic "$WORK/out/$m.ko" | awk '{print $1}')
  [[ "$vm" == "$KREL" ]] || die "$m.ko is for kernel '$vm', expected '$KREL'"
done

# Strip, then sign (stripping would remove a signature). SHA-256, as Debian's
# kernel uses (CONFIG_MODULE_SIG_HASH).
rm -rf "$OUT"; mkdir -p "$DEST"
for m in nvidia nvidia-uvm; do
  install -m 0644 "$WORK/out/$m.ko" "$DEST/$m.ko"
  strip --strip-debug "$DEST/$m.ko"
  "$SIGN_FILE" sha256 "$SB_KEY.key" "$SB_KEY.crt" "$DEST/$m.ko" || die "signing $m.ko failed"
  [[ "$(modinfo -F signer "$DEST/$m.ko")" == "$(openssl x509 -in "$SB_KEY.crt" -noout -subject -nameopt multiline | sed -n 's/^ *commonName *= //p')" ]] \
    || die "$m.ko is not signed with the TensorOS key"
done
echo "$KREL" > "$OUT/kernel.release"
echo "$NVIDIA_VERSION" > "$OUT/nvidia.version"
rm -rf "$WORK"
log "Done: $DEST ($(du -sh "$DEST" | cut -f1)), signed by \"$(modinfo -F signer "$DEST/nvidia.ko")\""
