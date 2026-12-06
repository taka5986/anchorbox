# Troubleshooting

## The first boot has no network and the log says interfaces were taken down

The cloud image has neither iptables nor nftables, so the early-boot script refused to leave the slirp NIC up. Use an image that ships iptables (the Ubuntu 24.04 cloud image does) or install those tools into the image before first boot. There is no later apt step that can fetch them until a filter exists, and apt is not allowed to fetch them directly.

## The VM has no network

That is the fail-closed state when the proxy is down, or when the guest cannot reach it.

1. On the Mac, `anchorbox gateway status <name>` and `anchorbox gateway logs <name>`. The process should be listening on `127.0.0.1` and the profile's `PROXY_PORT` (the examples use `18080`).
2. `PROXY_HOST` inside the guest must be the Lima gateway, usually `192.168.5.2`. `127.0.0.1` in the guest is the guest, and the profile loader rejects it.
3. The instance needs Lima 2.3 or newer so `networkOpts.hostLoopback` is honored. `anchorbox doctor` reports the version.
4. Inside the guest, `nft list table inet anchorbox` (or `iptables -S ANCHORBOX`) should name that host and port, with a drop policy.
5. `anchorbox check <profile> --expect-offline` after you stop the gateway should report direct TCP blocked and the exit unreachable. Start the gateway again and `anchorbox check <profile>` should report the exit address.

## launchd will not start the gateway

`launchctl bootstrap` often fails when the program or its interpreter lives on an external volume, or when macOS has quarantined a downloaded binary.

- `anchorbox gateway install` copies the binary and the config to `~/.local/share/anchorbox` (override with `ANCHORBOX_DATA_DIR`, but keep that path on the internal disk). The plist points at the copy.
- If the binary was downloaded, clear the quarantine bit on the copy: `xattr -d com.apple.quarantine ~/.local/share/anchorbox/gateways/<name>/bin/*`
- Logs: `~/Library/Logs/anchorbox/<name>.out.log` and `.err.log`.
- `KeepAlive` restarts a crashing process. A bad config will loop; read the log, fix the private config, and `anchorbox gateway restart <name>`.
- Arguments default to mihomo (`-d` directory, `-f` config). sing-box needs `--args run -c %CONFIG% -D %DIR%` at install time.

## apt or the first boot cannot download packages

The guest can install packages only through the proxy.

- Use `PROXY_SCHEME=http`. A mixed port that also speaks SOCKS is still `http` for this setting. apt does not speak SOCKS, and in explicit mode nothing redirects it.
- The proxy has to be up before `anchorbox create`. The early-boot filter is already dropping direct connections when apt runs.
- In transparent mode, `redsocks` is installed through that same HTTP proxy. If the package install fails, TCP is still filtered and simply not redirected; fix apt, then `anchorbox apply <profile>`.

## DNS does not resolve

- `systemctl status anchorbox-dns` inside the guest. The unit runs `dns-forwarder.py` as root so it can bind port 53.
- `/etc/resolv.conf` should be a regular file containing `nameserver 127.0.0.1`, not a symlink to `systemd-resolved`. Provisioning masks `systemd-resolved` and tries to set the immutable attribute.
- A query to `1.1.1.1` (or whatever `DIRECT_PROBE_IP` is) must time out. A query to `127.0.0.1` must go through the proxy. If the stub is up and the proxy is down, you get SERVFAIL.
- `DNS_SERVER` is reached as DNS-over-TCP via the proxy. The proxy has to allow CONNECT to port 53.

## `check` says the exit address does not match

`IP_ECHO_URL` must return the address as plain text (the default, `https://api.ipify.org`, does). Set `EXPECTED_EXIT_IP` to the address you intend the proxy to show, for example a documentation address you have replaced with the real exit. If `EXPECTED_EXIT_IP` is empty, check prints the address it saw and skips the comparison.

A mismatch with direct TCP still blocked means the guest is pinned, but pinned to a different exit than the one you wrote down. Fix the gateway's upstream, not the guest filter.

## IPv6 programs fail

Expected. IPv6 is disabled and dropped. Clients need an IPv4 path. QUIC (UDP/443) is also dropped; HTTP/3 clients should fall back to TCP.

## The clock looks wrong

Public NTP is blocked. The guest clock comes from the hypervisor. `TIMEZONE` only selects a zoneinfo name (and `anchorbox` asks Lima to set the same zone). `LOCALE`, when set, is generated inside the guest and written to `/etc/default/locale`.

## `limactl shell` stops working after provisioning

The filter allows inbound TCP/22 and outbound established traffic so SSH replies can leave. If a future change drops that, `anchorbox enter` will hang. Recovery is `anchorbox stop` and, if the guest cannot be opened at all, `anchorbox destroy <profile> --yes` (the data disk is kept unless you pass `--delete-disk`) followed by `anchorbox create`.

## Changing the proxy port did not stick

`anchorbox apply` refreshes `/etc/anchorbox/egress.env`, the scripts, and the live firewall. The cloud-init boot script that runs even earlier was copied into the instance at create time. Recreate the VM after changing `PROXY_HOST` or `PROXY_PORT`.

## LIMA_HOME on an external disk looks empty

If the volume was not mounted, an earlier tool may have created a plain directory on the internal disk at that path. anchorbox refuses to `mkdir` a `LIMA_HOME` under `/Volumes/<name>` unless that volume is mounted. Mount the disk first, then `anchorbox create`.

The gateway still must not live on that volume. VM files and the launchd binary are separate on purpose.

## Lima asks questions or edits the YAML

Create and start pass `--tty=false` so Lima does not open an editor. If you run `limactl` yourself, pass the same flag or answer the prompts.

## doctor

`anchorbox doctor` checks for macOS, Apple Silicon, Lima 2.3 or newer, and writable config and data directories. `create` is refused on other operating systems unless `ANCHORBOX_ALLOW_NON_DARWIN=1`, which exists for the test suite.
