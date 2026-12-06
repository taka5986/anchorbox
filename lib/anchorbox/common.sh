# shellcheck shell=bash
# Shared helpers for the anchorbox CLI.
# Must stay compatible with bash 3.2 (the /bin/bash shipped with macOS):
# no associative arrays, no ${var,,}, no mapfile, no namerefs.

# Referenced by bin/anchorbox. Exported so a standalone shellcheck of this file
# treats it as intentionally shared.
export AB_VERSION="0.1.0"

# Repository root: lib/anchorbox/common.sh lives two levels down.
if [[ -z "${AB_ROOT:-}" ]]; then
  _ab_common_dir=$(dirname "${BASH_SOURCE[0]}")
  AB_ROOT=$(cd "$_ab_common_dir/../.." && pwd)
  unset _ab_common_dir
fi

ab_share_dir() { printf '%s/share/anchorbox\n' "$AB_ROOT"; }

if [[ -t 2 && -z "${NO_COLOR:-}" ]]; then
  AB_C_RED=$'\033[31m' AB_C_GREEN=$'\033[32m' AB_C_YELLOW=$'\033[33m'
  AB_C_BOLD=$'\033[1m' AB_C_RESET=$'\033[0m'
else
  AB_C_RED="" AB_C_GREEN="" AB_C_YELLOW="" AB_C_BOLD="" AB_C_RESET=""
fi

ab_info() { printf '%s==>%s %s\n' "$AB_C_BOLD" "$AB_C_RESET" "$*" >&2; }
ab_warn() { printf '%swarning:%s %s\n' "$AB_C_YELLOW" "$AB_C_RESET" "$*" >&2; }
ab_err() { printf '%serror:%s %s\n' "$AB_C_RED" "$AB_C_RESET" "$*" >&2; }
ab_die() {
  ab_err "$*"
  exit 1
}
ab_ok() { printf '%sok:%s %s\n' "$AB_C_GREEN" "$AB_C_RESET" "$*" >&2; }

# Run an external command, or only print it when AB_DRY_RUN=1.
ab_run() {
  if [[ "${AB_DRY_RUN:-0}" == 1 ]]; then
    printf '[dry-run]' >&2
    printf ' %q' "$@" >&2
    printf '\n' >&2
    return 0
  fi
  "$@"
}

ab_uname() { printf '%s\n' "${ANCHORBOX_UNAME:-$(uname -s)}"; }
ab_is_darwin() { [[ "$(ab_uname)" == Darwin ]]; }

ab_have() { command -v "$1" >/dev/null 2>&1; }

