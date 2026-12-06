# Configuration

Profiles are KEY=VALUE files. They are parsed, not executed. A value is either a single token or a single- or double-quoted string. `$`, backticks, and backslashes are rejected so a profile cannot expand or run anything on the host.

```
~/.config/anchorbox/defaults.env          optional, applied to every profile
~/.config/anchorbox/profiles/<name>.env   one VM
```

Override the directory with `ANCHORBOX_CONFIG_DIR`. `anchorbox init <name>` copies `share/anchorbox/profiles/dev.env.example`.

| Key | Default | Meaning |
| --- | --- | --- |
| `LIMA_HOME` | `~/.lima`, or the `LIMA_HOME` environment variable | Where Lima stores the instance. May be an external volume. |
| `INSTANCE_NAME` | `anchorbox-<profile>` | `limactl` instance name. |
| `VM_TYPE` | `vz` | `vz` on Apple Silicon. `qemu` is accepted and warned about. |
| `ARCH` | `aarch64` | Guest architecture. `x86_64` selects the amd64 cloud image when `IMAGE_URL` is left empty. |
| `IMAGE_URL` | Ubuntu 24.04 cloud image for `ARCH` | `limactl` downloads this on the host. |
| `CPUS` | `4` | Guest CPUs. |
| `MEMORY` | `8GiB` | Guest memory. `MiB`, `GiB`, or `TiB`. |
| `DISK` | `40GiB` | System disk. |
| `DATA_DISK_NAME` | `anchorbox-<profile>-data` | Lima additional disk name. |
| `DATA_DISK_SIZE` | `100GiB` | Size passed to `limactl disk create`. |
| `WORK_DIR` | `/work` | Mount point of the data disk inside the guest. |
| `HOST_DEV_DIR` | empty | Host directory to mount with virtiofs. Requires `VM_TYPE=vz`. |
| `HOST_DEV_MOUNT` | `/mnt/host-dev` | Guest path for that mount. Must differ from `WORK_DIR`. |
| `HOST_DEV_WRITABLE` | `false` | `true` or `false`. |
| `ROSETTA` | `false` | `true` enables Rosetta in the vz VM. Requires `VM_TYPE=vz`. |
| `PROXY_HOST` | `192.168.5.2` | Address the guest uses for the proxy. Not a loopback address. |
| `PROXY_PORT` | `18080` | TCP port of that proxy. Not 22. |
| `PROXY_SCHEME` | `http` | `http` or `socks5`. Prefer `http` for first boot. |
| `HOST_PROXY_ADDR` | `127.0.0.1` | Where `anchorbox check` probes the gateway on the Mac. |
| `LIMA_GATEWAY` | `192.168.5.2` | DHCP is allowed only toward this address and the broadcast address. |
| `EGRESS_MODE` | `explicit` | `explicit` or `transparent`. See the architecture doc. |
| `DNS_SERVER` | `1.1.1.1` | Resolver the stub dials, via the proxy, on TCP/53. |
| `REDSOCKS_PORT` | `12345` | Local redirect port in transparent mode. Must differ from `PROXY_PORT`. |
| `NO_PROXY_EXTRA` | empty | Comma-separated names appended to `localhost,127.0.0.1,192.168.5.0/24`. |
| `IP_ECHO_URL` | `https://api.ipify.org` | Plain-text IPv4 echo used by `anchorbox check`. |
| `EXPECTED_EXIT_IP` | empty | When set, `check` fails if the echo URL returns something else. |
| `DIRECT_PROBE_IP` | `1.1.1.1` | Address used to prove direct TCP and direct DNS are blocked. |
| `TIMEZONE` | `UTC` | Zoneinfo name, also passed to Lima. |
| `LOCALE` | empty | For example `en_US.UTF-8`. Generated inside the guest when set. |
| `ISOLATED_USER` | empty | Unprivileged user on the data disk. `enter --isolated` uses it. |
| `GATEWAY` | empty | Name of a gateway installed on the host. Recorded in `status`; not required to boot. |

Paths accept a leading `~`. They reject quotes, backticks, `$`, and XML-sensitive characters because the same strings are written into YAML and LaunchAgent plists.

Gateway install arguments are a separate file, mode `0600`, under the data directory. Placeholders in `--args` are `%BIN%`, `%DIR%`, and `%CONFIG%`. Tokens are restricted to a short safe alphabet; there is no shell involved.

Rendered files for a profile, including the Lima YAML, the guest env file, the iptables script, and the nftables ruleset, are written to `ANCHORBOX_STATE_DIR/profiles/<name>/` (default `~/.local/state/anchorbox`). They are generated. Edit the profile and render or apply again.
