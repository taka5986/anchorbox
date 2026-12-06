#!/bin/sh
# Point resolv.conf at the loopback DNS stub and try to keep it there.
# shellcheck shell=sh

set -eu

tmp=/etc/resolv.conf.anchorbox
printf 'nameserver 127.0.0.1\noptions timeout:2 attempts:2\n' >"$tmp"
if command -v chattr >/dev/null 2>&1; then
  chattr -i /etc/resolv.conf 2>/dev/null || true
fi
if [ -L /etc/resolv.conf ] || [ ! -e /etc/resolv.conf ]; then
  rm -f /etc/resolv.conf
fi
mv "$tmp" /etc/resolv.conf
chmod 644 /etc/resolv.conf
if command -v chattr >/dev/null 2>&1; then
  chattr +i /etc/resolv.conf 2>/dev/null || true
fi
