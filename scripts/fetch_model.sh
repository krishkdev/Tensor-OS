#!/usr/bin/env bash
# Download a GGUF model into $BUILD_DIR/models and verify its checksum.
# Used for testing and for the "Ready" image (Phase 2.5).
#
# Default: Qwen3 1.7B Q8_0 from Qwen's official repo (Apache 2.0).
#
# Environment overrides:
#   MODEL_REPO    Hugging Face repo   (default Qwen/Qwen3-1.7B-GGUF)
#   MODEL_FILE    file in the repo    (default Qwen3-1.7B-Q8_0.gguf)
#   MODEL_SHA256  expected checksum   (default: the pinned one for the default
#                 file; for other files, taken from the Hugging Face API)

source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

MODEL_REPO="${MODEL_REPO:-Qwen/Qwen3-1.7B-GGUF}"
MODEL_FILE="${MODEL_FILE:-Qwen3-1.7B-Q8_0.gguf}"
if [[ -z "${MODEL_SHA256:-}" && "$MODEL_REPO/$MODEL_FILE" == "Qwen/Qwen3-1.7B-GGUF/Qwen3-1.7B-Q8_0.gguf" ]]; then
  MODEL_SHA256=061b54daade076b5d3362dac252678d17da8c68f07560be70818cace6590cb1a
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
log "Done: $OUT ($(du -h "$OUT" | cut -f1))"
