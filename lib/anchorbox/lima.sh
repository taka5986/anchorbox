# shellcheck shell=bash
# Host-side Lima lifecycle. Every limactl invocation gets the profile's LIMA_HOME.

ab_require_darwin_host() {
  if ! ab_is_darwin && [[ "${ANCHORBOX_ALLOW_NON_DARWIN:-0}" != 1 ]]; then
    ab_die "this command is for macOS on Apple Silicon. ANCHORBOX_ALLOW_NON_DARWIN=1 is only for tests."
  fi
}

# Refuse to create a Lima directory on /Volumes/<name> unless that volume is mounted.
# Otherwise macOS creates a plain folder on the internal disk and the VM "disappears"
# the next time the drive is attached.
ab_require_volume_mounted() {
  local path="$1" rest name vol
  case "$path" in
    /Volumes/*)
      rest="${path#/Volumes/}"
      name="${rest%%/*}"
      [[ -n "$name" && "$name" != "*" ]] || ab_die "cannot use path $path"
      vol="/Volumes/$name"
      if ab_is_darwin && ! mount | grep -F " on ${vol} " >/dev/null 2>&1; then
        ab_die "$vol is not mounted. Refusing to create $path on the internal disk."
      fi
      ;;
  esac
}

ab_limactl() {
  local home
  home="$(ab_cfg LIMA_HOME)"
  if [[ "${AB_DRY_RUN:-0}" == 1 ]]; then
    printf '[dry-run]' >&2
    printf ' %q' env "LIMA_HOME=${home}" limactl "$@" >&2
    printf '\n' >&2
    return 0
  fi
  env "LIMA_HOME=${home}" limactl "$@"
}

ab_instance_exists() {
  local name="$1" line
  while IFS= read -r line; do
    [[ "$line" == "$name" ]] && return 0
  done < <(ab_limactl --tty=false list --quiet 2>/dev/null || true)
  return 1
}

ab_disk_exists() {
  local name="$1" line first
  while IFS= read -r line; do
    first="${line%%$'\t'*}"
    first="${first%% *}"
    [[ -z "$first" || "$first" == NAME ]] && continue
    [[ "$first" == "$name" ]] && return 0
  done < <(ab_limactl --tty=false disk list 2>/dev/null || true)
  return 1
}

ab_require_limactl() {
  if [[ "${AB_DRY_RUN:-0}" == 1 ]]; then
    return 0
  fi
  ab_have limactl || ab_die "limactl not found. Install Lima 2.3 or newer: https://lima-vm.io/"
}

ab_cmd_create() {
  local profile="$1" yaml name disk dir
  ab_require_darwin_host
  ab_load_profile "$profile"
  ab_require_limactl
  ab_require_volume_mounted "$(ab_cfg LIMA_HOME)"
  if [[ ! -d "$(ab_cfg LIMA_HOME)" ]]; then
    mkdir -p "$(ab_cfg LIMA_HOME)" ||
      ab_die "cannot create LIMA_HOME $(ab_cfg LIMA_HOME). Mount the volume first."
  fi
  dir="$(ab_render_bundle)"
  yaml="$dir/lima.yaml"
  name="$(ab_cfg INSTANCE_NAME)"
  disk="$(ab_cfg DATA_DISK_NAME)"
  ab_info "rendered $yaml"
  if ab_disk_exists "$disk"; then
    ab_info "data disk $disk already exists"
  else
    ab_info "creating data disk $disk ($(ab_cfg DATA_DISK_SIZE))"
    ab_limactl --tty=false disk create "$disk" --size "$(ab_cfg DATA_DISK_SIZE)"
  fi
  if ab_instance_exists "$name"; then
    ab_die "instance $name already exists. Use 'anchorbox start $profile', or destroy it first."
  fi
  ab_info "creating instance $name (vmType=$(ab_cfg VM_TYPE), LIMA_HOME=$(ab_cfg LIMA_HOME))"
  ab_limactl --tty=false create --name="$name" "$yaml"
  ab_info "starting $name"
  ab_limactl --tty=false start "$name"
  ab_info "ready. Check with: anchorbox check $profile"
}

ab_cmd_start() {
  local profile="$1"
  ab_require_darwin_host
  ab_load_profile "$profile"
  ab_require_limactl
  ab_limactl --tty=false start "$(ab_cfg INSTANCE_NAME)"
}

ab_cmd_stop() {
  local profile="$1"
  ab_require_darwin_host
  ab_load_profile "$profile"
  ab_require_limactl
  ab_limactl --tty=false stop "$(ab_cfg INSTANCE_NAME)"
}

ab_cmd_destroy() {
  local profile="" yes=0 delete_disk=0 name disk
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --yes) yes=1 ;;
      --delete-disk) delete_disk=1 ;;
      --keep-disk) delete_disk=0 ;;
      -*) ab_die "unknown flag $1" ;;
      *)
        [[ -z "$profile" ]] || ab_die "unexpected argument $1"
        profile="$1"
        ;;
    esac
    shift
  done
  [[ -n "$profile" ]] || ab_die "usage: anchorbox destroy <profile> --yes [--delete-disk]"
  [[ "$yes" == 1 ]] || ab_die "refusing to destroy '$profile' without --yes"
  ab_require_darwin_host
  ab_load_profile "$profile"
  ab_require_limactl
  name="$(ab_cfg INSTANCE_NAME)"
  disk="$(ab_cfg DATA_DISK_NAME)"
  if ab_instance_exists "$name"; then
    ab_info "stopping $name"
    ab_limactl --tty=false stop "$name" || ab_warn "stop $name failed"
    ab_info "deleting instance $name"
    ab_limactl --tty=false delete --force "$name" || ab_warn "delete $name failed"
  else
    ab_info "instance $name is already gone"
  fi
  if [[ "$delete_disk" == 1 ]]; then
    ab_info "deleting data disk $disk"
    ab_limactl --tty=false disk delete "$disk" || true
  else
    ab_info "kept data disk $disk. Delete it with: anchorbox destroy $profile --yes --delete-disk"
  fi
}

ab_cmd_enter() {
  local profile="" isolated=0
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --isolated) isolated=1 ;;
      --admin) isolated=0 ;;
      --) shift; break ;;
      -*) ab_die "unknown flag $1" ;;
      *)
        if [[ -z "$profile" ]]; then
          profile="$1"
        else
          break
        fi
        ;;
    esac
    shift
  done
  [[ -n "$profile" ]] || ab_die "usage: anchorbox enter <profile> [--isolated] [-- command]"
  ab_require_darwin_host
  ab_load_profile "$profile"
  ab_require_limactl
  local name user
  name="$(ab_cfg INSTANCE_NAME)"
  if [[ "$isolated" == 1 ]]; then
    user="$(ab_cfg ISOLATED_USER)"
    [[ -n "$user" ]] || ab_die "ISOLATED_USER is not set for profile $profile"
    if [[ $# -gt 0 ]]; then
      ab_limactl shell "$name" -- sudo -iu "$user" -- "$@"
    else
      ab_limactl shell "$name" -- sudo -iu "$user"
    fi
    return
  fi
  # A login shell so /etc/profile.d/anchorbox-proxy.sh is read, with the host
  # environment dropped so a workstation proxy cannot override the pin.
  local term="${TERM:-xterm-256color}"
  [[ "$term" =~ ^[A-Za-z0-9.+@-]+$ ]] || term="xterm-256color"
  if [[ $# -gt 0 ]]; then
    ab_limactl shell "$name" -- env -i \
      "TERM=${term}" \
      "PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin" \
      /bin/bash --login -c 'exec "$@"' _ "$@"
  else
    ab_limactl shell "$name" -- env -i \
      "TERM=${term}" \
      "PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin" \
      /bin/bash --login
  fi
}

ab_cmd_apply() {
  local profile="$1" dir src dest mode name
  ab_require_darwin_host
  ab_load_profile "$profile"
  ab_require_limactl
  dir="$(ab_render_bundle)"
  name="$(ab_cfg INSTANCE_NAME)"
  ab_info "rendered $dir"
  ab_info "pushing guest files into $name"
  ab_push_guest "$dir/egress.env" /etc/anchorbox/egress.env 600
  ab_push_guest "$dir/iptables-apply.sh" /usr/local/lib/anchorbox/iptables-apply.sh 755
  ab_push_guest "$(ab_share_dir)/guest/provision.sh" /usr/local/lib/anchorbox/provision.sh 755
  ab_push_guest "$(ab_share_dir)/guest/firewall.sh" /usr/local/lib/anchorbox/firewall.sh 755
  ab_push_guest "$(ab_share_dir)/guest/render-nft.sh" /usr/local/lib/anchorbox/render-nft.sh 755
  ab_push_guest "$(ab_share_dir)/guest/dns-forwarder.py" /usr/local/lib/anchorbox/dns-forwarder.py 755
  ab_push_guest "$(ab_share_dir)/guest/check.sh" /usr/local/lib/anchorbox/check.sh 755
  ab_push_guest "$(ab_share_dir)/guest/pin-resolv.sh" /usr/local/lib/anchorbox/pin-resolv.sh 755
  ab_info "re-running guest provisioning"
  ab_limactl shell "$name" -- sudo env ANCHORBOX_I_AM_THE_GUEST=1 /usr/local/lib/anchorbox/provision.sh
  ab_info "applied. The early-boot iptables copy baked at create time changes only when the VM is recreated."
}

ab_push_guest() {
  local src="$1" dest="$2" mode="$3" b64 script
  [[ -f "$src" ]] || ab_die "missing $src"
  b64=$(base64 <"$src" | tr -d '\n')
  script="mkdir -p -- $(ab_shquote "$(dirname "$dest")") && printf '%s' $(ab_shquote "$b64") | base64 -d > $(ab_shquote "$dest") && chmod $mode $(ab_shquote "$dest")"
  ab_limactl shell "$(ab_cfg INSTANCE_NAME)" -- sudo /bin/bash -c "$script"
}

ab_cmd_status() {
  local profile="${1:-}"
  if [[ -z "$profile" ]]; then
    local name
    name=""
    while IFS= read -r name; do
      [[ -n "$name" ]] || continue
      printf '%s\n' "$name"
    done < <(ab_list_profiles)
    if ab_have limactl; then
      ab_limactl --tty=false list || true
    fi
    return 0
  fi
  ab_load_profile "$profile"
  printf 'profile=%s instance=%s egress=%s proxy=%s lima_home=%s disk=%s gateway=%s\n' \
    "$AB_PROFILE" "$(ab_cfg INSTANCE_NAME)" "$(ab_cfg EGRESS_MODE)" \
    "$(ab_proxy_url_value)" "$(ab_cfg LIMA_HOME)" "$(ab_cfg DATA_DISK_NAME)" \
    "$(ab_cfg GATEWAY)"
  if ab_have limactl && [[ "${AB_DRY_RUN:-0}" != 1 ]]; then
    ab_limactl --tty=false list "$(ab_cfg INSTANCE_NAME)" || true
  fi
}
