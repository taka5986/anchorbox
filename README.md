# anchorbox

Spin up an isolated Lima dev VM on Apple Silicon with all traffic pinned to a single proxy exit — fail-closed, IPv4-only, no leaks.

[![CI](https://github.com/taka5986/anchorbox/actions/workflows/ci.yml/badge.svg)](https://github.com/taka5986/anchorbox/actions/workflows/ci.yml)

A profile is one virtual machine and one allowed next hop. The guest may open TCP to that proxy, and nothing else. If the proxy is down, the guest has no network: there is no direct route and no second proxy. IPv6 is off. DNS is IPv4 and goes through the proxy, not out as UDP/53.

Use it for reproducible development environments, region-pinned testing, a consistent egress address for CI or QA guests, and for keeping a VM from accidentally using the workstation's normal connection.

The Mac's own traffic is not redirected. Lima downloads the cloud image on the host network. Only the guest is pinned.

## Requirements

- macOS on Apple Silicon (the guest is a `vz` virtual machine)
- [Lima](https://lima-vm.io/) 2.3 or newer (`networkOpts.hostLoopback`)
- A local HTTP or SOCKS proxy bound to host loopback, for example mihomo or sing-box
- `bash`. The CLI stays compatible with the bash 3.2 that ships with macOS.

## Install

```bash
git clone https://github.com/taka5986/anchorbox.git
cd anchorbox
export PATH="$PWD/bin:$PATH"
```

Or install the layout under a prefix (the binary finds `lib/` and `share/` next to it):

```bash
make install PREFIX="$HOME/.local"
```

`anchorbox doctor` reports whether the host is a Mac, whether the CPU is Apple Silicon, and whether Lima is new enough.

## Quick start

1. Start a proxy on the Mac that listens on `127.0.0.1:18080` and accepts HTTP CONNECT. A mixed port is ideal: apt speaks HTTP, and the same port can also speak SOCKS.

   Copy an example and edit the placeholders (`203.0.113.10`, `USERNAME`, `PASSWORD`) in a file that stays outside the repository:

   ```bash
   mkdir -p "$HOME/.config/anchorbox/gateway"
   cp share/anchorbox/gateway/mihomo.yaml.example \
     "$HOME/.config/anchorbox/gateway/mihomo.yaml"
   # edit the upstream server, port, and credentials
   ```

2. Install the gateway onto the internal disk and register a LaunchAgent:

   ```bash
   anchorbox gateway install default \
     --bin /path/to/mihomo \
     --config "$HOME/.config/anchorbox/gateway/mihomo.yaml"
   ```

   The binary is copied to `~/.local/share/anchorbox`. launchd often refuses to start a program that lives on an external volume, so the VM may sit on an external SSD while the gateway stays on the internal disk. Logs are `~/Library/Logs/anchorbox/default.out.log` and `.err.log`. For sing-box, add `--args run -c %CONFIG% -D %DIR%`.

3. Create a profile:

   ```bash
   anchorbox init dev
   # edit ~/.config/anchorbox/profiles/dev.env
   ```

   Set `EXPECTED_EXIT_IP` to the IPv4 address the proxy should show (a documentation address such as `203.0.113.10` is only an example). Set `TIMEZONE` to the zone you want inside the guest. To keep the VM on an external disk:

   ```bash
   LIMA_HOME=/Volumes/External/lima
   ```

   Leave `PROXY_HOST` at `192.168.5.2`. That is Lima's gateway, and it is how the guest reaches `127.0.0.1` on the Mac. Do not put `127.0.0.1` there.

4. Create the VM, check it, and enter it. The proxy must already be running.

   ```bash
   anchorbox create dev
   anchorbox check dev
   anchorbox enter dev
   ```

`create` builds a system disk plus a persistent data disk mounted at `/work`. `destroy dev --yes` deletes the VM and keeps the disk. Add `--delete-disk` to remove the disk too.

## Everyday commands

```bash
anchorbox profiles
anchorbox status dev
anchorbox stop dev
anchorbox start dev
anchorbox enter dev -- command
anchorbox enter dev --isolated          # ISOLATED_USER, no sudo
anchorbox apply dev                     # push profile changes into a running VM
anchorbox check dev
anchorbox gateway restart default
anchorbox gateway logs default
```

`enter` is a login shell with a clean environment, so a proxy variable set on the Mac is not forwarded. The guest's own `/etc/profile.d/anchorbox-proxy.sh` sets the pinned proxy.

## Two ways to pin egress

`EGRESS_MODE=explicit` (the default). Programs that honor `http_proxy`, `https_proxy`, and `all_proxy` use the proxy. Programs that open their own sockets get a dropped packet. This is the mode to prefer: the failure is obvious, and there is no redirect in front of it.

`EGRESS_MODE=transparent`. `redsocks` redirects TCP through the same proxy, so tools that ignore the environment still cannot connect directly. UDP other than DHCP stays blocked, including QUIC. The redirect is installed only while `redsocks` is running; the drop policy is installed either way.

In both modes the packet filter is the guarantee. See [docs/architecture.md](docs/architecture.md) for the rule list, the DNS stub, and why apt wants an HTTP proxy on first boot.

## What `check` reports

`anchorbox check <profile>` fails the run if any of these are wrong:

- the host gateway accepts TCP on `HOST_PROXY_ADDR:PROXY_PORT`
- IPv6 is disabled and the guest has no global IPv6 address
- the firewall is default-drop and names only the configured proxy
- `resolv.conf` points at `127.0.0.1`
- a direct TCP connection to `DIRECT_PROBE_IP` fails
- a direct DNS query fails, a query to Lima's slirp DNS fails, and a query through the local stub succeeds
- the address returned by `IP_ECHO_URL` equals `EXPECTED_EXIT_IP` when you set it

Stop the gateway and run `anchorbox check <profile> --expect-offline` to see the outage case: direct access still blocked, exit unreachable. The command does not stop the gateway for you, because another profile may be using it.

## Multiple profiles

Each profile is its own instance, data disk, and proxy port. Two VMs can share one gateway or use two gateways on two ports. `anchorbox init qa` and a different `PROXY_PORT` is enough.

## Documentation

- [Architecture](docs/architecture.md)
- [Threat model](docs/threat-model.md)
- [Configuration](docs/configuration.md)
- [Troubleshooting](docs/troubleshooting.md)

## Development

The tests run on Linux. They do not need a Mac or Lima: rendering, config parsing, nftables syntax, the DNS stub, and a fake `limactl` are enough.

```bash
make check
```

That is shellcheck plus `tests/run.sh`. GitHub Actions runs it on pushes to `master`.

## License

MIT. Copyright (c) 2026 taka5986. See [LICENSE](LICENSE).

## 中文说明

anchorbox 在 Apple Silicon 上用 Lima 拉起一台隔离的开发虚拟机，并把这台虚拟机的全部出站流量固定到一个代理出口。默认拒绝、只走 IPv4、不泄漏。代理一停，虚拟机就没有网络：不会退回直连，也不会改走另一个代理。

适合可复现的开发环境、按地区固定出口的测试、让 CI 或 QA 虚拟机的出口地址保持一致，以及避免虚拟机意外使用工作站自己的网络连接。

Mac 本机的流量不会被改道。Lima 下载云镜像走的是主机网络。被固定的只有虚拟机内部发起的连接。

### 环境

- Apple Silicon 上的 macOS（虚拟机类型是 `vz`）
- [Lima](https://lima-vm.io/) 2.3 或更新（需要 `networkOpts.hostLoopback`）
- 一个监听在主机回环地址上的 HTTP 或 SOCKS 代理，例如 mihomo 或 sing-box
- `bash`。命令行兼容 macOS 自带的 bash 3.2

### 安装

```bash
git clone https://github.com/taka5986/anchorbox.git
cd anchorbox
export PATH="$PWD/bin:$PATH"
```

也可以安装到指定前缀。可执行文件会到相邻的 `lib/` 和 `share/` 里找资源：

```bash
make install PREFIX="$HOME/.local"
```

`anchorbox doctor` 会检查是不是 macOS、是不是 Apple Silicon，以及 Lima 版本够不够。

### 快速开始

1. 在 Mac 上启动代理，监听 `127.0.0.1:18080`，并接受 HTTP CONNECT。混合端口最省事：apt 只认 HTTP 代理，同一个端口也可以同时提供 SOCKS。

   把示例拷出来再改。`203.0.113.10`、`USERNAME`、`PASSWORD` 都是占位符，真正的配置放在仓库外面：

   ```bash
   mkdir -p "$HOME/.config/anchorbox/gateway"
   cp share/anchorbox/gateway/mihomo.yaml.example \
     "$HOME/.config/anchorbox/gateway/mihomo.yaml"
   ```

2. 把网关安装到内置磁盘，并注册 LaunchAgent：

   ```bash
   anchorbox gateway install default \
     --bin /path/to/mihomo \
     --config "$HOME/.config/anchorbox/gateway/mihomo.yaml"
   ```

   二进制会被复制到 `~/.local/share/anchorbox`。launchd 经常无法启动放在外置磁盘上的程序，所以虚拟机可以放在外置 SSD 上，网关仍留在内置磁盘。日志在 `~/Library/Logs/anchorbox/default.out.log` 和 `.err.log`。sing-box 请加上 `--args run -c %CONFIG% -D %DIR%`。

3. 建立配置档：

   ```bash
   anchorbox init dev
   ```

   编辑 `~/.config/anchorbox/profiles/dev.env`。把 `EXPECTED_EXIT_IP` 设成你期望代理显示的 IPv4 地址（`203.0.113.10` 只是文档示例）。`TIMEZONE` 是虚拟机里的时区。虚拟机要放在外置磁盘时写：

   ```bash
   LIMA_HOME=/Volumes/External/lima
   ```

   `PROXY_HOST` 保持 `192.168.5.2`。这是 Lima 的主机网关，虚拟机靠它访问 Mac 上的 `127.0.0.1`。不要写成 `127.0.0.1`，那是虚拟机自己。

4. 创建虚拟机、检查、进入。创建之前代理必须已经在监听。

   ```bash
   anchorbox create dev
   anchorbox check dev
   anchorbox enter dev
   ```

`create` 会准备系统盘，以及挂到 `/work` 的持久数据盘。`destroy dev --yes` 删除虚拟机但保留数据盘。加上 `--delete-disk` 才会删掉数据盘。

### 常用命令

```bash
anchorbox profiles
anchorbox status dev
anchorbox stop dev
anchorbox start dev
anchorbox enter dev -- command
anchorbox enter dev --isolated          # 使用 ISOLATED_USER，没有 sudo
anchorbox apply dev                     # 把配置变更推进正在运行的虚拟机
anchorbox check dev
anchorbox gateway restart default
anchorbox gateway logs default
```

`enter` 是一个干净环境里的登录 shell，Mac 上的代理变量不会被带进去。虚拟机自己的 `/etc/profile.d/anchorbox-proxy.sh` 会设置被固定的那个代理。

### 两种出口模式

`EGRESS_MODE=explicit`（默认）。遵守 `http_proxy`、`https_proxy`、`all_proxy` 的程序走代理。自己随便建连接的程序会被丢包。优先用这个模式：失败原因清楚，前面没有一层重定向。

`EGRESS_MODE=transparent`。`redsocks` 把 TCP 重定向到同一个代理，不看环境变量的程序也无法直连。除了 DHCP，其他 UDP（包括 QUIC）仍然被丢弃。只有 `redsocks` 在运行时才会安装重定向；丢弃策略无论哪种模式都会安装。

两种模式真正起保证作用的都是包过滤，不是重定向。规则、DNS 桩，以及为什么第一次启动时 apt 需要 HTTP 代理，写在 [docs/architecture.md](docs/architecture.md)。

### 检查项

`anchorbox check <配置名>` 在下面任何一项不对时失败：

- 主机上 `HOST_PROXY_ADDR:PROXY_PORT` 能连上
- IPv6 已关闭，而且没有全局 IPv6 地址
- 防火墙默认丢弃，并且只放行配置的那个代理
- `resolv.conf` 只指向 `127.0.0.1`
- 到 `DIRECT_PROBE_IP` 的直接 TCP 失败
- 直接的 DNS 查询失败，到 Lima slirp DNS 的查询失败，经本地 DNS 桩的查询成功
- 设置了 `EXPECTED_EXIT_IP` 时，`IP_ECHO_URL` 返回的地址必须和它一致

先停掉网关，再运行 `anchorbox check <配置名> --expect-offline`，用来确认断网时的行为：直连仍然被拦，出口地址拿不到。这个命令不会替你停网关，因为别的配置档可能还在用它。

### 多个配置档

每个配置档是一台虚拟机、一块数据盘、一个代理端口。两台虚拟机可以共用一个网关，也可以各用一个端口。`anchorbox init qa` 再改一个 `PROXY_PORT` 即可。

### 文档

- [结构说明](docs/architecture.md)
- [威胁模型](docs/threat-model.md)
- [配置项](docs/configuration.md)
- [排错](docs/troubleshooting.md)

### 开发

测试在 Linux 上运行，不需要 Mac，也不需要真的 Lima。覆盖配置解析、YAML 渲染、nftables 语法、DNS 桩，以及一个假的 `limactl`。

```bash
make check
```

这会跑 shellcheck 和 `tests/run.sh`。GitHub Actions 会在推送到 `master` 时执行同一套检查。

### 许可证

MIT。Copyright (c) 2026 taka5986。见 [LICENSE](LICENSE)。
