# Threat model

anchorbox reduces accidental direct connections from a development VM. It is a network default for reproducible, region-pinned testing and for keeping a guest from using the workstation's normal route. It is not a sandbox against a hostile root user inside the guest.

## What it holds

- After the early-boot script runs, new guest flows are dropped unless they are loopback, established replies, DHCP to the Lima gateway, or TCP to the single configured proxy.
- IPv6 is disabled with sysctl and dropped by the packet filter. An application cannot prefer IPv6 and walk around the proxy.
- DNS is accepted only on `127.0.0.1`. The stub's upstream session is DNS-over-TCP through the proxy, so a query does not leave as UDP/53 from the guest.
- If the proxy is down, those rules do not grow a second route. Connections fail.
- The Mac's proxy environment is not copied into the guest (`propagateProxyEnv: false`).
- `anchorbox enter` starts from an empty environment, then a login shell inside the guest, so a proxy variable set on the workstation is not forwarded.
- The host home directory is not mounted. A virtiofs mount is off unless the profile sets `HOST_DEV_DIR`, and it is read-only unless `HOST_DEV_WRITABLE=true`.
- Guest port forwards other than SSH are ignored, so a service inside the VM is not published on the Mac by Lima's default forward-everything rule.
- SSH agent forwarding and X11 forwarding are off.

## What it does not hold

- Root inside the guest can flush nftables, restore IPv6, or point resolv.conf somewhere else. The isolated user has no sudo; the Lima user does, because someone has to administer the VM.
- The policy is not enforced by the hypervisor. A guest kernel change is outside the model.
- Traffic that originates on the Mac is untouched. That includes the cloud-image download, the gateway process's own path to its upstream, and every other host application.
- The proxy sees the guest's traffic and can connect onward however it is configured. anchorbox does not audit the gateway config. A gateway rule that sends some destinations "direct" from the proxy host is a property of that config, not of the guest filter. The guest still has only one next hop.
- `networkOpts.hostLoopback: true` lets the guest reach any host service bound to loopback, at `192.168.5.2:<port>`. The guest filter allows only the proxy port. Root in the guest can remove that limit and then talk to other loopback services on the Mac. Do not bind sensitive host services to loopback if that matters, or accept the risk.
- DHCP to the Lima gateway is allowed so the guest keeps its address. That is UDP/67 to `192.168.5.2` and to `255.255.255.255`, not a general UDP permit.
- There is a short interval during the earliest boot, before `cloud-init-local` runs bootcmd, when the filter is not installed. The guest has no address until the network starts, and that start is ordered after bootcmd on Ubuntu cloud images. If bootcmd cannot find iptables or nftables, it takes non-loopback interfaces down instead of continuing with an open network.
- Lima's slirp DNS (usually `192.168.5.3`) resolves on the host, outside the proxy. It is not an allow rule. `anchorbox check` probes it. A guest that is told to use it by a later DHCP or cloud-init write would fail closed (queries dropped) rather than leak, and provisioning tries to stop that write.
- The Lima guest agent is not reachable: inbound TCP other than 22 is dropped. `limactl shell` uses SSH over vsock. Host-to-guest TCP/22 on the slirp NIC remains allowed so SSH still works if vsock is unavailable.
- virtiofs, when enabled, is a file-sharing channel with the host. It is not an egress path, but it is a trust boundary of its own.
- Clock sync to a public NTP server is blocked (UDP/123 is not allowed). The VM clock follows the hypervisor. Timezone is a local setting, not a network check.
- The DNS stub answers SERVFAIL when the proxy is down. That is a failure, not a leak, but a client that treats SERVFAIL as "try another server" still cannot reach another server through the filter.

## Out of scope

Stealing credentials from the gateway config, escaping Lima, or hiding the fact that a proxy is in use are out of scope. The gateway config stays on the machine that runs it, mode `0600`, and is not part of this repository. Profiles name a port and an expected exit address; they are not a place to put upstream passwords.
