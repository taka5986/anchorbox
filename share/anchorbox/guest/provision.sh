#!/usr/bin/env bash
# Idempotent guest provisioning. Lima runs this on every boot after data files land.
# shellcheck shell=bash

set -euo pipefail

if [[ "${ANCHORBOX_I_AM_THE_GUEST:-}" != 1 ]]; then
  printf 'anchorbox: refusing to provision this machine.\n' >&2
  printf 'The script changes firewall, DNS, and proxy settings. Lima sets ANCHORBOX_I_AM_THE_GUEST=1.\n' >&2
  exit 1
fi

ENV_FILE=/etc/anchorbox/egress.env
LIB=/usr/local/lib/anchorbox
[[ -f "$ENV_FILE" ]] || {
  printf 'anchorbox: missing %s\n' "$ENV_FILE" >&2
  exit 1
}

while IFS= read -r line || [[ -n "$line" ]]; do
  line="${line%$'\r'}"
  case "$line" in
    "" | \#*) continue ;;
  esac
  key="${line%%=*}"
  val="${line#*=}"
  case "$key" in
    PROXY_HOST | PROXY_PORT | PROXY_SCHEME | EGRESS_MODE | DNS_SERVER | REDSOCKS_PORT | NO_PROXY | TIMEZONE | LOCALE | ISOLATED_USER | WORK_DIR | LIMA_GATEWAY)
      export "$key=$val"
      ;;
    *)
      printf 'anchorbox: unexpected key in egress.env: %s\n' "$key" >&2
      exit 1
      ;;
  esac
done <"$ENV_FILE"

: "${PROXY_HOST:?}" "${PROXY_PORT:?}" "${PROXY_SCHEME:?}" "${EGRESS_MODE:?}" "${LIMA_GATEWAY:?}"

install -d -m 0755 "$LIB" /etc/anchorbox /etc/profile.d /etc/systemd/system /etc/systemd/system.conf.d /etc/sysctl.d /var/log
printf 'anchorbox\n' >/etc/anchorbox/guest
chmod 0644 /etc/anchorbox/guest

cat >/etc/sysctl.d/99-anchorbox.conf <<'EOF'
net.ipv6.conf.all.disable_ipv6=1
net.ipv6.conf.default.disable_ipv6=1
net.ipv6.conf.lo.disable_ipv6=1
EOF
sysctl -w net.ipv6.conf.all.disable_ipv6=1 || true
sysctl -w net.ipv6.conf.default.disable_ipv6=1 || true
sysctl -w net.ipv6.conf.lo.disable_ipv6=1 || true
printf 'alias net-pf-10 off\noptions ipv6 disable=1\n' >/etc/modprobe.d/anchorbox-ipv6.conf || true

proxy_url="${PROXY_SCHEME}://${PROXY_HOST}:${PROXY_PORT}"
no_proxy="${NO_PROXY:-localhost,127.0.0.1,192.168.5.0/24}"

write_proxy_env() {
  local tmp file
  file=/etc/environment
  tmp=$(mktemp)
  if [[ -f "$file" ]]; then
    grep -vE '^(http_proxy|https_proxy|HTTP_PROXY|HTTPS_PROXY|all_proxy|ALL_PROXY|no_proxy|NO_PROXY)=' "$file" >"$tmp" || true
  fi
  cat >>"$tmp" <<EOF
http_proxy=${proxy_url}
https_proxy=${proxy_url}
HTTP_PROXY=${proxy_url}
HTTPS_PROXY=${proxy_url}
all_proxy=${proxy_url}
ALL_PROXY=${proxy_url}
no_proxy=${no_proxy}
NO_PROXY=${no_proxy}
EOF
  mv "$tmp" "$file"
  chmod 644 "$file"
  cat >/etc/profile.d/anchorbox-proxy.sh <<EOF
# Managed by anchorbox.
export http_proxy='${proxy_url}'
export https_proxy='${proxy_url}'
export HTTP_PROXY='${proxy_url}'
export HTTPS_PROXY='${proxy_url}'
export all_proxy='${proxy_url}'
export ALL_PROXY='${proxy_url}'
export no_proxy='${no_proxy}'
export NO_PROXY='${no_proxy}'
EOF
  chmod 644 /etc/profile.d/anchorbox-proxy.sh
  mkdir -p /etc/systemd/system.conf.d
  cat >/etc/systemd/system.conf.d/anchorbox-proxy.conf <<EOF
[Manager]
DefaultEnvironment=http_proxy=${proxy_url} https_proxy=${proxy_url} HTTP_PROXY=${proxy_url} HTTPS_PROXY=${proxy_url} all_proxy=${proxy_url} ALL_PROXY=${proxy_url} no_proxy=${no_proxy} NO_PROXY=${no_proxy}
EOF
  if [[ "$PROXY_SCHEME" == http ]]; then
    mkdir -p /etc/apt/apt.conf.d
    cat >/etc/apt/apt.conf.d/99anchorbox-proxy <<EOF
Acquire::http::Proxy "http://${PROXY_HOST}:${PROXY_PORT}/";
Acquire::https::Proxy "http://${PROXY_HOST}:${PROXY_PORT}/";
EOF
  fi
}

