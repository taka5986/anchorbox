#!/usr/bin/env bash
# Apply the fail-closed guest firewall.
# The Lima provision script sets ANCHORBOX_I_AM_THE_GUEST=1.
# Running this on the host is refused so a copied script cannot lock the workstation.
# shellcheck shell=bash

set -euo pipefail

if [[ "${ANCHORBOX_I_AM_THE_GUEST:-}" != 1 ]]; then
  printf 'anchorbox: refusing to change firewall rules outside the guest.\n' >&2
  exit 1
fi

ENV_FILE=/etc/anchorbox/egress.env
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

lib=/usr/local/lib/anchorbox
if [[ -x "$lib/iptables-apply.sh" ]]; then
  "$lib/iptables-apply.sh"
else
  printf 'anchorbox: missing %s\n' "$lib/iptables-apply.sh" >&2
  exit 1
fi

if ! command -v nft >/dev/null 2>&1; then
  printf 'anchorbox: nftables is not installed; iptables rules remain in effect\n' >&2
  exit 0
fi

if command -v pidof >/dev/null 2>&1 && pidof redsocks >/dev/null 2>&1; then
  export ANCHORBOX_RENDER_NAT=1
else
  export ANCHORBOX_RENDER_NAT=0
fi

"$lib/render-nft.sh" >/etc/anchorbox/nftables.conf
nft -f /etc/anchorbox/nftables.conf
