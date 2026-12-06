# shellcheck shell=bash
# Profile configuration: discovery, safe parsing, defaults and validation.
#
# Profile files are KEY=VALUE text files. They are parsed, never sourced, so a
# profile cannot execute code on the host. Values are stored in AB_CFG_<KEY>.

AB_CONFIG_KEYS="LIMA_HOME INSTANCE_NAME VM_TYPE ARCH IMAGE_URL CPUS MEMORY DISK
DATA_DISK_NAME DATA_DISK_SIZE WORK_DIR HOST_DEV_DIR HOST_DEV_MOUNT
HOST_DEV_WRITABLE ROSETTA PROXY_HOST PROXY_PORT PROXY_SCHEME HOST_PROXY_ADDR
LIMA_GATEWAY EGRESS_MODE DNS_SERVER REDSOCKS_PORT NO_PROXY_EXTRA
EXPECTED_EXIT_IP IP_ECHO_URL DIRECT_PROBE_IP TIMEZONE LOCALE ISOLATED_USER
GATEWAY"

ab_config_dir() { printf '%s\n' "${ANCHORBOX_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/anchorbox}"; }
ab_state_dir() { printf '%s\n' "${ANCHORBOX_STATE_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/anchorbox}"; }
ab_data_dir() { printf '%s\n' "${ANCHORBOX_DATA_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/anchorbox}"; }
ab_profiles_dir() { printf '%s/profiles\n' "$(ab_config_dir)"; }
ab_profile_file() { printf '%s/%s.env\n' "$(ab_profiles_dir)" "$1"; }
ab_defaults_file() { printf '%s/defaults.env\n' "$(ab_config_dir)"; }

ab_is_config_key() {
  local k
  for k in $AB_CONFIG_KEYS; do
    [[ "$k" == "$1" ]] && return 0
  done
  return 1
}

ab_cfg() {
  local v="AB_CFG_$1"
  printf '%s\n' "${!v-}"
}

ab_set_cfg() { printf -v "AB_CFG_$1" '%s' "$2"; }

ab_config_reset() {
  local k
  for k in $AB_CONFIG_KEYS; do
    unset "AB_CFG_$k"
  done
}

# Parse one KEY=VALUE file into AB_CFG_*. Accepted value forms:
#   KEY=value          no whitespace, quotes, "$" or backticks
#   KEY="some value"   no '"', "$", "`" or "\" inside
#   KEY='some value'   literal, no "'" inside
# A trailing " # comment" is allowed after any form.
ab_parse_env_file() {
  local file="$1" line key val n=0 rest
  local re_line='^([A-Z][A-Z0-9_]*)=(.*)$'
  local re_dq='^"([^"$`\\]*)"[[:space:]]*(#.*)?$'
  local re_sq="^'([^']*)'[[:space:]]*(#.*)?\$"
  local re_bare='^([^[:space:]"'"'"'$`\\#]*)[[:space:]]*(#.*)?$'
  [[ -r "$file" ]] || ab_die "cannot read config file: $file"
  while IFS= read -r line || [[ -n "$line" ]]; do
    n=$((n + 1))
    line="${line%$'\r'}"
    # trim leading whitespace
    rest="${line#"${line%%[![:space:]]*}"}"
    [[ -z "$rest" || "$rest" == \#* ]] && continue
    rest="${rest#export }"
    if [[ ! "$rest" =~ $re_line ]]; then
      ab_die "$file:$n: expected KEY=VALUE"
    fi
    key="${BASH_REMATCH[1]}"
    val="${BASH_REMATCH[2]}"
    ab_is_config_key "$key" || ab_die "$file:$n: unknown key '$key'"
    if [[ "$val" =~ $re_dq ]]; then
      val="${BASH_REMATCH[1]}"
    elif [[ "$val" =~ $re_sq ]]; then
      val="${BASH_REMATCH[1]}"
    elif [[ "$val" =~ $re_bare ]]; then
      val="${BASH_REMATCH[1]}"
    else
      ab_die "$file:$n: invalid value for $key (quote it, and avoid \$, \` and \\)"
    fi
    ab_set_cfg "$key" "$val"
  done <"$file"
}

ab_default_image_url() {
  case "$1" in
    aarch64) printf '%s\n' "https://cloud-images.ubuntu.com/releases/noble/release/ubuntu-24.04-server-cloudimg-arm64.img" ;;
    x86_64) printf '%s\n' "https://cloud-images.ubuntu.com/releases/noble/release/ubuntu-24.04-server-cloudimg-amd64.img" ;;
  esac
}

