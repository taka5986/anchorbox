# shellcheck shell=bash
# Host-side proxy gateway. The binary and config are copied onto the internal
# disk (default ~/.local/share/anchorbox) because launchd often refuses to exec
# a program that lives on an external volume.

ab_gateway_root() { printf '%s/gateways\n' "$(ab_data_dir)"; }
ab_gateway_dir() { printf '%s/%s\n' "$(ab_gateway_root)" "$1"; }
ab_gateway_label() { printf 'dev.anchorbox.gateway.%s\n' "$1"; }
ab_gateway_log_dir() { printf '%s/Library/Logs/anchorbox\n' "$HOME"; }

ab_gateway_refuse_external() {
  local path="$1"
  case "$path" in
    /Volumes/*)
      ab_die "gateway directory $path is on an external volume. launchd often fails to start programs stored there. Keep the gateway on the internal disk (the default is ~/.local/share/anchorbox)."
      ;;
  esac
}

ab_gateway_valid_token() {
  [[ "$1" =~ ^(%(DIR|CONFIG|BIN)%|[A-Za-z0-9_./+=,@:-]+)$ ]]
}

ab_xml_escape() {
  local s="$1"
  s=${s//&/&amp;}
  s=${s//</&lt;}
  s=${s//>/&gt;}
  printf '%s' "$s"
}

# $1 directory  $2 binary path  $3 config path  then raw tokens (may contain %DIR%).
ab_gateway_render_plist() {
  local dir="$1" bin="$2" config="$3" label logdir out err token expanded
  shift 3
  label="$(ab_gateway_label "$(basename "$dir")")"
  logdir="$(ab_gateway_log_dir)"
  out="$logdir/$(basename "$dir").out.log"
  err="$logdir/$(basename "$dir").err.log"
  cat <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>$(ab_xml_escape "$label")</string>
  <key>ProgramArguments</key>
  <array>
    <string>$(ab_xml_escape "$bin")</string>
EOF
  for token in "$@"; do
    expanded=${token//%DIR%/$dir}
    expanded=${expanded//%CONFIG%/$config}
    expanded=${expanded//%BIN%/$bin}
    printf '    <string>%s</string>\n' "$(ab_xml_escape "$expanded")"
  done
  cat <<EOF
  </array>
  <key>WorkingDirectory</key>
  <string>$(ab_xml_escape "$dir")</string>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <true/>
  <key>ThrottleInterval</key>
  <integer>5</integer>
  <key>ProcessType</key>
  <string>Background</string>
  <key>StandardOutPath</key>
  <string>$(ab_xml_escape "$out")</string>
  <key>StandardErrorPath</key>
  <string>$(ab_xml_escape "$err")</string>
</dict>
</plist>
EOF
}

ab_gateway_launchctl() {
  local action="$1" name="$2" label domain plist
  ab_is_darwin || ab_die "launchd is only available on macOS"
  label="$(ab_gateway_label "$name")"
  domain="gui/$(id -u)"
  plist="$HOME/Library/LaunchAgents/${label}.plist"
  case "$action" in
    bootstrap)
      mkdir -p "$(ab_gateway_log_dir)" "$HOME/Library/LaunchAgents"
      cp "$(ab_gateway_dir "$name")/launchd.plist" "$plist"
      launchctl bootout "$domain/$label" >/dev/null 2>&1 || true
      if ! launchctl bootstrap "$domain" "$plist"; then
        ab_die "launchctl bootstrap failed for $label. If a copy of the binary is still on an external volume, move it to the internal disk. On macOS, clear quarantine with: xattr -d com.apple.quarantine $(ab_gateway_dir "$name")/bin/*"
      fi
      launchctl enable "$domain/$label" >/dev/null 2>&1 || true
      launchctl kickstart -k "$domain/$label"
      ;;
    kick)
      launchctl kickstart -k "$domain/$label"
      ;;
    bootout)
      launchctl bootout "$domain/$label"
      ;;
    print)
      launchctl print "$domain/$label"
      ;;
  esac
}

ab_cmd_gateway() {
  local sub="${1:-}"
  [[ -n "$sub" ]] || ab_die "usage: anchorbox gateway install|uninstall|start|stop|restart|status|logs <name>"
  shift
  case "$sub" in
    install) ab_gateway_install "$@" ;;
    uninstall) ab_gateway_uninstall "$@" ;;
    start) ab_gateway_start "$@" ;;
    stop) ab_gateway_stop "$@" ;;
    restart) ab_gateway_restart "$@" ;;
    status) ab_gateway_status "$@" ;;
    logs) ab_gateway_logs "$@" ;;
    *) ab_die "unknown gateway command '$sub'" ;;
  esac
}

ab_gateway_install() {
  local name="" binsrc="" cfgsrc="" args="" token dest bin config
  local -a raw
  if [[ $# -lt 1 ]]; then
    ab_die "usage: anchorbox gateway install <name> --bin <binary> --config <file> [--args ...]"
  fi
  name="$1"
  shift
  ab_valid_gateway_name "$name" || ab_die "invalid gateway name '$name'"
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --bin)
        [[ $# -ge 2 ]] || ab_die "gateway install --bin needs a path"
        binsrc="$2"
        shift 2
        ;;
      --config)
        [[ $# -ge 2 ]] || ab_die "gateway install --config needs a path"
        cfgsrc="$2"
        shift 2
        ;;
      --args)
        shift
        args="$*"
        break
        ;;
      *) ab_die "unknown argument $1" ;;
    esac
  done
  [[ -n "$binsrc" && -n "$cfgsrc" ]] || ab_die "gateway install needs --bin and --config"
  binsrc="$(ab_expand_home "$binsrc")"
  cfgsrc="$(ab_expand_home "$cfgsrc")"
  ab_valid_host_path "$binsrc" || ab_die "invalid --bin path"
  ab_valid_host_path "$cfgsrc" || ab_die "invalid --config path"
  [[ -f "$binsrc" ]] || ab_die "binary not found: $binsrc"
  [[ -f "$cfgsrc" ]] || ab_die "config not found: $cfgsrc"
  dest="$(ab_gateway_dir "$name")"
  ab_gateway_refuse_external "$(ab_data_dir)"
  ab_gateway_refuse_external "$dest"
  if [[ -z "$args" ]]; then
    args="-d %DIR% -f %CONFIG%"
  fi
  raw=()
  # shellcheck disable=SC2086
  for token in $args; do
    ab_gateway_valid_token "$token" || ab_die "refusing gateway argument '$token'"
    raw[${#raw[@]}]="$token"
  done
  mkdir -p "$dest/bin" "$dest/config"
  chmod 700 "$dest" "$dest/config"
  bin="$dest/bin/$(basename "$binsrc")"
  config="$dest/config/$(basename "$cfgsrc")"
  cp -f "$binsrc" "$bin"
  cp -f "$cfgsrc" "$config"
  chmod 755 "$bin"
  chmod 600 "$config"
  printf 'NAME=%s\nBINARY=%s\nCONFIG=%s\n' "$name" "$(basename "$bin")" "$(basename "$config")" >"$dest/gateway.env"
  chmod 600 "$dest/gateway.env"
  : >"$dest/args.txt"
  for token in "${raw[@]}"; do
    printf '%s\n' "$token" >>"$dest/args.txt"
  done
  chmod 600 "$dest/args.txt"
  ab_gateway_render_plist "$dest" "$bin" "$config" "${raw[@]}" >"$dest/launchd.plist"
  chmod 644 "$dest/launchd.plist"
  ab_info "installed gateway $name under $dest"
  ab_info "binary and config were copied onto this disk so launchd does not have to exec an external volume"
  if ab_is_darwin; then
    ab_gateway_launchctl bootstrap "$name"
    ab_info "launchd label $(ab_gateway_label "$name") is loaded"
  else
    ab_info "launchd bootstrap skipped (not macOS). The plist is $dest/launchd.plist"
  fi
}

ab_gateway_require() {
  local name="$1"
  ab_valid_gateway_name "$name" || ab_die "invalid gateway name '$name'"
  [[ -d "$(ab_gateway_dir "$name")" ]] || ab_die "gateway '$name' is not installed"
}

ab_gateway_require_bin() {
  local name="$1" dir bin
  dir="$(ab_gateway_dir "$name")"
  bin=""
  if [[ -f "$dir/gateway.env" ]]; then
    bin=$(sed -n 's/^BINARY=//p' "$dir/gateway.env" | head -n 1)
  fi
  if [[ -z "$bin" || ! -x "$dir/bin/$bin" ]]; then
    ab_die "gateway binary missing at $dir/bin/${bin:-<unset>}. Reinstall with: anchorbox gateway install $name --bin <file> --config <file>"
  fi
}

ab_gateway_uninstall() {
  local name="" yes=0 dest
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --yes) yes=1 ;;
      -*) ab_die "unknown flag $1" ;;
      *)
        [[ -z "$name" ]] || ab_die "unexpected argument $1"
        name="$1"
        ;;
    esac
    shift
  done
  [[ -n "$name" ]] || ab_die "usage: anchorbox gateway uninstall <name> --yes"
  [[ "$yes" == 1 ]] || ab_die "refusing to uninstall '$name' without --yes"
  ab_gateway_require "$name"
  dest="$(ab_gateway_dir "$name")"
  case "$dest" in
    "$(ab_data_dir)/gateways/$name") ;;
    *) ab_die "refusing to delete unexpected path $dest" ;;
  esac
  if ab_is_darwin; then
    ab_gateway_launchctl bootout "$name" || true
    rm -f "$HOME/Library/LaunchAgents/$(ab_gateway_label "$name").plist"
  fi
  rm -rf "$dest"
  ab_info "removed gateway $name (logs under $(ab_gateway_log_dir) were kept)"
}

ab_gateway_start() {
  local name="${1:-}"
  [[ -n "$name" ]] || ab_die "usage: anchorbox gateway start <name>"
  ab_gateway_require "$name"
  ab_gateway_require_bin "$name"
  ab_gateway_launchctl bootstrap "$name"
}

ab_gateway_stop() {
  local name="${1:-}"
  [[ -n "$name" ]] || ab_die "usage: anchorbox gateway stop <name>"
  ab_gateway_require "$name"
  ab_gateway_launchctl bootout "$name"
}

ab_gateway_restart() {
  local name="${1:-}"
  [[ -n "$name" ]] || ab_die "usage: anchorbox gateway restart <name>"
  ab_gateway_require "$name"
  ab_gateway_require_bin "$name"
  if ! ab_is_darwin; then
    ab_die "gateway restart uses launchctl and only works on macOS"
  fi
  ab_gateway_launchctl kick "$name"
}

ab_gateway_status() {
  local name="${1:-}" dir
  if [[ -z "$name" ]]; then
    dir="$(ab_gateway_root)"
    if [[ ! -d "$dir" ]]; then
      printf 'no gateways installed\n'
      return 0
    fi
    local d base found=0
    for d in "$dir"/*; do
      [[ -d "$d" ]] || continue
      base="$(basename "$d")"
      printf '%s\t%s\n' "$base" "$d"
      found=1
    done
    if [[ "$found" -eq 0 ]]; then
      printf 'no gateways installed\n'
    fi
    return 0
  fi
  ab_gateway_require "$name"
  printf 'name=%s\n' "$name"
  printf 'dir=%s\n' "$(ab_gateway_dir "$name")"
  printf 'label=%s\n' "$(ab_gateway_label "$name")"
  printf 'logs=%s\n' "$(ab_gateway_log_dir)"
  if ab_is_darwin; then
    ab_gateway_launchctl print "$name" || true
  else
    printf 'launchd=unavailable\n'
  fi
}

ab_gateway_logs() {
  local name="${1:-}" out err
  [[ -n "$name" ]] || ab_die "usage: anchorbox gateway logs <name>"
  ab_gateway_require "$name"
  out="$(ab_gateway_log_dir)/$name.out.log"
  err="$(ab_gateway_log_dir)/$name.err.log"
  if [[ -f "$out" ]]; then
    printf '== %s\n' "$out"
    tail -n 80 "$out"
  else
    printf 'no log %s\n' "$out"
  fi
  if [[ -f "$err" ]]; then
    printf '== %s\n' "$err"
    tail -n 80 "$err"
  else
    printf 'no log %s\n' "$err"
  fi
}
