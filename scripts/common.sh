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
