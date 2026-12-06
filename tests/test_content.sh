#!/usr/bin/env bash
# Keep the tree generic: no product names and no committed profiles or keys.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"

banned_a=claud
banned_b=e
banned_c=anthro
banned_d=pic
if grep -R -I -n -i -e "${banned_a}${banned_b}" -e "${banned_c}${banned_d}" \
  --exclude-dir=.git --exclude=test_content.sh .; then
  printf 'found a forbidden product name\n' >&2
  exit 1
fi

found=$(find . -path './.git' -prune -o -type f -name '*.env' -print)
if [[ -n "$found" ]]; then
  printf 'a real profile was committed\n%s\n' "$found" >&2
  exit 1
fi

printf 'ok content\n'
