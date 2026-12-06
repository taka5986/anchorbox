# shellcheck shell=bash
# Shared test setup. Source from tests/*.sh after `set -euo pipefail`.

export NO_COLOR=1

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export AB_ROOT="$ROOT"
# shellcheck source=../lib/anchorbox/common.sh
source "$ROOT/lib/anchorbox/common.sh"
# shellcheck source=../lib/anchorbox/config.sh
source "$ROOT/lib/anchorbox/config.sh"
# shellcheck source=../lib/anchorbox/render.sh
source "$ROOT/lib/anchorbox/render.sh"
# shellcheck source=../lib/anchorbox/lima.sh
source "$ROOT/lib/anchorbox/lima.sh"
# shellcheck source=../lib/anchorbox/gateway.sh
source "$ROOT/lib/anchorbox/gateway.sh"
# shellcheck source=../lib/anchorbox/check.sh
source "$ROOT/lib/anchorbox/check.sh"

export CLI="$ROOT/bin/anchorbox"

ab_test_isolation() {
  local base
  base=$(mktemp -d)
  export HOME="$base/home"
  mkdir -p "$HOME"
  export ANCHORBOX_CONFIG_DIR="$base/cfg"
  export ANCHORBOX_STATE_DIR="$base/state"
  export ANCHORBOX_DATA_DIR="$base/data"
  export ANCHORBOX_ALLOW_NON_DARWIN=1
  export AB_TEST_BASE="$base"
  export ANCHORBOX_FAKE_LIMA_LOG="$base/lima.log"
  : >"$ANCHORBOX_FAKE_LIMA_LOG"
}

assert_eq() {
  if [[ "$1" != "$2" ]]; then
    printf 'assert_eq failed\n  got:      [%s]\n  expected: [%s]\n' "$1" "$2" >&2
    exit 1
  fi
}

assert_contains() {
  local hay="$1" needle="$2"
  if [[ "$hay" != *"$needle"* ]]; then
    printf 'assert_contains failed, missing [%s]\n' "$needle" >&2
    exit 1
  fi
}

assert_not_contains() {
  local hay="$1" needle="$2"
  if [[ "$hay" == *"$needle"* ]]; then
    printf 'assert_not_contains failed, found [%s]\n' "$needle" >&2
    exit 1
  fi
}

assert_ok() {
  if ! "$@"; then
    printf 'expected success: %s\n' "$*" >&2
    exit 1
  fi
}

# Subshell so a library function that calls `exit` does not kill the test.
assert_fail() {
  if ("$@") >/dev/null 2>&1; then
    printf 'expected failure: %s\n' "$*" >&2
    exit 1
  fi
}