ab_apply_defaults() {
  local profile="$1" k v
  _ab_def() {
    v="AB_CFG_$1"
    [[ -n "${!v-}" ]] || ab_set_cfg "$1" "$2"
  }
  _ab_def LIMA_HOME "${LIMA_HOME:-$HOME/.lima}"
  _ab_def INSTANCE_NAME "anchorbox-$profile"
  _ab_def VM_TYPE vz
  _ab_def ARCH aarch64
  _ab_def CPUS 4
  _ab_def MEMORY 8GiB
  _ab_def DISK 40GiB
  _ab_def DATA_DISK_NAME "anchorbox-$profile-data"
  _ab_def DATA_DISK_SIZE 100GiB
  _ab_def WORK_DIR /work
  _ab_def HOST_DEV_MOUNT /mnt/host-dev
  _ab_def HOST_DEV_WRITABLE false
  _ab_def ROSETTA false
  _ab_def PROXY_HOST 192.168.5.2
  _ab_def PROXY_PORT 18080
  _ab_def PROXY_SCHEME http
  _ab_def HOST_PROXY_ADDR 127.0.0.1
  _ab_def LIMA_GATEWAY 192.168.5.2
  _ab_def EGRESS_MODE explicit
  _ab_def DNS_SERVER 1.1.1.1
  _ab_def REDSOCKS_PORT 12345
  _ab_def IP_ECHO_URL https://api.ipify.org
  _ab_def DIRECT_PROBE_IP 1.1.1.1
  _ab_def TIMEZONE UTC
  # IMAGE_URL depends on the resolved architecture.
  _ab_def IMAGE_URL "$(ab_default_image_url "$(ab_cfg ARCH)")"
  unset -f _ab_def
  for k in LIMA_HOME HOST_DEV_DIR; do
    ab_set_cfg "$k" "$(ab_expand_home "$(ab_cfg "$k")")"
  done
}

