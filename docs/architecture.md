# Architecture

anchorbox is a host CLI plus a guest firewall. The host is macOS on Apple Silicon. The guest is an Ubuntu Lima VM. One named profile is one VM, one data disk, and one allowed proxy endpoint.

```
macOS
  launchd
    ~/.local/share/anchorbox/gateways/<name>/bin/...
    listens on 127.0.0.1:18080
         ^
         |  Lima host gateway 192.168.5.2  (networkOpts.hostLoopback)
         |
  Lima vz VM                         optional virtiofs
    nftables / iptables  --------->  /mnt/host-dev
    default-drop egress
    DNS stub 127.0.0.1:53
    /work   (additional disk)
```

The host's own traffic is not pinned. Lima downloads the cloud image on the host network. Only sockets that originate inside the guest are forced through the proxy.

## Why the guest reaches 192.168.5.2

Lima's user-mode network uses 192.168.5.2 as the host gateway. With `networkOpts.hostLoopback: true` (Lima 2.3+), a connection from the guest to `192.168.5.2:<port>` is delivered to a service bound to `127.0.0.1:<port>` on the Mac. The profile's `PROXY_HOST` is therefore `192.168.5.2`, not `127.0.0.1`. Inside the guest, `127.0.0.1` is the guest itself.

`HOST_PROXY_ADDR` (default `127.0.0.1`) is only used by `anchorbox check` on the Mac, to see whether the gateway process is listening.

## Fail-closed filter

Two layers, same policy. IPv6 is dropped before any accept rule, including established traffic. The state match is `established` only, so a conntrack helper cannot mark a new flow as related and skip the proxy.

1. Cloud-init `bootcmd` (Lima `mode: boot`) runs in `cloud-init-local`, before `network-pre`. It disables IPv6 and installs the iptables chains. Output policy is DROP. Allowed: loopback, established flows (so SSH replies work), TCP to `PROXY_HOST:PROXY_PORT`, and DHCP (UDP/67) to the Lima gateway and to the broadcast address. UDP/53 and TCP/53 are not allowed, including to Lima's slirp resolver (usually `192.168.5.3`) and to the gateway itself. If the image has no iptables, the same policy is loaded with nftables. If neither tool exists, non-loopback interfaces are taken down and the boot script fails.
2. After provisioning, the same iptables chain stays, and nftables table `inet anchorbox` repeats the policy. `anchorbox-firewall.service` is wanted by `network-pre.target`, so a later boot applies it before the network even if bootcmd is skipped.

`hostResolver.enabled` is false, so Lima does not point the guest at `192.168.5.3`. That address still answers from the host network if something can reach it. The filter is what stops that. Port forwards other than SSH are ignored, and SSH itself is `overVsock`, so management does not need a guest-initiated connection. Inbound TCP other than port 22 is dropped, which includes Lima's guest agent socket.

If the proxy process is down, the only permitted remote TCP destination still refuses connections. Nothing falls back to a direct route or to a second proxy. A TCP session that was already established to the proxy ends when the proxy closes it; the established rule does not let that session change destination. New direct connections still hit the drop rule.

The early-boot script is baked into the instance when it is created. `anchorbox apply` updates the copies under `/usr/local/lib/anchorbox` and `/etc/anchorbox/egress.env` on a running VM. Recreate the VM when `PROXY_HOST` or `PROXY_PORT` changes, so the early-boot copy matches.

## DNS

Direct UDP/53 and TCP/53 are not in the allow list, so DNS-over-HTTPS is also just TCP to somewhere other than the proxy: dropped in explicit mode, redirected through the proxy in transparent mode. DNS-over-QUIC is UDP and is dropped. `systemd-resolved` is masked. systemd-networkd is told `UseDNS=false` and `UseNTP=false`. cloud-init is told not to manage `resolv.conf`. `/etc/resolv.conf` lists only `127.0.0.1`, is made immutable when `chattr` exists, and a path unit rewrites it if DHCP replaces it.

`dns-forwarder.py` listens on that address and opens DNS-over-TCP to `DNS_SERVER:53` through the proxy (HTTP CONNECT or SOCKS5). The resolver connection itself is just another TCP session to the one allowed endpoint, so it dies with the proxy.

## Egress modes

`EGRESS_MODE=explicit` (default). `/etc/environment`, `/etc/profile.d/anchorbox-proxy.sh`, systemd's `DefaultEnvironment`, and apt's proxy file publish `http_proxy`, `https_proxy`, and `all_proxy`. Programs that ignore those variables cannot connect. That is the point of the mode: a stray client cannot open its own socket to the internet.

