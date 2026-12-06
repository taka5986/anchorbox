# shellcheck shell=bash
# Host side of `anchorbox check`. The guest script prints PASS/FAIL/SKIP lines.

ab_summarize_checks() {
  local line status rest fail=0
  while IFS= read -r line || [[ -n "$line" ]]; do
    [[ -z "$line" ]] && continue
    case "$line" in
      PASS\ * | FAIL\ * | SKIP\ *) ;;
      *)
        printf '%s\n' "$line" >&2
        continue
        ;;
    esac
    status="${line%% *}"
    rest="${line#* }"
    case "$status" in
      PASS) ab_ok "$rest" ;;
      FAIL)
        ab_err "$rest"
        fail=1
        ;;
      SKIP) ab_warn "$rest" ;;
    esac
  done
  return "$fail"
}

# Match a line prefix without a pipe. The CLI runs under pipefail, and grep -q
# closes the pipe early enough to turn a real match into SIGPIPE.
ab_check_line_prefix() {
  local text="$1" prefix="$2" line
  while IFS= read -r line || [[ -n "$line" ]]; do
    case "$line" in
      "$prefix"*) return 0 ;;
    esac
  done <<<"$text"
  return 1
}

ab_check_has_leak() {
  local text="$1" line
  while IFS= read -r line || [[ -n "$line" ]]; do
    case "$line" in
      "FAIL direct_tcp"* | "FAIL direct_dns"* | "FAIL lima_dns"* | "FAIL ipv6_"* | "FAIL firewall"*)
        return 0
        ;;
    esac
  done <<<"$text"
  return 1
}

# Print one conclusion from a check transcript. Exit 0 when the posture is understood.
ab_check_conclusion() {
  local text="$1"
  if ab_check_has_leak "$text"; then
    printf 'RESULT leak: the guest can still reach something other than the pinned proxy, or IPv6 is up\n'
    return 1
  fi
  if ab_check_line_prefix "$text" "FAIL exit_ip got=" && [[ "$text" == *"expected-offline"* ]]; then
    printf 'RESULT not-offline: the exit still answered\n'
    return 1
  fi
  if ab_check_line_prefix "$text" "PASS exit_ip offline" &&
    ab_check_line_prefix "$text" "PASS direct_tcp"; then
    printf 'RESULT fail-closed: direct egress is blocked and the pinned exit did not answer\n'
    return 0
  fi
  if ab_check_line_prefix "$text" "PASS exit_ip got=" &&
    ab_check_line_prefix "$text" "PASS direct_tcp"; then
    printf 'RESULT pinned: exit check succeeded and direct egress is blocked\n'
    return 0
  fi
  if ab_check_line_prefix "$text" "FAIL exit_ip" &&
    ab_check_line_prefix "$text" "PASS direct_tcp"; then
    printf 'RESULT fail-closed: direct egress is blocked and the pinned exit did not answer\n'
    return 0
  fi
  printf 'RESULT incomplete: see the lines above\n'
  return 1
}