ab_validate_config() {
  local errs=0 v
  _ab_check() {
    local key="$1" fn="$2" optional="${3:-}"
    v="$(ab_cfg "$key")"
    if [[ -z "$v" && -n "$optional" ]]; then
      return 0
    fi
    if ! "$fn" "$v"; then
      ab_err "invalid $key: '$v'"
      errs=$((errs + 1))
    fi
  }
  _ab_check LIMA_HOME ab_valid_host_path
  _ab_check INSTANCE_NAME ab_valid_instance_name
  _ab_check VM_TYPE ab_valid_vmtype
  _ab_check ARCH ab_valid_arch
  _ab_check IMAGE_URL ab_valid_url
  _ab_check CPUS ab_valid_uint
  _ab_check MEMORY ab_valid_size
  _ab_check DISK ab_valid_size
  _ab_check DATA_DISK_NAME ab_valid_disk_name
  _ab_check DATA_DISK_SIZE ab_valid_size
  _ab_check WORK_DIR ab_valid_guest_path
  _ab_check HOST_DEV_DIR ab_valid_host_path optional
  _ab_check HOST_DEV_MOUNT ab_valid_guest_path
  _ab_check HOST_DEV_WRITABLE ab_valid_bool
  _ab_check ROSETTA ab_valid_bool
  _ab_check PROXY_HOST ab_valid_ipv4
  _ab_check PROXY_PORT ab_valid_port
  _ab_check PROXY_SCHEME ab_valid_scheme
  _ab_check HOST_PROXY_ADDR ab_valid_ipv4
  _ab_check LIMA_GATEWAY ab_valid_ipv4
  _ab_check EGRESS_MODE ab_valid_egress_mode
  _ab_check DNS_SERVER ab_valid_ipv4
  _ab_check REDSOCKS_PORT ab_valid_port
  _ab_check NO_PROXY_EXTRA ab_valid_no_proxy optional
  _ab_check EXPECTED_EXIT_IP ab_valid_ipv4 optional
  _ab_check IP_ECHO_URL ab_valid_url
  _ab_check DIRECT_PROBE_IP ab_valid_ipv4
  _ab_check TIMEZONE ab_valid_timezone
  _ab_check LOCALE ab_valid_locale optional
  _ab_check ISOLATED_USER ab_valid_unix_user optional
  _ab_check GATEWAY ab_valid_gateway_name optional
  unset -f _ab_check

  if [[ "$(ab_cfg VM_TYPE)" != vz ]]; then
    ab_warn "VM_TYPE=$(ab_cfg VM_TYPE): anchorbox is designed and documented for vz on Apple Silicon"
  fi
  if [[ -n "$(ab_cfg HOST_DEV_DIR)" && "$(ab_cfg VM_TYPE)" != vz ]]; then
    ab_err "HOST_DEV_DIR uses virtiofs, which requires VM_TYPE=vz"
    errs=$((errs + 1))
  fi
  if [[ "$(ab_cfg ROSETTA)" == true && "$(ab_cfg VM_TYPE)" != vz ]]; then
    ab_err "ROSETTA=true requires VM_TYPE=vz"
    errs=$((errs + 1))
  fi
  if [[ "$(ab_cfg WORK_DIR)" == "$(ab_cfg HOST_DEV_MOUNT)" ]]; then
    ab_err "WORK_DIR and HOST_DEV_MOUNT must differ"
    errs=$((errs + 1))
  fi
  if [[ "$(ab_cfg REDSOCKS_PORT)" == "$(ab_cfg PROXY_PORT)" ]]; then
    ab_err "REDSOCKS_PORT must differ from PROXY_PORT"
    errs=$((errs + 1))
  fi
  if ab_ipv4_loopback "$(ab_cfg PROXY_HOST)"; then
    ab_err "PROXY_HOST $(ab_cfg PROXY_HOST) is the guest's own loopback. Use the Lima gateway (default 192.168.5.2), which reaches a proxy bound to 127.0.0.1 on the host."
    errs=$((errs + 1))
  fi
  if [[ "$(ab_cfg PROXY_PORT)" == 22 || "$(ab_cfg REDSOCKS_PORT)" == 22 ]]; then
    ab_err "port 22 is reserved for SSH inside the guest"
    errs=$((errs + 1))
  fi
  local url arch
  url="$(ab_cfg IMAGE_URL)"
  arch="$(ab_cfg ARCH)"
  case "$arch:$url" in
    aarch64:*amd64* | aarch64:*x86_64*)
      ab_warn "ARCH is aarch64 but IMAGE_URL looks like an amd64 image"
      ;;
    x86_64:*arm64* | x86_64:*aarch64*)
      ab_warn "ARCH is x86_64 but IMAGE_URL looks like an arm64 image"
      ;;
  esac
  if [[ "$(ab_cfg PROXY_SCHEME)" == socks5 && "$(ab_cfg EGRESS_MODE)" == explicit ]]; then
    ab_warn "PROXY_SCHEME=socks5: apt and some tools only speak HTTP. A mixed HTTP+SOCKS port (PROXY_SCHEME=http) is the reliable first-boot choice."
  fi
  ((errs == 0)) || ab_die "$errs configuration error(s)"
}

# Load built-in defaults, then defaults.env, then the profile file.
ab_load_profile() {
  local profile="$1" file defaults
  ab_valid_profile_name "$profile" ||
    ab_die "invalid profile name '$profile' (lowercase letters, digits and '-', starting with a letter)"
  file="$(ab_profile_file "$profile")"
  [[ -f "$file" ]] || ab_die "profile '$profile' not found ($file). Create it with: anchorbox init $profile"
  ab_config_reset
  defaults="$(ab_defaults_file)"
  [[ -f "$defaults" ]] && ab_parse_env_file "$defaults"
  ab_parse_env_file "$file"
  ab_apply_defaults "$profile"
  ab_validate_config
  export AB_PROFILE="$profile"
}

