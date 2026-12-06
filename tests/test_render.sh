#!/usr/bin/env bash
set -euo pipefail
# shellcheck source=helpers.sh
source "$(dirname "$0")/helpers.sh"
ab_test_isolation

# GitHub-hosted runners block unprivileged user namespaces. sudo --net does not
# need them, and nft -c never installs the ruleset.
check_nft() {
  local file="$1"
  if unshare --user --map-root-user --net nft -c -f "$file" 2>/dev/null; then
    return 0
  fi
  if sudo -n unshare --net nft -c -f "$file"; then
    return 0
  fi
  if sudo -n nft -c -f "$file"; then
    return 0
  fi
  printf 'nft syntax check failed for %s (unshare and sudo nft -c)\n' "$file" >&2
  return 1
}

"$CLI" init dev >/dev/null
printf '\nHOST_DEV_DIR=%s\nHOST_DEV_WRITABLE=true\nROSETTA=true\nEXPECTED_EXIT_IP=203.0.113.10\n' \
  "$HOME/src" >>"$(ab_profile_file dev)"
mkdir -p "$HOME/src"

dir=$("$CLI" render dev)
yaml="$dir/lima.yaml"
test -f "$yaml"
test -f "$dir/egress.env"
test -f "$dir/iptables-apply.sh"
test -f "$dir/nftables.conf"
body=$(cat "$yaml")
assert_contains "$body" 'vmType: "vz"'
assert_contains "$body" 'propagateProxyEnv: false'
assert_contains "$body" 'hostLoopback: true'
assert_contains "$body" 'ipv6: false'
assert_contains "$body" 'mountType: "virtiofs"'
assert_contains "$body" "location: \"$HOME/src\""
assert_contains "$body" 'writable: true'
assert_contains "$body" 'enabled: true'
assert_contains "$body" 'mountPoint: "/work"'
assert_contains "$body" '-j DROP'
assert_contains "$body" '192.168.5.2'
assert_contains "$body" 'hostResolver:'
assert_contains "$body" 'enabled: false'
assert_contains "$body" 'WantedBy=network-pre.target'
assert_contains "$body" 'UseDNS=false'
assert_contains "$(cat "$dir/nftables.conf")" 'policy drop'
assert_contains "$body" 'http://192.168.5.2:18080'
assert_not_contains "$body" '{{'
assert_not_contains "$(cat "$dir/nftables.conf")" 'dport 53'
assert_not_contains "$(cat "$dir/iptables-apply.sh")" 'ESTABLISHED,RELATED'
assert_not_contains "$(cat "$dir/iptables-apply.sh")" 'exit 0'
assert_contains "$(cat "$dir/iptables-apply.sh")" 'taking non-loopback interfaces down'
case "$(cat "$dir/nftables.conf")" in
  *"meta nfproto ipv6 drop"*"ct state established accept"*) ;;
  *) printf 'ipv6 drop must precede established\n' >&2; exit 1 ;;
esac
sh -n "$dir/iptables-apply.sh"
shellcheck -s sh "$dir/iptables-apply.sh"
check_nft "$dir/nftables.conf"

# No host mount, explicit mode: empty mounts and no TCP redirect.
cat >"$(ab_profile_file plain)" <<'EOF'
EGRESS_MODE=explicit
EOF
# profile name must exist as a file named plain.env via init
"$CLI" init plain --force >/dev/null
printf 'EGRESS_MODE=explicit\n' >"$(ab_profile_file plain)"
plain=$("$CLI" render plain --yaml)
assert_contains "$plain" 'mounts: []'
assert_not_contains "$plain" 'virtiofs'
nft=$("$CLI" render plain --nft)
assert_contains "$nft" 'policy drop'
assert_not_contains "$nft" 'redirect to'

printf 'EGRESS_MODE=transparent\nPROXY_SCHEME=socks5\n' >"$(ab_profile_file plain)"
trans=$("$CLI" render plain --nft)
assert_contains "$trans" 'redirect to :12345'
printf '%s\n' "$trans" >"$dir/transparent.nft"
check_nft "$dir/transparent.nft"

boot=$("$CLI" render plain --iptables)
assert_contains "$boot" 'PROXY_SCHEME=socks5'
assert_contains "$boot" 'ANCHORBOX'
sh -n <(printf '%s\n' "$boot")

printf 'ok render\n'
