#!/usr/bin/env bash
set -euo pipefail
# shellcheck source=helpers.sh
source "$(dirname "$0")/helpers.sh"
ab_test_isolation

guest="$ROOT/share/anchorbox/guest/check.sh"
# shellcheck source=../share/anchorbox/guest/check.sh
source "$guest"

python3 -c '
import socket, sys
s = socket.socket()
s.bind(("127.0.0.1", 0))
sys.stdout.write("%d\n" % s.getsockname()[1])
sys.stdout.flush()
s.listen(1)
s.settimeout(5)
try:
    s.accept()
except Exception:
    pass
' >"$AB_TEST_BASE/port" &
listener=$!
for _ in 1 2 3 4 5 6 7 8 9 10; do
  [[ -s "$AB_TEST_BASE/port" ]] && break
  sleep 0.05
done
port=$(cat "$AB_TEST_BASE/port")
unset ANCHORBOX_MOCK_TCP
assert_ok ab_guest_tcp_open 127.0.0.1 "$port"
assert_fail ab_guest_tcp_open 127.0.0.1 1
wait "$listener" || true

fakes="$AB_TEST_BASE/bin"
mkdir -p "$fakes"
cat >"$fakes/sysctl" <<'EOF'
#!/bin/sh
case "$2" in
  net.ipv6.conf.all.disable_ipv6 | net.ipv6.conf.default.disable_ipv6) printf '1\n' ;;
  *) printf '0\n' ;;
esac
EOF
cat >"$fakes/ip" <<'EOF'
#!/bin/sh
exit 0
EOF
cat >"$fakes/nft" <<'EOF'
#!/bin/sh
printf '%s\n' 'chain output { type filter hook output priority 0; policy drop; ip daddr 192.168.5.2 tcp dport 18080 accept }'
EOF
cat >"$fakes/sysctl-v6" <<'EOF'
#!/bin/sh
printf '0\n'
EOF
chmod 755 "$fakes/sysctl" "$fakes/ip" "$fakes/nft" "$fakes/sysctl-v6"
printf 'nameserver 127.0.0.1\n' >"$AB_TEST_BASE/resolv.conf"

run_check() {
  env PATH="$1:$PATH" \
    PROXY_HOST=192.168.5.2 \
    PROXY_PORT=18080 \
    PROXY_SCHEME=http \
    DIRECT_PROBE_IP=1.1.1.1 \
    IP_ECHO_URL=https://api.ipify.org \
    EXPECTED_EXIT_IP="${2:-203.0.113.10}" \
    EXPECT_OFFLINE="${3:-0}" \
    ANCHORBOX_MOCK_TCP="${4:-closed}" \
    ANCHORBOX_MOCK_DNS_DIRECT="${5:-closed}" \
    ANCHORBOX_MOCK_DNS_STUB="${6:-ok}" \
    ANCHORBOX_MOCK_IPV6_CONNECT="${7:-closed}" \
    ANCHORBOX_MOCK_EXIT_IP="${8-203.0.113.10}" \
    ANCHORBOX_RESOLV_PATH="$AB_TEST_BASE/resolv.conf" \
    bash "$guest"
}

out=$(run_check "$fakes")
assert_contains "$out" "PASS ipv6_disabled all=1 default=1"
assert_contains "$out" "PASS direct_tcp blocked"
assert_contains "$out" "PASS direct_dns blocked"
assert_contains "$out" "PASS stub_dns resolved"
assert_contains "$out" "PASS exit_ip got=203.0.113.10"
assert_contains "$out" "PASS firewall nft"
assert_ok ab_check_conclusion "$out"

leak=$(run_check "$fakes" 203.0.113.10 0 open closed ok closed 203.0.113.10 || true)
assert_contains "$leak" "FAIL direct_tcp"
assert_fail ab_check_conclusion "$leak"

offline=$(run_check "$fakes" 203.0.113.10 1 closed closed ok closed "")
assert_contains "$offline" "PASS exit_ip offline"
assert_contains "$offline" "PASS direct_tcp blocked"
assert_ok ab_check_conclusion "$offline"

still=$(run_check "$fakes" 203.0.113.10 1 closed closed ok closed 203.0.113.10 || true)
assert_contains "$still" "FAIL exit_ip got=203.0.113.10 expected-offline"
assert_fail ab_check_conclusion "$still"

v6fakes="$AB_TEST_BASE/bin6"
mkdir -p "$v6fakes"
cp "$fakes/ip" "$fakes/nft" "$v6fakes/"
cp "$fakes/sysctl-v6" "$v6fakes/sysctl"
chmod 755 "$v6fakes/sysctl"
v6=$(run_check "$v6fakes" || true)
assert_contains "$v6" "FAIL ipv6_disabled"
assert_fail ab_check_conclusion "$v6"

sample=$(printf '%s\n' "FAIL exit_ip unreachable" "PASS direct_tcp blocked" "PASS firewall nft")
assert_ok ab_check_conclusion "$sample"
sample=$(printf '%s\n' "FAIL firewall missing" "PASS direct_tcp blocked")
assert_fail ab_check_conclusion "$sample"
sample=$(printf '%s\n' "FAIL lima_dns_slirp replied" "PASS direct_tcp blocked" "PASS exit_ip got=203.0.113.10")
assert_fail ab_check_conclusion "$sample"
assert_contains "$out" "PASS lima_dns_slirp blocked"

printf 'ok check\n'
