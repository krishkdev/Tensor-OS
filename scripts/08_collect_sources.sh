#!/usr/bin/env bash
# Phase 4 (license compliance): collect the source code for what a TensorOS
# stick ships, so it can be published next to each release. GPL and LGPL
# software (Linux, BusyBox, GRUB, many Ubuntu packages) may only be passed on
# if its corresponding source is available to the recipients.
#
#   -> $BUILD_DIR/sources/tensoros-<version>-sources/
#        README.txt            what's here and how each binary was built
#        linux/                kernel source at the exact commit + our .config
#        busybox/              BusyBox release tarball + our config (stage-1 boot)
#        nvidia-open-modules/  NVIDIA's open kernel module source (MIT/GPL)
#        ubuntu/               Ubuntu source packages (.dsc + tarballs) for every
#                              package in the OS image, plus GRUB and shim
#                              (built into the boot loader on the stick)
#        MANIFEST.txt          every source package and version
#
# Not included (not open source, or not GPL): NVIDIA's driver userspace and
# CUDA libraries (binary-only, redistributed under NVIDIA's licenses), and the
# linux-firmware files (binary firmware under their own licenses).
# llama.cpp (MIT) is fetched by tag in 05_build_llama.sh; its tag is recorded.
#
# No root needed: a private apt configuration with Ubuntu's deb-src entries.
# Environment overrides: VERSION (default v0.3), MIRROR, SECURITY_MIRROR.

source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

VERSION="${VERSION:-v0.3}"
MIRROR="${MIRROR:-http://archive.ubuntu.com/ubuntu}"
SECURITY_MIRROR="${SECURITY_MIRROR:-http://security.ubuntu.com/ubuntu}"
SUITE=noble
OUT="$BUILD_DIR/sources/tensoros-$VERSION-sources"
APTDIR="$BUILD_DIR/sources/.apt"
ROOTFS="$BUILD_DIR/rootfs.squashfs"
KSRC="$BUILD_DIR/linux"
NVIDIA_VERSION="${NVIDIA_VERSION:-620.70.06}"
NV_SRC="$BUILD_DIR/nvidia-$NVIDIA_VERSION"

[[ -f "$ROOTFS" ]] || die "Missing $ROOTFS; run scripts/02_build_rootfs.sh"
[[ -d "$KSRC/.git" ]] || die "Missing kernel source $KSRC"
command -v unsquashfs >/dev/null || die "unsquashfs not found (apt install squashfs-tools)"
mkdir -p "$OUT"/{linux,busybox,nvidia-open-modules,ubuntu}

# --- 1. Kernel: the exact commit, plus the config it was built with -------------------
KREL=$(cat "$BUILD_DIR/kernel.release")
KCOMMIT=$(git -C "$KSRC" rev-parse HEAD)
if [[ ! -f "$OUT/linux/linux-$KREL.tar.xz" ]]; then
  log "Kernel source $KREL ($KCOMMIT)"
  git -C "$KSRC" archive --format=tar --prefix="linux-$KREL/" HEAD | xz -T0 -6 > "$OUT/linux/linux-$KREL.tar.xz.part"
  mv "$OUT/linux/linux-$KREL.tar.xz.part" "$OUT/linux/linux-$KREL.tar.xz"
fi
# The config, without the path to our private signing key (the key itself is
# not part of the source; anyone rebuilding signs with their own).
sed 's|^CONFIG_MODULE_SIG_KEY=.*|CONFIG_MODULE_SIG_KEY="certs/signing_key.pem"|' "$BUILD_DIR/kernel.config" > "$OUT/linux/config-$KREL"
cp "$REPO_DIR/configs/kernel.fragment" "$OUT/linux/"

# --- 2. BusyBox (stage-1 initramfs) ------------------------------------------------------
bb=$(ls "$BUILD_DIR"/dl/busybox-*.tar.bz2 2>/dev/null | head -1)
[[ -n "$bb" ]] || die "BusyBox tarball not found in $BUILD_DIR/dl"
cp "$bb" "$OUT/busybox/"
bbdir="$BUILD_DIR/$(basename "$bb" .tar.bz2)"
[[ -f "$bbdir/.config" ]] && cp "$bbdir/.config" "$OUT/busybox/config"

# --- 3. NVIDIA open kernel modules -------------------------------------------------------
if [[ ! -f "$OUT/nvidia-open-modules/open-gpu-kernel-modules-$NVIDIA_VERSION.tar.xz" ]]; then
  log "NVIDIA open kernel module source $NVIDIA_VERSION"
  tar -C "$NV_SRC" --exclude='*.o' --exclude='*.ko' --exclude='*.mod*' --exclude='*.cmd' \
      --exclude='.*' --exclude='Module.symvers' --exclude='modules.order' --exclude='conftest*' \
      -cJf "$OUT/nvidia-open-modules/open-gpu-kernel-modules-$NVIDIA_VERSION.tar.xz" kernel-open
fi

# --- 4. Ubuntu source packages -------------------------------------------------------------
# Source package name and version for every installed package in the image...
unsquashfs -cat "$ROOTFS" var/lib/dpkg/status | awk -F': ' '
  /^Package:/ { p = $2; s = $2; sv = "" }
  /^Version:/ { v = $2 }
  /^Source:/  { s = $2; if (match(s, /\(.*\)/)) { sv = substr(s, RSTART + 1, RLENGTH - 2); s = substr(s, 1, RSTART - 2) } }
  /^Status:/  { st = $2 }
  /^$/        { if (st ~ / installed$/) print s, (sv != "" ? sv : v); st = "" }
  END         { if (st ~ / installed$/) print s, (sv != "" ? sv : v) }