`EGRESS_MODE=transparent`. `redsocks` listens on `REDSOCKS_PORT` and turns intercepted TCP into a CONNECT (or a SOCKS5 connect) to the pinned proxy. nftables (or iptables, if `nft` is not installed yet) redirects TCP except loopback, the Lima subnet, and the proxy's own port. UDP other than DHCP stays blocked, so QUIC does not leave the guest; clients fall back to TCP or fail. The redirect is installed only while `redsocks` is running. If it is not, the filter still drops direct TCP.

Trade-off: explicit mode is easier to reason about and has fewer moving parts. Transparent mode catches tools that do not honor proxy variables, but it depends on conntrack's original-destination lookup and it breaks UDP-only protocols on purpose. Both modes are fail-closed. The filter, not the redirect, is the guarantee.

`PROXY_SCHEME=http` is the right first-boot choice. apt speaks HTTP proxies and does not speak SOCKS. A mixed inbound (what mihomo calls `mixed-port`, or sing-box `mixed`) accepts HTTP CONNECT, so set `PROXY_SCHEME=http` even if the same port also speaks SOCKS.

## Proxy environment and first boot

`propagateProxyEnv` is false, so a proxy exported in the Mac's shell is not copied into the guest. The instance `env:` block and the guest files name the Lima gateway explicitly.

Cloud-init's early boot script writes `/etc/apt/apt.conf.d/99anchorbox-proxy` before Lima installs its own packages, and the filter is already in place. apt talks to the proxy by IP, so it does not need a working local resolver during that first install. The DNS stub is started after that, then the firewall is applied again so nftables and, in transparent mode, the redirect are loaded.

## Disks and mounts

`disk` is the system disk. `DATA_DISK_NAME` / `DATA_DISK_SIZE` is a Lima additional disk mounted at `WORK_DIR` (default `/work`). `anchorbox destroy --yes` deletes the VM and keeps the disk. `--delete-disk` removes it.

`LIMA_HOME` can point at an external volume. The CLI refuses a `/Volumes/...` path when that volume is not mounted, so a VM is not accidentally created on the internal disk underneath the mount point.

`HOST_DEV_DIR` is an optional virtiofs mount at `HOST_DEV_MOUNT` (default `/mnt/host-dev`), read-only unless `HOST_DEV_WRITABLE=true`. It requires `VM_TYPE=vz`. The host home directory is not mounted.

## Entering the VM

`anchorbox enter` runs `limactl shell` as the Lima user inside `env -i` and a login shell, so `/etc/profile.d/anchorbox-proxy.sh` is read and the Mac's environment is not forwarded.

`ISOLATED_USER` is an optional user with no sudo and a home on the data disk. `anchorbox enter <profile> --isolated` opens a login shell as that user. It is a separate uid, not a second network namespace: a second namespace would need its own copy of the filter and would be easy to get wrong. The filter is global in the guest. Root in the guest can still change it; the isolated user cannot.

## Gateway process

`anchorbox gateway install` copies the binary and the config into `ANCHORBOX_DATA_DIR` (default `~/.local/share/anchorbox/gateways/<name>/`) and writes a LaunchAgent:

- `RunAtLoad` and `KeepAlive`
- logs in `~/Library/Logs/anchorbox/<name>.out.log` and `.err.log`
- label `dev.anchorbox.gateway.<name>`

launchd starts the copy on the internal disk. A binary that stays on an external volume is a common reason for `launchctl bootstrap` to fail; the install path exists to avoid that. The plist template's program arguments default to mihomo's `-d %DIR% -f %CONFIG%`. Pass `--args` for sing-box, for example `--args run -c %CONFIG% -D %DIR%`.

## What `check` measures

On the host it opens a TCP connection to `HOST_PROXY_ADDR:PROXY_PORT`. In the guest it checks:

- IPv6 sysctl is 1 and no global IPv6 address is configured
- the firewall policy is drop and names the proxy
- `/etc/resolv.conf` has only `127.0.0.1`
- a TCP connection to `DIRECT_PROBE_IP:443` fails
- a DNS query to `DIRECT_PROBE_IP` fails, and a query to `127.0.0.1` succeeds
- an IPv6 connect fails
- the body of `IP_ECHO_URL`, fetched with the proxy variables set, equals `EXPECTED_EXIT_IP` when that is set

`--expect-offline` inverts the exit and host-proxy expectations. Stop the gateway yourself first; the command does not stop it, because another profile may share the process. The passing shape is: direct TCP still blocked, exit unreachable.
