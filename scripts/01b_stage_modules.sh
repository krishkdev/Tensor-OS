#!/usr/bin/env bash
# Phase 3: stage the kernel's loadable driver modules and the firmware they need.
#
#   $BUILD_DIR/kmods (from 01_build_kernel.sh)
#   + firmware files named by the modules (modinfo -F firmware), taken from
#     Ubuntu's linux-firmware packages (configs/firmware-packages.txt)
#   -> $BUILD_DIR/kernel-stage/usr/lib/modules/<krel>/...
#      $BUILD_DIR/kernel-stage/usr/lib/firmware/...
#
# 02_build_rootfs.sh merges kernel-stage into the image and runs depmod there.
# Only firmware a shipped module actually asks for is included (not the whole
# ~600 MB linux-firmware set). NVIDIA's GSP firmware is staged by 04_build_nvidia.sh.
#
# Environment overrides:
#   BUILD_DIR       see common.sh
#   FW_PACKAGES     override configs/firmware-packages.txt (space-separated)

source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

KMODS="$BUILD_DIR/kmods"
STAGE="$BUILD_DIR/kernel-stage"
CACHE="$BUILD_DIR/cache/firmware"
PKG_FILE="$REPO_DIR/configs/firmware-packages.txt"

[[ -f "$BUILD_DIR/kernel.release" ]] || die "Missing $BUILD_DIR/kernel.release; run scripts/01_build_kernel.sh first"
KREL=$(cat "$BUILD_DIR/kernel.release")
[[ -d "$KMODS/lib/modules/$KREL" ]] || die "Missing $KMODS/lib/modules/$KREL; run scripts/01_build_kernel.sh first"
for t in modinfo zstd dpkg-deb apt-get; do command -v "$t" >/dev/null || die "$t not found"; done

# --- 1. Modules ------------------------------------------------------------------
log "Staging kernel modules for $KREL"
rm -rf "$STAGE"
mkdir -p "$STAGE/usr/lib/modules"
cp -a "$KMODS/lib/modules/$KREL" "$STAGE/usr/lib/modules/"
# Links back into the build tree, meaningless on the target.
rm -f "$STAGE/usr/lib/modules/$KREL/build" "$STAGE/usr/lib/modules/$KREL/source"
mapfile -t MODS < <(find "$STAGE/usr/lib/modules/$KREL" -name '*.ko' | sort)
log "  ${#MODS[@]} modules: $(for m in "${MODS[@]}"; do basename "$m" .ko; done | tr '\n' ' ')"

# --- 2. Firmware packages (downloaded once, verified by apt) --------------------------
if [[ -n "${FW_PACKAGES:-}" ]]; then
  read -ra PKGS <<< "$FW_PACKAGES"
else
  mapfile -t PKGS < <(sed -e 's/#.*//' -e 's/[[:space:]]//g' "$PKG_FILE" | grep -v '^$')
fi
mkdir -p "$CACHE"
FWROOT="$CACHE/extracted"
for p in "${PKGS[@]}"; do
  ver=$(apt-cache policy "$p" | awk '/Candidate:/ {print $2}')
  [[ -n "$ver" && "$ver" != "(none)" ]] || die "Package $p not found (sudo apt update?)"
  marker="$CACHE/.extracted-$p-$ver"
  if [[ ! -f "$marker" ]]; then
    log "  downloading $p $ver"
    rm -f "$CACHE/${p}_"*.deb
    (cd "$CACHE" && apt-get download -q "$p=$ver" >/dev/null) || die "apt-get download $p failed"
    dpkg-deb -x "$CACHE/${p}_"*.deb "$FWROOT"
    rm -f "$CACHE"/.extracted-"$p"-* "$CACHE/${p}_"*.deb
    touch "$marker"
  fi
done

# --- 3. Copy only the firmware the modules ask for -------------------------------------
# Ubuntu ships firmware zstd-compressed (foo.bin.zst); store it uncompressed so
# the kernel needs no compressed-firmware support (the SquashFS compresses anyway).
log "Collecting firmware the modules request"
found=0; missing=()
for m in "${MODS[@]}"; do
  while read -r fw; do
    [[ -n "$fw" ]] || continue
    dst="$STAGE/usr/lib/firmware/$fw"
    [[ -e "$dst" ]] && continue
    src=""
    for cand in "$FWROOT/usr/lib/firmware/$fw" "$FWROOT/lib/firmware/$fw"; do
      if [[ -e "$cand.zst" ]]; then src="$cand.zst"; break; fi
      if [[ -e "$cand" ]]; then src="$cand"; break; fi
    done
    if [[ -z "$src" ]]; then missing+=("$(basename "$m" .ko):$fw"); continue; fi
    mkdir -p "$(dirname "$dst")"
    case "$src" in
      *.zst) zstd -q -d -c "$(readlink -f "$src")" > "$dst" ;;
      *)     cp -L "$src" "$dst" ;;
    esac
    chmod 0644 "$dst"
    found=$((found + 1))
  done < <(modinfo -F firmware "$m")
done
# Licenses for what we redistribute.
if [[ "$found" -gt 0 ]]; then
  mkdir -p "$STAGE/usr/share/doc/tensoros-firmware"
  for p in "${PKGS[@]}"; do
    [[ -f "$FWROOT/usr/share/doc/$p/copyright" ]] && cp "$FWROOT/usr/share/doc/$p/copyright" "$STAGE/usr/share/doc/tensoros-firmware/$p.copyright"
  done
fi
# Some firmware names are only for rare chip revisions and not in linux-firmware
# at all; the driver then works without it or reports it. List, don't fail.
if [[ ${#missing[@]} -gt 0 ]]; then
  warn "${#missing[@]} firmware file(s) requested by modules but not in the packages (driver may still work):"
  printf '    %s\n' "${missing[@]}" | head -20 >&2
fi
log "Done: $STAGE ($(du -sh "$STAGE" | cut -f1)), ${#MODS[@]} modules, $found firmware files"