ab_list_profiles() {
  local dir f
  dir="$(ab_profiles_dir)"
  [[ -d "$dir" ]] || return 0
  for f in "$dir"/*.env; do
    [[ -e "$f" ]] || continue
    f="${f##*/}"
    printf '%s\n' "${f%.env}"
  done
}

ab_proxy_url() {
  printf '%s://%s:%s\n' "$(ab_cfg PROXY_SCHEME)" "$(ab_cfg PROXY_HOST)" "$(ab_cfg PROXY_PORT)"
}

ab_config_dump() {
  local k
  for k in $AB_CONFIG_KEYS; do
    printf '%s=%s\n' "$k" "$(ab_cfg "$k")"
  done
}

ab_cmd_init() {
  local profile="" force=0 dest example
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --force) force=1 ;;
      -*) ab_die "unknown flag $1" ;;
      *)
        [[ -z "$profile" ]] || ab_die "unexpected argument $1"
        profile="$1"
        ;;
    esac
    shift
  done
  [[ -n "$profile" ]] || ab_die "usage: anchorbox init <profile> [--force]"
  ab_valid_profile_name "$profile" ||
    ab_die "invalid profile name '$profile' (lowercase letters, digits and '-', starting with a letter)"
  example="$(ab_share_dir)/profiles/dev.env.example"
  [[ -f "$example" ]] || ab_die "missing example profile $example"
  mkdir -p "$(ab_profiles_dir)"
  chmod 700 "$(ab_config_dir)" "$(ab_profiles_dir)"
  dest="$(ab_profile_file "$profile")"
  if [[ -e "$dest" && "$force" != 1 ]]; then
    ab_die "profile already exists: $dest (use --force to replace it)"
  fi
  cp "$example" "$dest"
  chmod 600 "$dest"
  ab_info "wrote $dest"
  ab_info "edit it, then: anchorbox create $profile"
}

ab_cmd_show() {
  local profile="${1:-}"
  [[ -n "$profile" ]] || ab_die "usage: anchorbox show <profile>"
  ab_load_profile "$profile"
  ab_config_dump
}

ab_cmd_profiles() {
  local name found=0
  while IFS= read -r name; do
    [[ -n "$name" ]] || continue
    printf '%s\n' "$name"
    found=1
  done < <(ab_list_profiles)
  if [[ "$found" -eq 0 ]]; then
    printf 'no profiles yet. Create one with: anchorbox init <name>\n' >&2
  fi
}

ab_cmd_render() {
  local profile="${1:-}" mode="${2:-}"
  [[ -n "$profile" ]] || ab_die "usage: anchorbox render <profile> [--yaml|--nft|--iptables|--egress]"
  ab_load_profile "$profile"
  case "$mode" in
    "" | --bundle)
      ab_render_bundle
      ;;
    --yaml)
      ab_render_lima_yaml
      ;;
    --iptables | --boot)
      ab_render_iptables_sh
      ;;
    --egress)
      ab_render_egress_env
      ;;
    --nft)
      local nat=0
      if [[ "$(ab_cfg EGRESS_MODE)" == transparent ]]; then
        nat=1
      fi
      PROXY_HOST="$(ab_cfg PROXY_HOST)" \
        PROXY_PORT="$(ab_cfg PROXY_PORT)" \
        LIMA_GATEWAY="$(ab_cfg LIMA_GATEWAY)" \
        REDSOCKS_PORT="$(ab_cfg REDSOCKS_PORT)" \
        ANCHORBOX_RENDER_NAT="$nat" \
        bash "$(ab_share_dir)/guest/render-nft.sh"
      ;;
    *) ab_die "unknown render mode $mode" ;;
  esac
}
