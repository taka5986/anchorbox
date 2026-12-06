#!/usr/bin/env bash
# Run the host-side test suite. Optional: also run it under bash 3.2 when present.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
fail=0

run_shell() {
  local shbin="$1" label="$2" t
  for t in tests/test_*.sh; do
    printf '== %s %s\n' "$label" "$t"
    if ! "$shbin" "$t"; then
      printf 'FAILED %s %s\n' "$label" "$t" >&2
      fail=1
    fi
  done
}

run_shell bash "bash"
if [[ -x /tmp/bash32/bash-3.2.57/bash ]]; then
  run_shell /tmp/bash32/bash-3.2.57/bash "bash-3.2"
fi

printf '== python\n'
if ! python3 -m unittest tests/test_dns_forwarder.py tests/test_embed.py; then
  fail=1
fi

exit "$fail"