ab_cmd_check() {
  local profile="" offline=0 text guest_rc=0 host_line fail=0
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --expect-offline) offline=1 ;;
      -*) ab_die "unknown flag $1" ;;
      *)
        [[ -z "$profile" ]] || ab_die "unexpected argument $1"
        profile="$1"
        ;;
    esac
    shift
  done
  [[ -n "$profile" ]] || ab_die "usage: anchorbox check <profile> [--expect-offline]"
  ab_require_darwin_host
  ab_load_profile "$profile"
  ab_require_limactl
  if ab_tcp_open "$(ab_cfg HOST_PROXY_ADDR)" "$(ab_cfg PROXY_PORT)"; then
    if [[ "$offline" == 1 ]]; then
      host_line="FAIL host_proxy $(ab_cfg HOST_PROXY_ADDR):$(ab_cfg PROXY_PORT) still reachable"
    else
      host_line="PASS host_proxy $(ab_cfg HOST_PROXY_ADDR):$(ab_cfg PROXY_PORT)"
    fi
  else
    if [[ "$offline" == 1 ]]; then
      host_line="PASS host_proxy $(ab_cfg HOST_PROXY_ADDR):$(ab_cfg PROXY_PORT) down"
    else
      host_line="FAIL host_proxy $(ab_cfg HOST_PROXY_ADDR):$(ab_cfg PROXY_PORT) unreachable"
    fi
  fi
  text="$host_line"
  if [[ "${AB_DRY_RUN:-0}" == 1 ]]; then
    ab_limactl shell "$(ab_cfg INSTANCE_NAME)" -- sudo env ANCHORBOX_I_AM_THE_GUEST=1 \
      /usr/local/lib/anchorbox/check.sh
    printf '%s\n' "$text"
    return 0
  fi
  local guest
  guest=$(ab_limactl shell "$(ab_cfg INSTANCE_NAME)" -- sudo env \
    ANCHORBOX_I_AM_THE_GUEST=1 \
    "PROXY_HOST=$(ab_cfg PROXY_HOST)" \
    "PROXY_PORT=$(ab_cfg PROXY_PORT)" \
    "PROXY_SCHEME=$(ab_cfg PROXY_SCHEME)" \
    "DIRECT_PROBE_IP=$(ab_cfg DIRECT_PROBE_IP)" \
    "IP_ECHO_URL=$(ab_cfg IP_ECHO_URL)" \
    "EXPECTED_EXIT_IP=$(ab_cfg EXPECTED_EXIT_IP)" \
    "LIMA_GATEWAY=$(ab_cfg LIMA_GATEWAY)" \
    "EXPECT_OFFLINE=$offline" \
    /usr/local/lib/anchorbox/check.sh) || guest_rc=$?
  if [[ "$guest_rc" -ne 0 && -z "$guest" ]]; then
    text="${text}"$'\n'"FAIL guest_shell limactl exited $guest_rc"
  else
    text="${text}"$'\n'"${guest}"
  fi
  printf '%s\n' "$text" | ab_summarize_checks || fail=1
  if ! ab_check_conclusion "$text" >&2; then
    fail=1
  fi
  return "$fail"
}

ab_cmd_doctor() {
  local fail=0 os arch raw ver
  os="$(ab_uname)"
  arch="${ANCHORBOX_UNAME_M:-$(uname -m)}"
  if [[ "$os" == Darwin ]]; then
    ab_ok "os Darwin"
  else
    ab_err "os $os (anchorbox creates the VM on macOS)"
    fail=1
  fi
  case "$arch" in
    arm64 | aarch64)
      ab_ok "arch $arch"
      ;;
    *)
      ab_err "arch $arch (vmType vz is for Apple Silicon)"
      fail=1
      ;;
  esac
  if ab_have limactl; then
    raw=$(limactl --version 2>&1 || limactl version 2>&1 || true)
    ver=$(ab_extract_version "$raw")
    if [[ -z "$ver" ]]; then
      ab_err "limactl version unparsed: $raw"
      fail=1
    elif [[ "$(ab_version_cmp "$ver" "2.3.0")" == "-1" ]]; then
      ab_err "limactl $ver is older than 2.3.0"
      fail=1
    else
      ab_ok "limactl $ver"
    fi
  else
    ab_err "limactl not installed"
    fail=1
  fi
  mkdir -p "$(ab_config_dir)" "$(ab_data_dir)" "$(ab_state_dir)" || true
  if [[ -w "$(ab_config_dir)" && -w "$(ab_data_dir)" ]]; then
    ab_ok "config $(ab_config_dir)"
    ab_ok "gateway data $(ab_data_dir) (kept off external disks so launchd can exec it)"
  else
    ab_err "config or data directory is not writable"
    fail=1
  fi
  return "$fail"
}
