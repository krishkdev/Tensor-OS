#!/bin/bash
set -eu
bench="$(dirname "$0")/../rootfs_overlay/usr/lib/tensoros/tensor-bench"
# Exercise only argument parsing. Stop before any mounts or service operations.
fixture=$(mktemp)
trap 'rm -f "$fixture"' EXIT
sed -e '/^\. .*tensor-svc/d' -e '/^die()/,$d' "$bench" > "$fixture"
echo 'echo "$REQUESTS $REPS $ENVIRONMENT"' >> "$fixture"
for bad in '--requests' '--requests 0' '--reps -1' '--reps 2x' '--requests 00'; do
  rc=0
  sh "$fixture" $bad 2>/dev/null || rc=$?
  test "$rc" = 2
done
test "$(TENSOR_BENCH_ENV=vm sh "$fixture" --requests 3 --reps 4)" = "3 4 vm"
test "$(TENSOR_BENCH_ENV=physical sh "$fixture" --quick)" = "2 1 physical"