install_units() {
  cat >/etc/systemd/system/anchorbox-firewall.service <<EOF
[Unit]
Description=anchorbox fail-closed egress firewall
DefaultDependencies=no
After=local-fs.target
Before=network-pre.target
Wants=network-pre.target

[Service]
Type=oneshot
RemainAfterExit=yes
Environment=ANCHORBOX_I_AM_THE_GUEST=1
ExecStart=${LIB}/firewall.sh

[Install]
WantedBy=network-pre.target
EOF
  cat >/etc/systemd/system/anchorbox-dns.service <<EOF
[Unit]
Description=anchorbox DNS forwarder
After=network-online.target anchorbox-firewall.service
Wants=anchorbox-firewall.service

[Service]
Type=simple
Environment=ANCHORBOX_I_AM_THE_GUEST=1
Environment=LISTEN_HOST=127.0.0.1
Environment=LISTEN_PORT=53
EnvironmentFile=/etc/anchorbox/egress.env
ExecStartPre=${LIB}/pin-resolv.sh
ExecStart=/usr/bin/python3 ${LIB}/dns-forwarder.py
Restart=always
RestartSec=1

[Install]
WantedBy=multi-user.target
EOF
  cat >/etc/systemd/system/anchorbox-resolv.service <<EOF
[Unit]
Description=Pin resolv.conf at the anchorbox DNS stub
DefaultDependencies=no
After=systemd-networkd.service NetworkManager.service network-pre.target
Before=network-online.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=${LIB}/pin-resolv.sh

[Install]
WantedBy=network-online.target multi-user.target
EOF
  cat >/etc/systemd/system/anchorbox-resolv.path <<EOF
[Unit]
Description=Re-pin resolv.conf if DHCP or resolved rewrites it

[Path]
PathChanged=/etc/resolv.conf
Unit=anchorbox-resolv.service

[Install]
WantedBy=multi-user.target
EOF
}

# Stop DHCP, cloud-init, and systemd-resolved from pointing DNS or NTP off-box.
pin_dns_sources() {
  mkdir -p /etc/systemd/networkd.conf.d /etc/cloud/cloud.cfg.d
  cat >/etc/systemd/networkd.conf.d/anchorbox.conf <<'EOF'
[DHCP]
UseDNS=false
UseNTP=false
EOF
  cat >/etc/cloud/cloud.cfg.d/99-anchorbox-dns.cfg <<'EOF'
# anchorbox owns /etc/resolv.conf. Do not restore the slirp resolver.
manage_resolv_conf: false
EOF
  if [[ -d /etc/dhcp ]]; then
    if [[ ! -f /etc/dhcp/dhclient.conf ]] || ! grep -q 'anchorbox: do not take DNS from DHCP' /etc/dhcp/dhclient.conf; then
      printf '%s\n' '# anchorbox: do not take DNS from DHCP' 'supersede domain-name-servers 127.0.0.1;' >>/etc/dhcp/dhclient.conf
    fi
  fi
  if command -v systemctl >/dev/null 2>&1; then
    systemctl mask systemd-resolved.service systemd-resolved.socket >/dev/null 2>&1 || true
    systemctl stop systemd-resolved.service systemd-resolved.socket >/dev/null 2>&1 || true
    systemctl reload systemd-networkd >/dev/null 2>&1 || true
  fi
}

maybe_apt() {
  if [[ "$PROXY_SCHEME" != http ]]; then
    printf 'anchorbox: PROXY_SCHEME=%s, skipping apt. Use an HTTP proxy (a mixed port is fine) so package installs work on first boot.\n' "$PROXY_SCHEME" >&2
    return 0
  fi
  export DEBIAN_FRONTEND=noninteractive
  export http_proxy="http://${PROXY_HOST}:${PROXY_PORT}"
  export https_proxy="$http_proxy"
  if ! apt-get update; then
    printf 'anchorbox: apt-get update failed; continuing with packages already in the image\n' >&2
    return 0
  fi
  apt-get install -y nftables iptables curl dnsutils ca-certificates python3 iproute2 procps e2fsprogs ||
    printf 'anchorbox: some packages failed to install\n' >&2
  if [[ -n "${LOCALE:-}" ]]; then
    apt-get install -y locales || true
  fi
  if [[ "$EGRESS_MODE" == transparent ]]; then
    apt-get install -y redsocks || printf 'anchorbox: redsocks install failed\n' >&2
  fi
}