# Expand a leading "~" or "~/" to $HOME. Nothing else is expanded.
ab_expand_home() {
  local p="$1" tilde
  tilde='~'
  case "$p" in
    "$tilde") p="$HOME" ;;
    "$tilde"/*) p="$HOME/${p#"$tilde"/}" ;;
  esac
  printf '%s\n' "$p"
}

# Resolve symlinks without relying on GNU readlink -f.
ab_realpath() {
  local target="$1" dir base
  while [[ -L "$target" ]]; do
    dir=$(cd -P "$(dirname "$target")" && pwd)
    target=$(readlink "$target")
    [[ "$target" == /* ]] || target="$dir/$target"
  done
  dir=$(cd -P "$(dirname "$target")" && pwd)
  base=$(basename "$target")
  printf '%s/%s\n' "$dir" "$base"
}

# Quote a value for a POSIX shell single-quoted assignment.
ab_shquote() {
  local s="$1" q="'\\''"
  printf "'%s'" "${s//\'/$q}"
}

# True if a TCP port on a host accepts connections (used for loopback probes).
ab_tcp_open() {
  local host="$1" port="$2"
  if ab_have nc; then
    if ab_is_darwin; then
      nc -z -G 2 "$host" "$port" >/dev/null 2>&1
    else
      nc -z -w 2 "$host" "$port" >/dev/null 2>&1
    fi
    return
  fi
  (exec 3<>"/dev/tcp/$host/$port") >/dev/null 2>&1
}

# ---------------------------------------------------------------------------
# Validators. Each returns 0 when the value is acceptable.
# They are deliberately strict: values end up inside YAML, plists and guest
# shell scripts, so anything outside a conservative charset is rejected.
# ---------------------------------------------------------------------------

ab_valid_profile_name() { [[ "$1" =~ ^[a-z][a-z0-9-]{0,30}$ ]]; }
ab_valid_instance_name() { [[ "$1" =~ ^[a-zA-Z][a-zA-Z0-9-]{0,40}$ ]]; }
ab_valid_disk_name() { [[ "$1" =~ ^[a-zA-Z][a-zA-Z0-9-]{0,40}$ ]]; }
ab_valid_bool() { [[ "$1" == true || "$1" == false ]]; }
ab_valid_uint() { [[ "$1" =~ ^[1-9][0-9]{0,5}$ ]]; }
ab_valid_size() { [[ "$1" =~ ^[1-9][0-9]{0,5}(MiB|GiB|TiB)$ ]]; }
ab_valid_unix_user() { [[ "$1" =~ ^[a-z_][a-z0-9_-]{0,31}$ ]]; }
ab_valid_guest_path() { [[ "$1" =~ ^/[A-Za-z0-9._/-]*$ && "$1" != *..* && "$1" != / ]]; }
ab_valid_timezone() { [[ "$1" =~ ^[A-Za-z][A-Za-z0-9_+-]*(/[A-Za-z0-9_+-]+){0,2}$ ]]; }
ab_valid_locale() { [[ "$1" =~ ^[a-z]{2,3}_[A-Z]{2}\.UTF-8$ ]]; }
AB_RE_URL='^https?://[A-Za-z0-9._~:/?#@!&+,;=%-]+$'
ab_valid_url() { [[ "$1" =~ $AB_RE_URL ]]; }
ab_valid_scheme() { [[ "$1" == http || "$1" == socks5 ]]; }
ab_valid_egress_mode() { [[ "$1" == explicit || "$1" == transparent ]]; }
ab_valid_arch() { [[ "$1" == aarch64 || "$1" == x86_64 ]]; }
ab_valid_vmtype() { [[ "$1" == vz || "$1" == qemu ]]; }
ab_valid_gateway_name() { [[ "$1" =~ ^[a-z][a-z0-9-]{0,30}$ ]]; }
ab_valid_no_proxy() { [[ "$1" =~ ^[A-Za-z0-9.,_/-]*$ ]]; }

ab_valid_port() {
  [[ "$1" =~ ^[1-9][0-9]{0,4}$ ]] && ((10#$1 <= 65535))
}

ab_valid_ipv4() {
  local ip="$1" IFS=. o
  [[ "$ip" =~ ^[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}$ ]] || return 1
  for o in $ip; do
    ((10#$o <= 255)) || return 1
  done
}

# True for 127.0.0.0/8. Inside the guest that range is the guest itself.
ab_ipv4_loopback() {
  [[ "$1" == 127.* ]]
}

# Compare dotted versions. Prints -1, 0, or 1. Missing components are 0.
ab_version_cmp() {
  local a="$1" b="$2"
  local a1 a2 a3 b1 b2 b3 av bv pair
  IFS=. read -r a1 a2 a3 <<EOF
$a
EOF
  IFS=. read -r b1 b2 b3 <<EOF
$b
EOF
  a1=$((10#${a1:-0}))
  a2=$((10#${a2:-0}))
  a3=$((10#${a3:-0}))
  b1=$((10#${b1:-0}))
  b2=$((10#${b2:-0}))
  b3=$((10#${b3:-0}))
  for pair in "$a1:$b1" "$a2:$b2" "$a3:$b3"; do
    av=${pair%%:*}
    bv=${pair#*:}
    if ((av < bv)); then
      printf -- '-1\n'
      return 0
    fi
    if ((av > bv)); then
      printf '1\n'
      return 0
    fi
  done
  printf '0\n'
}

ab_extract_version() {
  local s="$1"
  if [[ "$s" =~ ([0-9]+)\.([0-9]+)\.([0-9]+) ]]; then
    printf '%s.%s.%s\n' "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}" "${BASH_REMATCH[3]}"
  fi
}

# Host paths are absolute after "~" expansion; they are emitted inside
# double-quoted YAML/XML, so quotes, backslashes, "<", "&" and control
# characters are refused.
ab_valid_host_path() {
  [[ "$1" == /* ]] || return 1
  case "$1" in
    *'"'* | *\\* | *'<'* | *'>'* | *'&'* | *'$'* | *'`'*) return 1 ;;
  esac
  [[ "$1" != *[[:cntrl:]]* ]]
}
