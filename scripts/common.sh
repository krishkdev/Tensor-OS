#!/usr/bin/env bash
# Shared settings for TensorOS build scripts. Source this; don't run it.

set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="${BUILD_DIR:-$HOME/tensoros-build}"
JOBS="${JOBS:-$(nproc)}"

log()  { printf '\033[1;36m[tensoros]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[tensoros] WARN:\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31m[tensoros] ERROR:\033[0m %s\n' "$*" >&2; exit 1; }

# Builds must run inside Linux (WSL), on a case-sensitive Linux filesystem.
[[ "$(uname -s)" == "Linux" ]] || die "Run this inside WSL/Linux, not from Windows."
case "$BUILD_DIR" in
  /mnt/*) die "BUILD_DIR=$BUILD_DIR is on a Windows drive. Use a WSL ext4 path such as ~/tensoros-build." ;;
esac

mkdir -p "$BUILD_DIR"

# pkg_lock <image.squashfs> <out>: the exact package versions inside an image
# ("name=version", sorted), to record what a build contained and rebuild it
# against the same versions (e.g. from snapshot.debian.org / snapshot.ubuntu.com).
pkg_lock() {
  unsquashfs -cat "$1" var/lib/dpkg/status 2>/dev/null | awk '
    /^Package: / { p = $2 } /^Version: / { v = $2 } /^Status: / { s = $0 }
    /^$/ { if (s ~ / installed$/) print p "=" v; p = v = s = "" }
    END  { if (s ~ / installed$/) print p "=" v }' | LC_ALL=C sort > "$2"
  [[ -s "$2" ]]
}
