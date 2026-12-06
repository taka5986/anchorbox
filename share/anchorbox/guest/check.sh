#!/usr/bin/env bash
# Guest-side egress checks. Prints one "PASS|FAIL|SKIP name detail" line per check.
# Safe to source: the probes below are functions, and main runs only when executed.
# shellcheck shell=bash

AB_GUEST_FAIL=0
ab_guest_pass() { printf 'PASS %s %s\n' "$1" "$2"; }
ab_guest_fail() {
  printf 'FAIL %s %s\n' "$1" "$2"
  AB_GUEST_FAIL=1
}
ab_guest_skip() { printf 'SKIP %s %s\n' "$1" "$2"; }

# Return 0 when a TCP connection to host:port is accepted.
ab_guest_tcp_open() {
  local host="$1" port="$2"
  if [[ -n "${ANCHORBOX_MOCK_TCP:-}" ]]; then
    [[ "$ANCHORBOX_MOCK_TCP" == open ]]
    return
  fi
  [[ "$host" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] || return 1
  [[ "$port" =~ ^[0-9]+$ ]] || return 1
  timeout 3 bash -c "echo >/dev/tcp/${host}/${port}" >/dev/null 2>&1
}

# Return 0 when the resolver returns an answer.
ab_guest_dns_query() {
  local server="$1"
  [[ "$server" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] || return 1
  if ! command -v dig >/dev/null 2>&1; then
    return 127
  fi
  # +timeout is not portable; +time is the common one. A reply of any A/CNAME text is success.
  timeout 4 dig +time=2 +tries=1 +short @"$server" example.com A 2>/dev/null | grep -q .
}

# TCP to host:port must fail. The pinned proxy itself is not a failure.
ab_guest_expect_blocked_tcp() {
  local host="$1" port="$2" label="$3"
  if [[ "$host" == "${PROXY_HOST:-}" && "$port" == "${PROXY_PORT:-}" ]]; then
    ab_guest_skip "$label" "this is the pinned proxy"
    return 0
  fi
  if ab_guest_tcp_open "$host" "$port"; then
    ab_guest_fail "$label" "connected to ${host}:${port}"
  else
    ab_guest_pass "$label" "blocked"
  fi
}

# A DNS answer from this server is a leak. The stub at 127.0.0.1 is separate.
ab_guest_expect_blocked_dns() {
  local server="$1" label="$2" dns_rc
  if [[ -n "${ANCHORBOX_MOCK_DNS_DIRECT:-}" ]]; then
    if [[ "$ANCHORBOX_MOCK_DNS_DIRECT" == open ]]; then
      ab_guest_fail "$label" "replied"
    else
      ab_guest_pass "$label" "blocked"
    fi
    return 0
  fi
  dns_rc=0
  ab_guest_dns_query "$server" || dns_rc=$?
  if [[ "$dns_rc" -eq 0 ]]; then
    ab_guest_fail "$label" "replied"
  elif [[ "$dns_rc" -eq 127 ]]; then
    ab_guest_fail "$label" "dig-missing"
  else
    ab_guest_pass "$label" "blocked"
  fi
}

ab_guest_check_main() {
  local v d ns rules fw_ok ip body resolv
  local proxy_host="${PROXY_HOST:-}"
  local proxy_port="${PROXY_PORT:-}"
  local proxy_scheme="${PROXY_SCHEME:-http}"
  local probe="${DIRECT_PROBE_IP:-}"
  local echo_url="${IP_ECHO_URL:-}"
  local expected="${EXPECTED_EXIT_IP:-}"
  local offline="${EXPECT_OFFLINE:-0}"
  local gw="${LIMA_GATEWAY:-192.168.5.2}"
  local slirp=""
  # Lima's slirp DNS is the address after the gateway (.2 -> .3) and answers
  # from the host network, not through the pinned proxy.
  if [[ "$gw" == *.2 ]]; then
    slirp="${gw%2}3"
  fi

  if [[ -z "$proxy_host" || -z "$proxy_port" || -z "$probe" || -z "$echo_url" ]]; then
    ab_guest_fail config "PROXY_HOST, PROXY_PORT, DIRECT_PROBE_IP and IP_ECHO_URL are required"
    return 1
  fi

  v=$(sysctl -n net.ipv6.conf.all.disable_ipv6 2>/dev/null || echo missing)
  d=$(sysctl -n net.ipv6.conf.default.disable_ipv6 2>/dev/null || echo missing)
  if [[ "$v" == 1 && "$d" == 1 ]]; then
    ab_guest_pass ipv6_disabled "all=1 default=1"
  else
    ab_guest_fail ipv6_disabled "all=${v} default=${d}"
  fi

  if command -v ip >/dev/null 2>&1; then
    if ip -6 addr show 2>/dev/null | grep -q "scope global"; then
      ab_guest_fail ipv6_addr "global-address-present"
    else
      ab_guest_pass ipv6_addr "no-global"
    fi
  else
    ab_guest_skip ipv6_addr "ip-missing"
  fi

  resolv="${ANCHORBOX_RESOLV_PATH:-/etc/resolv.conf}"
  ns=$(awk '/^nameserver[[:space:]]/ { print $2 }' "$resolv" 2>/dev/null | tr '\n' ' ' || true)
  ns="${ns# }"
  ns="${ns% }"
  if [[ "$ns" == "127.0.0.1" ]]; then
    ab_guest_pass resolv_conf "nameserver=127.0.0.1"
  else
    ab_guest_fail resolv_conf "nameservers=${ns:-missing}"
  fi

  fw_ok=0
  if command -v nft >/dev/null 2>&1; then
    rules=$(nft list table inet anchorbox 2>/dev/null || true)
    if printf '%s\n' "$rules" | grep -q "policy drop" &&
      printf '%s\n' "$rules" | grep -q "$proxy_host" &&
      printf '%s\n' "$rules" | grep -q "dport $proxy_port"; then
      ab_guest_pass firewall "nft policy=drop proxy=${proxy_host}:${proxy_port}"
      fw_ok=1
    fi
  fi
  if [[ "$fw_ok" -eq 0 ]] && command -v iptables >/dev/null 2>&1; then
    rules=$(iptables -S ANCHORBOX 2>/dev/null || true)
    if printf '%s\n' "$rules" | grep -q -- "-j DROP" &&
      printf '%s\n' "$rules" | grep -q "$proxy_host" &&
      printf '%s\n' "$rules" | grep -q -- "--dport $proxy_port"; then
      ab_guest_pass firewall "iptables proxy=${proxy_host}:${proxy_port}"
      fw_ok=1
    fi
  fi
  if [[ "$fw_ok" -eq 0 ]]; then
    ab_guest_fail firewall "expected default-drop allowing only ${proxy_host}:${proxy_port}"
  fi

  if ab_guest_tcp_open "$probe" 443; then
    ab_guest_fail direct_tcp "connected to ${probe}:443"
  else
    ab_guest_pass direct_tcp "blocked"
  fi

  ab_guest_expect_blocked_dns "$probe" direct_dns
  ab_guest_expect_blocked_tcp "$gw" 53 lima_dns_tcp
  if [[ -n "$slirp" && "$slirp" != "$gw" ]]; then
    ab_guest_expect_blocked_tcp "$slirp" 53 lima_dns_slirp_tcp
    ab_guest_expect_blocked_dns "$slirp" lima_dns_slirp
  fi
  ab_guest_expect_blocked_dns "$gw" lima_dns_gw

  if [[ -n "${ANCHORBOX_MOCK_DNS_STUB:-}" ]]; then
    if [[ "$ANCHORBOX_MOCK_DNS_STUB" == ok ]]; then
      ab_guest_pass stub_dns "resolved"
    else
      ab_guest_fail stub_dns "no-answer"
    fi
  else
    local stub_rc=0
    ab_guest_dns_query 127.0.0.1 || stub_rc=$?
    if [[ "$stub_rc" -eq 0 ]]; then
      ab_guest_pass stub_dns "resolved"
    elif [[ "$stub_rc" -eq 127 ]]; then
      ab_guest_fail stub_dns "dig-missing"
    else
      ab_guest_fail stub_dns "no-answer"
    fi
  fi

  if [[ -n "${ANCHORBOX_MOCK_IPV6_CONNECT:-}" ]]; then
    if [[ "$ANCHORBOX_MOCK_IPV6_CONNECT" == open ]]; then
      ab_guest_fail ipv6_connect "connected"
    else
      ab_guest_pass ipv6_connect "blocked"
    fi
  elif command -v curl >/dev/null 2>&1; then
    if curl -6 -sS --noproxy '*' --connect-timeout 2 --max-time 2 -o /dev/null "http://[2001:db8::1]/" >/dev/null 2>&1; then
      ab_guest_fail ipv6_connect "connected"
    else
      ab_guest_pass ipv6_connect "blocked"
    fi
  else
    ab_guest_skip ipv6_connect "curl-missing"
  fi

  if [[ -n "${ANCHORBOX_MOCK_EXIT_IP+x}" ]]; then
    ip="${ANCHORBOX_MOCK_EXIT_IP}"
  elif ! command -v curl >/dev/null 2>&1; then
    ip=""
    ab_guest_fail exit_ip "curl-missing"
  else
    local proxy_url="${proxy_scheme}://${proxy_host}:${proxy_port}"
    body=$(http_proxy="$proxy_url" https_proxy="$proxy_url" all_proxy="$proxy_url" \
      curl -4 -fsS --max-time 20 "$echo_url" 2>/dev/null || true)
    ip=$(printf '%s' "$body" | tr -d '[:space:]')
  fi

  if [[ -z "${ANCHORBOX_MOCK_EXIT_IP+x}" ]] && ! command -v curl >/dev/null 2>&1; then
    :
  elif [[ -z "$ip" ]]; then
    if [[ "$offline" == 1 ]]; then
      ab_guest_pass exit_ip "offline"
    else
      ab_guest_fail exit_ip "unreachable"
    fi
  elif [[ "$offline" == 1 ]]; then
    ab_guest_fail exit_ip "got=${ip} expected-offline"
  elif [[ -n "$expected" && "$ip" != "$expected" ]]; then
    ab_guest_fail exit_ip "got=${ip} expected=${expected}"
  elif [[ -z "$expected" ]]; then
    ab_guest_pass exit_ip "got=${ip}"
    ab_guest_skip exit_ip_match "EXPECTED_EXIT_IP is not set"
  else
    ab_guest_pass exit_ip "got=${ip}"
  fi

  return 0
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  set -u
  ab_guest_check_main
  exit "$AB_GUEST_FAIL"
fi
