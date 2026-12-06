#!/usr/bin/env bash
set -euo pipefail
# shellcheck source=helpers.sh
source "$(dirname "$0")/helpers.sh"
ab_test_isolation

export PATH="$ROOT/tests/fixtures:$PATH"
assert_eq "$("$CLI" version)" "anchorbox 0.1.0"
"$CLI" help >/dev/null
assert_fail "$CLI" nosuch

"$CLI" init dev >/dev/null
assert_eq "$("$CLI" profiles)" "dev"
show=$("$CLI" show dev)
assert_contains "$show" $'VM_TYPE=vz\n'

# Dry-run does not invoke limactl.
: >"$ANCHORBOX_FAKE_LIMA_LOG"
"$CLI" --dry-run create dev >/dev/null
assert_eq "$(wc -c <"$ANCHORBOX_FAKE_LIMA_LOG" | tr -d ' ')" "0"
test -f "$ANCHORBOX_STATE_DIR/profiles/dev/lima.yaml"

: >"$ANCHORBOX_FAKE_LIMA_LOG"
"$CLI" create dev >/dev/null
log=$(cat "$ANCHORBOX_FAKE_LIMA_LOG")
assert_contains "$log" "disk create anchorbox-dev-data --size 100GiB"
assert_contains "$log" "create --name=anchorbox-dev"
assert_contains "$log" "start anchorbox-dev"

assert_fail "$CLI" destroy dev
ANCHORBOX_FAKE_LIMA_INSTANCES=anchorbox-dev "$CLI" destroy dev --yes >/dev/null
assert_contains "$(cat "$ANCHORBOX_FAKE_LIMA_LOG")" "delete --force anchorbox-dev"
assert_not_contains "$(tail -n 5 "$ANCHORBOX_FAKE_LIMA_LOG")" "disk delete"

# A second create reuses the data disk and refuses a duplicate instance.
: >"$ANCHORBOX_FAKE_LIMA_LOG"
ANCHORBOX_FAKE_LIMA_DISKS="anchorbox-dev-data" "$CLI" create dev >/dev/null
disklog=$(cat "$ANCHORBOX_FAKE_LIMA_LOG")
assert_not_contains "$disklog" "disk create"
assert_contains "$disklog" "create --name=anchorbox-dev"
err=$(ANCHORBOX_FAKE_LIMA_INSTANCES=anchorbox-dev "$CLI" create dev 2>&1 >/dev/null || true)
assert_contains "$err" "instance anchorbox-dev already exists"

# Destroy of a missing instance keeps the data disk and does not fail.
: >"$ANCHORBOX_FAKE_LIMA_LOG"
"$CLI" destroy dev --yes >/dev/null
assert_not_contains "$(cat "$ANCHORBOX_FAKE_LIMA_LOG")" "delete --force"

# This environment is not a Mac. doctor fails closed on the OS check.
assert_fail "$CLI" doctor
env ANCHORBOX_UNAME=Darwin ANCHORBOX_UNAME_M=arm64 "$CLI" doctor >/dev/null

"$CLI" --dry-run enter dev -- true >/dev/null
"$CLI" --dry-run check dev >/dev/null

printf 'ok cli\n'
