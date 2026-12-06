#!/bin/sh
# Point resolv.conf at the loopback DNS stub and try to keep it there.
# Idempotent: a matching file is not rewritten, so a path unit watching it
# does not loop. shellcheck shell=sh

set -eu

want='nameserver 127.0.0.1
options timeout:2 attempts:2
'
current=""
if [ -f /etc/resolv.conf ] && [ ! -L /etc/resolv.conf ]; then
  current=$(cat /etc/resolv.conf 2>/dev/null || true)
fi

if [ "$current" != "$want" ]; then
  tmp=/etc/resolv.conf.anchorbox
  printf '%s' "$want" >"$tmp"
  if command -v chattr >/dev/null 2>&1; then
    chattr -i /etc/resolv.conf 2>/dev/null || true
  fi
  if [ -L /etc/resolv.conf ] || [ ! -e /etc/resolv.conf ]; then
    rm -f /etc/resolv.conf
  fi
  mv "$tmp" /etc/resolv.conf
  chmod 644 /etc/resolv.conf
fi

if command -v chattr >/dev/null 2>&1; then
  chattr +i /etc/resolv.conf 2>/dev/null || true
fi