' | sort -u > "$APTDIR.list.tmp" 2>/dev/null || true
mkdir -p "$APTDIR"
mv "$APTDIR.list.tmp" "$APTDIR/image-sources.txt"
# ...plus the boot loader built from Ubuntu packages on this host (GRUB, shim).
for p in grub-efi-amd64-bin grub-pc-bin; do
  dpkg-query -W -f '${source:Package} ${source:Version}\n' "$p" 2>/dev/null
done >> "$APTDIR/image-sources.txt"
# shim: the signed binary comes from shim-signed (e.g. 1.58+15.8-0ubuntu1), built
# from the shim source package (15.8-0ubuntu1).
if [[ -f "$BUILD_DIR/cache/secureboot/.ver-shim-signed" ]]; then
  sv=$(cat "$BUILD_DIR/cache/secureboot/.ver-shim-signed")
  echo "shim-signed ${sv%%+*}"   # source version: the part before "+"
  echo "shim ${sv#*+}"
fi >> "$APTDIR/image-sources.txt"
sort -u -o "$APTDIR/image-sources.txt" "$APTDIR/image-sources.txt"
log "$(wc -l < "$APTDIR/image-sources.txt") Ubuntu source packages"

# A private apt setup with deb-src entries (doesn't touch the host's apt).
mkdir -p "$APTDIR"/{lists/partial,cache/archives/partial,etc/preferences.d}
cat > "$APTDIR/etc/sources.list" <<EOF
deb-src $MIRROR $SUITE main universe
deb-src $MIRROR $SUITE-updates main universe
deb-src $SECURITY_MIRROR $SUITE-security main universe
EOF
APT=(apt-get -q -o Dir::Etc::SourceList="$APTDIR/etc/sources.list" -o Dir::Etc::SourceParts=/dev/null
     -o Dir::Etc::Preferences="$APTDIR/etc/preferences" -o Dir::Etc::PreferencesParts="$APTDIR/etc/preferences.d"
     -o Dir::State::Lists="$APTDIR/lists" -o Dir::Cache="$APTDIR/cache" -o Debug::NoLocking=1)
"${APT[@]}" update >/dev/null 2>"$APTDIR/update.log" || { cat "$APTDIR/update.log" >&2; die "apt-get update (deb-src) failed"; }

missing=0
: > "$OUT/MANIFEST.txt"
while read -r src ver; do
  [[ -n "$src" ]] || continue
  if ls "$OUT/ubuntu/${src}_${ver#*:}.dsc" >/dev/null 2>&1; then
    echo "$src $ver" >> "$OUT/MANIFEST.txt"; continue
  fi
  if (cd "$OUT/ubuntu" && "${APT[@]}" source --download-only "$src=$ver" >/dev/null 2>>"$APTDIR/source.log"); then
    echo "$src $ver" >> "$OUT/MANIFEST.txt"
  else
    # The exact version can disappear from the archive after an update; record it.
    warn "source $src=$ver not available from the archive"
    echo "$src $ver MISSING (no longer in the Ubuntu archive; see https://launchpad.net/ubuntu/+source/$src)" >> "$OUT/MANIFEST.txt"
    missing=$((missing + 1))
  fi
done < "$APTDIR/image-sources.txt"

# --- 5. README ------------------------------------------------------------------------------
LLAMA_REF=$(git -C "$BUILD_DIR/llama.cpp" describe --tags --exact-match 2>/dev/null || echo unknown)
cat > "$OUT/README.txt" <<EOF
Source code for TensorOS $VERSION
=================================

This is the source for the free and open-source software on a TensorOS $VERSION
USB stick, so you can study, change and rebuild it. TensorOS's own build
scripts are what turn it into the stick.

linux/                 Linux $KREL: kernel.org stable tree, commit $KCOMMIT,
                       built with config-$KREL (= our configs/kernel.fragment applied
                       to x86_64_defconfig). Modules are signed with a TensorOS key
                       that isn't included: rebuild with your own (certs/signing_key.pem).
busybox/               BusyBox, as used in the stage-1 boot initramfs (static build,
                       config included).
nvidia-open-modules/   NVIDIA open GPU kernel modules $NVIDIA_VERSION (kernel-open/
                       from NVIDIA's driver package), MIT/GPL-2.0.
ubuntu/                Ubuntu 24.04 source packages for every package in the OS image
                       and for GRUB and shim on the boot partition. Unpack one with
                       "dpkg-source -x <name>.dsc". MANIFEST.txt lists name and version.

Not here, because they are not open source or not covered by the GPL:
NVIDIA's driver userspace (libcuda, nvidia-smi, GPU firmware) and CUDA runtime
libraries (binary, redistributed under NVIDIA's licenses, see LICENSES/ on the
stick), and the firmware files in /lib/firmware (their licenses are in
/usr/share/doc/tensoros-firmware/ in the OS image).
llama.cpp (MIT): https://github.com/ggml-org/llama.cpp, tag $LLAMA_REF.
EOF

log "Done: $OUT ($(du -sh "$OUT" | cut -f1); $(wc -l < "$OUT/MANIFEST.txt") source packages listed, $missing missing)"
