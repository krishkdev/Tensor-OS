#!/usr/bin/env bash
# Build the hardware compatibility list from TensorOS hardware reports.
#
# Every TensorOS boot writes a report to the USB stick:
#   TENSOR_DATA/.tensoros/hardware/<vendor_model>.txt
# (no serial numbers or MAC addresses). Collect the ones people send in into
# docs/hardware-reports/ (any file name ending in .txt), then run:
#
#   bash scripts/hwcompat.sh            -> docs/hardware-compatibility.md
#
# Runs anywhere with bash + awk (WSL, Git Bash, Linux, macOS); no build needed.
# Reports from virtual machines (QEMU, VirtualBox) are skipped.

set -euo pipefail
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
IN="${1:-$REPO_DIR/docs/hardware-reports}"
OUT="${2:-$REPO_DIR/docs/hardware-compatibility.md}"

[[ -d "$IN" ]] || { echo "No $IN directory: put hardware reports (*.txt) there first." >&2; exit 1; }

field() {  # field <file> <label>: value after "label :" in the report header
  awk -v l="$2" -F' *: *' '$1 == l { sub(/^[^:]*: */, ""); print; exit }' "$1" | tr -d '\r' | sed 's/|/\//g'
}
md() { printf '%s' "$1" | sed 's/|/\//g'; }

rows=0
{
  echo "# TensorOS hardware compatibility"
  echo
  echo "Built by \`scripts/hwcompat.sh\` from the hardware reports in \`docs/hardware-reports/\`"
  echo "(one per machine model, written by TensorOS on every boot). \"Not used\" lists devices"
  echo "TensorOS found but can't use yet. Regenerate after adding reports; don't edit by hand."
  echo
  echo "| Machine | TensorOS | CPU | GPU (NVIDIA) | AMD/Intel GPU | Network | Secure Boot | Not used |"
  echo "|---|---|---|---|---|---|---|---|"
  for f in "$IN"/*.txt; do
    [[ -f "$f" ]] || continue
    head -1 "$f" | grep -q '^TensorOS hardware report' || { echo "skipping $f (not a TensorOS hardware report)" >&2; continue; }
    machine=$(field "$f" machine)
    case "$machine" in *QEMU*|*VirtualBox*|*innotek*|*"Standard PC"*) echo "skipping $f (virtual machine)" >&2; continue ;; esac
    version=$(field "$f" TensorOS | sed 's| */ *kernel.*||; s/^TensorOS //')
    cpu=$(field "$f" CPU)
    gpu=$(field "$f" GPU)
    vk=$(field "$f" "Vulkan GPU")
    # Network: interface and driver only; the reporter's IP address stays private.
    net=$(field "$f" network | sed -E 's/ ?[0-9]{1,3}(\.[0-9]{1,3}){3}(\/[0-9]+)?//g')
    sb=$(field "$f" "secure boot" | cut -d';' -f1)
    notused=$(awk '/^== Not usable by TensorOS yet/ {on=1; next} /^== / {on=0} on && NF && $0 != "(nothing)"' "$f" \
              | tr -d '\r' | sed 's/|/\//g' | paste -sd ';' - | sed 's/;/; /g')
    printf '| %s | %s | %s | %s | %s | %s | %s | %s |\n' \
      "$(md "${machine:-?}")" "$(md "${version:-?}")" "$(md "${cpu:-?}")" "$(md "${gpu:-?}")" \
      "$(md "${vk:--}")" "$(md "${net:-?}")" "$(md "${sb:-?}")" "$(md "${notused:--}")"
    rows=$((rows + 1))
  done
  echo
  echo "$rows machine(s)."
} > "$OUT.tmp"
mv "$OUT.tmp" "$OUT"
echo "Wrote $OUT ($rows machine(s))"
