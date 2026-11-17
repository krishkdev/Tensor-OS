#!/usr/bin/env bash
# Download a GGUF model into $BUILD_DIR/models and verify its checksum.
# Used for testing and for the "Ready" image (Phase 4).
#
# Models with pinned checksums, both from Qwen's official repos (Apache 2.0):
#   Qwen3 8B Q4_K_M  (5.0 GB)  the default model on real drives: a realistic
#                              assistant that fits an 8 GB GPU with an 8K context
#   Qwen3 1.7B Q8_0  (1.8 GB)  the QEMU self-test model (runs on a VM's CPU) and a
#                              quick-test model on real drives
#
#   scripts/fetch_model.sh            fetch both
#   MODEL_FILE=<file> scripts/fetch_model.sh   just that one
#
# Environment overrides:
#   MODEL_REPO    Hugging Face repo   (default: Qwen/<model>-GGUF for the pinned files)
#   MODEL_FILE    file in the repo    (default: both pinned files)
#   MODEL_SHA256  expected checksum   (default: pinned for the files below; for
#                 other files, taken from the Hugging Face API)

source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

declare -A PINNED=(
  [Qwen/Qwen3-1.7B-GGUF/Qwen3-1.7B-Q8_0.gguf]=061b54daade076b5d3362dac252678d17da8c68f07560be70818cace6590cb1a
  [Qwen/Qwen3-8B-GGUF/Qwen3-8B-Q4_K_M.gguf]=d98cdcbd03e17ce47681435b5150e34c1417f50b5c0019dd560e4882c5745785
)
if [[ -z "${MODEL_FILE:-}" ]]; then
  MODEL_FILE=Qwen3-1.7B-Q8_0.gguf bash "${BASH_SOURCE[0]}" || exit 1
  MODEL_FILE=Qwen3-8B-Q4_K_M.gguf bash "${BASH_SOURCE[0]}" || exit 1
  exit 0
fi
MODEL_REPO="${MODEL_REPO:-Qwen/${MODEL_FILE%-*}-GGUF}"
if [[ -z "${MODEL_SHA256:-}" ]]; then
  MODEL_SHA256="${PINNED[$MODEL_REPO/$MODEL_FILE]:-}"
fi
if [[ -z "${MODEL_SHA256:-}" ]]; then
  log "Looking up checksum for $MODEL_REPO/$MODEL_FILE"
  MODEL_SHA256=$(curl -fsS "https://huggingface.co/api/models/$MODEL_REPO/tree/main" | python3 -I -c '
import json, sys
name = sys.argv[1]
for f in json.load(sys.stdin):
    if f["path"] == name:
        print(f.get("lfs", {}).get("oid", ""))' "$MODEL_FILE")
  [[ "$MODEL_SHA256" =~ ^[0-9a-f]{64}$ ]] || die "No checksum found for $MODEL_FILE in $MODEL_REPO"
fi

DIR="$BUILD_DIR/models"
OUT="$DIR/$MODEL_FILE"
mkdir -p "$DIR"

if [[ ! -f "$OUT" ]]; then
  log "Downloading $MODEL_REPO/$MODEL_FILE"
  curl -fL --retry 3 -C - -o "$OUT.part" "https://huggingface.co/$MODEL_REPO/resolve/main/$MODEL_FILE"
  mv "$OUT.part" "$OUT"
fi
log "Verifying checksum"
echo "$MODEL_SHA256  $OUT" | sha256sum -c --quiet - || die "Checksum mismatch for $OUT (delete it to re-download)"
# The model's license travels with it (06_build_usb.sh puts it next to the model).
LIC="${OUT%.gguf}.LICENSE.txt"
if [[ ! -s "$LIC" ]]; then
  curl -fsSL --retry 3 -o "$LIC.part" "https://huggingface.co/$MODEL_REPO/resolve/main/LICENSE" && mv "$LIC.part" "$LIC" \
    || { rm -f "$LIC.part"; warn "No LICENSE file in $MODEL_REPO: check the model's license before distributing it"; }
fi
log "Done: $OUT ($(du -h "$OUT" | cut -f1))${LIC:+, license: $(head -c 60 "$LIC" 2>/dev/null | tr -s ' \n' ' ')}"