start_dns() {
  if ! command -v python3 >/dev/null 2>&1; then
    printf 'anchorbox: python3 is required for the DNS stub\n' >&2
    return 1
  fi
  if command -v systemctl >/dev/null 2>&1; then
    systemctl daemon-reload || true
    systemctl enable anchorbox-dns.service anchorbox-resolv.service anchorbox-resolv.path >/dev/null 2>&1 || true
    systemctl restart anchorbox-dns.service || {
      printf 'anchorbox: systemd did not start the DNS stub; starting it directly\n' >&2
      ANCHORBOX_I_AM_THE_GUEST=1 LISTEN_HOST=127.0.0.1 LISTEN_PORT=53 \
        python3 "$LIB/dns-forwarder.py" >>/var/log/anchorbox-dns.log 2>&1 &
    }
  else
    ANCHORBOX_I_AM_THE_GUEST=1 LISTEN_HOST=127.0.0.1 LISTEN_PORT=53 \
      python3 "$LIB/dns-forwarder.py" >>/var/log/anchorbox-dns.log 2>&1 &
  fi
  "$LIB/pin-resolv.sh" || true
}

configure_redsocks() {
  local rtype
  if [[ "$EGRESS_MODE" != transparent ]]; then
    if command -v systemctl >/dev/null 2>&1; then
      systemctl disable --now redsocks >/dev/null 2>&1 || true
    fi
    return 0
  fi
  if ! command -v redsocks >/dev/null 2>&1; then
    printf 'anchorbox: transparent mode needs redsocks. Install it (apt works through an HTTP proxy) and rerun provisioning.\n' >&2
    return 0
  fi
  case "$PROXY_SCHEME" in
    http) rtype=http-connect ;;
    socks5) rtype=socks5 ;;
    *) rtype=http-connect ;;
  esac
  cat >/etc/redsocks.conf <<EOF
base {
  log_debug = off;
  log_info = on;
  log = "syslog:daemon";
  daemon = off;
  redirector = iptables;
}
redsocks {
  local_ip = 127.0.0.1;
  local_port = ${REDSOCKS_PORT};
  ip = ${PROXY_HOST};
  port = ${PROXY_PORT};
  type = ${rtype};
}
EOF
  chmod 644 /etc/redsocks.conf
  if command -v systemctl >/dev/null 2>&1; then
    systemctl enable redsocks >/dev/null 2>&1 || true
    systemctl restart redsocks || printf 'anchorbox: redsocks failed to start\n' >&2
  fi
}

configure_timezone() {
  [[ -n "${TIMEZONE:-}" ]] || return 0
  if [[ -f "/usr/share/zoneinfo/${TIMEZONE}" ]]; then
    ln -sfn "/usr/share/zoneinfo/${TIMEZONE}" /etc/localtime
    printf '%s\n' "$TIMEZONE" >/etc/timezone
  else
    printf 'anchorbox: timezone %s is not in the zoneinfo database\n' "$TIMEZONE" >&2
  fi
}

configure_locale() {
  local lang
  [[ -n "${LOCALE:-}" ]] || return 0
  lang="${LOCALE%%.*}"
  if [[ -f /etc/locale.gen ]] && ! grep -q "^${lang}.UTF-8 UTF-8" /etc/locale.gen; then
    printf '%s.UTF-8 UTF-8\n' "$lang" >>/etc/locale.gen
  fi
  if command -v locale-gen >/dev/null 2>&1; then
    locale-gen "$LOCALE" || locale-gen || true
  fi
  printf 'LANG=%s\n' "$LOCALE" >/etc/default/locale
}

configure_user() {
  local home
  [[ -n "${ISOLATED_USER:-}" ]] || return 0
  [[ -n "${WORK_DIR:-}" ]] || WORK_DIR=/work
  if command -v mountpoint >/dev/null 2>&1 && ! mountpoint -q "$WORK_DIR"; then
    printf 'anchorbox: warning: %s is not a mountpoint; the data disk may be missing\n' "$WORK_DIR" >&2
  fi
  home="${WORK_DIR}/home/${ISOLATED_USER}"
  mkdir -p "$home"
  if ! id "$ISOLATED_USER" >/dev/null 2>&1; then
    useradd --home-dir "$home" --shell /bin/bash --user-group "$ISOLATED_USER"
  fi
  if [[ ! -f "${home}/.bashrc" && -f /etc/skel/.bashrc ]]; then
    cp /etc/skel/.bashrc "${home}/.bashrc"
  fi
  chown -R "$ISOLATED_USER:$ISOLATED_USER" "$home"
  chmod 750 "$home"
  passwd -l "$ISOLATED_USER" >/dev/null 2>&1 || true
  rm -f "/etc/sudoers.d/${ISOLATED_USER}"
}

write_proxy_env
pin_dns_sources
export ANCHORBOX_I_AM_THE_GUEST=1
"$LIB/firewall.sh"
maybe_apt
install_units
if command -v systemctl >/dev/null 2>&1; then
  systemctl daemon-reload || true
  systemctl enable anchorbox-firewall.service anchorbox-resolv.service anchorbox-resolv.path >/dev/null 2>&1 || true
fi
start_dns
configure_redsocks
# Second pass picks up nftables and, in transparent mode, the redsocks redirect.
"$LIB/firewall.sh" || printf 'anchorbox: firewall refresh failed\n' >&2
configure_timezone
configure_locale
mkdir -p "${WORK_DIR:-/work}"
configure_user
printf 'anchorbox: guest provisioning finished (%s via %s)\n' "$EGRESS_MODE" "$proxy_url"
