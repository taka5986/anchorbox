#!/usr/bin/env bash
set -euo pipefail
# shellcheck source=helpers.sh
source "$(dirname "$0")/helpers.sh"
ab_test_isolation

bin="$AB_TEST_BASE/mihomo"
cfg="$AB_TEST_BASE/mihomo.yaml"
printf '#!/bin/sh\nprintf ok\n' >"$bin"
chmod 755 "$bin"
printf 'mixed-port: 18080\nbind-address: 127.0.0.1\n' >"$cfg"

"$CLI" gateway install default --bin "$bin" --config "$cfg" >/dev/null
dest="$ANCHORBOX_DATA_DIR/gateways/default"
test -x "$dest/bin/mihomo"
test -f "$dest/config/mihomo.yaml"
cmp -s "$bin" "$dest/bin/mihomo"
if [[ "$(stat -c %i "$bin")" == "$(stat -c %i "$dest/bin/mihomo")" ]]; then
  printf 'gateway binary was not copied\n' >&2
  exit 1
fi
plist=$(cat "$dest/launchd.plist")
assert_contains "$plist" "<key>KeepAlive</key>"
assert_contains "$plist" "<true/>"
assert_contains "$plist" "dev.anchorbox.gateway.default"
assert_contains "$plist" "$dest/bin/mihomo"
assert_contains "$plist" "$dest/config/mihomo.yaml"
assert_contains "$plist" "Library/Logs/anchorbox"
assert_not_contains "$plist" "$bin"
python3 - "$dest/launchd.plist" <<'PY'
import plistlib, sys
with open(sys.argv[1], "rb") as fh:
    data = plistlib.load(fh)
assert data["Label"] == "dev.anchorbox.gateway.default"
assert data["KeepAlive"] is True
assert data["RunAtLoad"] is True
assert data["ThrottleInterval"] == 5
assert data["ProgramArguments"][0].endswith("/bin/mihomo")
assert "-f" in data["ProgramArguments"]
PY

# External-volume data dir is refused.
save="$ANCHORBOX_DATA_DIR"
export ANCHORBOX_DATA_DIR="/Volumes/External/anchorbox"
assert_fail "$CLI" gateway install other --bin "$bin" --config "$cfg"
export ANCHORBOX_DATA_DIR="$save"

mkdir -p "$HOME/Library/Logs/anchorbox"
printf 'gateway line\n' >"$HOME/Library/Logs/anchorbox/default.out.log"
logs=$("$CLI" gateway logs default)
assert_contains "$logs" "gateway line"

"$CLI" gateway status default >/dev/null
err=$("$CLI" gateway install nomb --bin 2>&1 >/dev/null || true)
assert_contains "$err" "--bin needs a path"
rm -f "$dest/bin/mihomo"
err=$("$CLI" gateway start default 2>&1 >/dev/null || true)
assert_contains "$err" "gateway binary missing"
"$CLI" gateway uninstall default --yes >/dev/null
test ! -d "$dest"

printf 'ok gateway\n'
