# exitail

*Jack out through a different ghost at a chosen interval.*

Send traffic that devices route through a **tailscale exit node** out a rotating set of **wireguard VPNs** instead of the host's own connection.  Mildly opinionated changes are made to the wireguard config.

- **Only tailscale exit-node traffic** uses the VPN.
- **Kill switch.** If wireguard tunnel is down, exit-node traffic is dropped.
- **Not DNS.** Exit-node clients' DNS lookups are resolved by this host over its own connection, not the VPN. If that matters, give a global nameserver "Use with exit node" in your tailnet's DNS settings (admin console).

## How it works

Two policy-routing rules match packets from the tailscale interface:

| priority | rule | effect |
|---|---|---|
| 99 | iif tailscale0 lookup main suppress_prefixlength 0 | specific local routes (Docker bridges, attached networks) still win |
| 100 | iif tailscale0 lookup 200 | everything else: the tunnel, or a blackhole when none is up |

Config patch removes:
- PreUp, PostUp, PreDown, PostDown, Table, DNS and MTU lines from [Interface] block.

Config patch adds:
- Table = off: tunnel does not change the main routing table.
- MTU = 1280: wg-quick's default of 1420 broke TLS for some exit-node clients.
- PersistentKeepalive = 25 in [Peer], unless set by the config
- PostUp/PreDown hooks: exitail's own, adding and removing the tunnel's route in table 200 and NAT rule.

LAN access is out of scope: rule 99 routes traffic for exit node's LAN locally. Restrict it in the tailnet ACL (autogroup:internet excludes private address space).

## Requirements

- Linux host that is already a tailscale exit node
- systemd, wireguard-tools, iptables, flock, shuf, curl

## Install

Place wireguard configs in /etc/wireguard/. Each .conf there, including existing ones, are patched with exitail's opinions

A tunnel of your own in /etc/wireguard (one you reach the host through, a site link) must be named in IGNORE: exitail then never patches, switches to or stops it. install.sh refuses to run while a config that does not route all traffic is not ignored. IGNORE is remembered by the install, so pass it on every re-install.

```bash
# optional dead-man switch for first run, will undo everything in 5 mins
sudo systemd-run --unit=exitail-deadman --on-active=5min /bin/sh -c '/usr/local/sbin/exitail off'

sudo ./install.sh                     # rotate between wireguard configs every 2h
sudo ROTATE_EVERY=6h ./install.sh     # or another interval
sudo IGNORE="wg0" ./install.sh        # leave wg0.conf alone
sudo MOTD=off ./install.sh            # no login banner

# if it worked, kill the deadman switch
sudo systemctl stop exitail-deadman.timer
```

Original configs saved at \<name\>.conf.bak-\<timestamp\>.

**Adding configs:** copy into /etc/wireguard/. At the next list, use, rotate or timed rotation will patch the new config and adds config to the pool. Every tunnel start (including at boot) also patches first, and a config that cannot be patched is refused.

## Use

```bash
sudo exitail list           # configs, which is running (and its server)
sudo exitail rotate         # random new tunnel
sudo exitail use <name>     # a specific tunnel
journalctl -t exitail       # logs
```

A login banner with the same commands is installed as /etc/update-motd.d/90-exitail, showing the tunnel's exit IP, pulled via https://ifconfig.me with curl bound to the wireguard interface. `MOTD=off ./install.sh` skips it (and removes an earlier one); pass it on every re-install.

## Uninstall

```bash
sudo exitail off            # routing back to normal (a later use/rotate turns the kill switch and timer back on)
sudo ./uninstall.sh         # remove everything, restore the original configs
```

## Layout

```
install.sh, uninstall.sh
bin/exitail        the tool, installed to /usr/local/sbin
systemd/           kill switch at boot, rotation service and timer
motd/90-exitail    login banner
```
