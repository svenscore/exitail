#!/bin/sh
# Install exitail on this host: patch EVERY WireGuard config in
# $WG_DIR, start one, and rotate to a random other one on a timer.
#
#   sudo ./install.sh                     patch all, keep the running one (or start the first)
#   sudo ./install.sh <name>              patch all, switch to <name> (file name without .conf)
#   sudo ROTATE_EVERY=2h ./install.sh     rotation interval (default 2h; "off" disables)
#   sudo MTU=1380 ./install.sh            tunnel MTU (default 1280; see normalized() in bin/exitail)
#   sudo IGNORE="wg0 wg1" ./install.sh    configs in $WG_DIR that are not exitail's: never patched, switched to or stopped
#   sudo MOTD=off ./install.sh            no login banner (removes one an earlier install put there)
#
# Afterwards:  sudo exitail list | rotate | use <name>
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
WG_DIR=${WG_DIR:-/etc/wireguard}
ROTATE_EVERY=${ROTATE_EVERY:-2h}
MTU=${MTU:-1280}
EXITAIL=/usr/local/sbin/exitail   # by path: sudo's PATH may not have /usr/local/sbin
IGNORE=${IGNORE:-}
MOTD=${MOTD:-on}
DRY=${DRY:-}   # DRY=1: only check and patch configs under $WG_DIR (for testing)
# Both end up in files run as root: accept nothing but what they should be.
# Not grep alone: it matches line by line, so a value with a newline in it would pass.
case $MOTD in on|off) ;; *) echo "MOTD must be on or off" >&2; exit 1 ;; esac
case $MTU in [0-9][0-9][0-9][0-9]) ;; *) echo "MTU must be a number like 1280" >&2; exit 1 ;; esac
case $ROTATE_EVERY in ''|*[!a-z0-9' ']*) false ;; esac && printf '%s\n' "$ROTATE_EVERY" | grep -Eq '^(off|[0-9]+(ms|s|min|h|d|w)?( [0-9]+(ms|s|min|h|d|w)?)*)$' ||
  { echo "ROTATE_EVERY must be a systemd time span like 2h or 1h 30min, or off" >&2; exit 1; }
set -f; ig=""   # no globbing while splitting; rebuilt from its words, so no newline or tab survives
for n in $IGNORE; do
  sh "$HERE/bin/exitail" valid "$n" 2>/dev/null ||
    { echo "IGNORE must be config names separated by spaces (not: $n)" >&2; exit 1; }
  ig="$ig $n"
done
set +f; IGNORE=${ig# }
ignored() { case " $IGNORE " in *" $1 "*) return 0 ;; esac; return 1; }
# Does some [Peer] route all IPv4 traffic (0.0.0.0/0, or both halves of it)? Keys
# are read as wg-quick reads them; see normalized() in bin/exitail.
routes_all() {
  awk '
    { k = $0; sub(/#.*/, "", k); v = k; sub(/=.*/, "", k); gsub(/^[[:space:]]+|[[:space:]]+$/, "", k); k = tolower(k) }
    k ~ /^\[/ { peer = (k == "[peer]"); lo = hi = 0; next }
    peer && k == "allowedips" {
      sub(/^[^=]*=/, "", v); gsub(/[[:space:]]/, "", v)
      m = split(v, ip, ",")
      for (i = 1; i <= m; i++) {
        if (ip[i] == "0.0.0.0/0") ok = 1
        if (ip[i] == "0.0.0.0/1") lo = 1
        if (ip[i] == "128.0.0.0/1") hi = 1
      }
      if (lo && hi) ok = 1
    }
    END { exit !ok }' "$1"
}

if [ -z "$DRY" ]; then
  [ "$(id -u)" = 0 ] || { echo "run as root (sudo)" >&2; exit 1; }
  for c in wg wg-quick ip iptables tailscale flock shuf; do
    command -v $c >/dev/null || { echo "missing: $c (apt install wireguard-tools iptables)" >&2; exit 1; }
  done
fi

# wg-quick uses the file name as the interface name: check every file first.
# A config that does not route everything is somebody's own tunnel (a way in to
# this host, a site link): in the pool it would be rotated into and then stopped.
# This only ever refuses an install; nothing at runtime depends on it.
n_conf=0; bad=""; split=""
for f in "$WG_DIR"/*.conf; do
  [ -f "$f" ] || continue
  n_conf=$((n_conf + 1))
  n=$(basename "$f" .conf)
  sh "$HERE/bin/exitail" valid "$n" || { bad=1; continue; }   # prints what to rename
  ignored "$n" || routes_all "$f" || split="$split $n"
done
[ $n_conf -gt 0 ] || { echo "no .conf files in $WG_DIR" >&2; exit 1; }
for n in $split; do
  echo "$n.conf does not route all traffic, so exitail would rotate into it and stop it. Move it out of $WG_DIR, or re-run with IGNORE=\"${IGNORE:+$IGNORE }${split# }\"." >&2
done
[ -z "$bad$split" ] || exit 1

# An ignored config that an earlier install patched goes back to its original
# (as uninstall.sh does it). Never restarted here: the admin may be connected through it.
for n in $IGNORE; do
  f="$WG_DIR/$n.conf"
  [ -f "$f" ] && grep -Fq "$EXITAIL" "$f" || continue
  orig=$(ls "$f".bak-* 2>/dev/null | sort | tail -n1)
  if [ -n "$orig" ]; then cp -p "$orig" "$f"; echo "restored $n.conf; restart wg-quick@$n when you are not connected through it"
  else echo "no backup for $n.conf; left as is" >&2; fi
done

SETTLE=0 MTU=$MTU IGNORE=$IGNORE WG_DIR=$WG_DIR LOCK=${LOCK:-/run/exitail.lock} sh "$HERE/bin/exitail" patch
[ -n "$DRY" ] && exit 0

# New configs dropped in later get this MTU, and every later run this IGNORE, too.
# Written aside and moved into place: a timed rotate may be running the old one.
sed -e "s/^MTU=\${MTU:-[0-9]*}/MTU=\${MTU:-$MTU}/" -e "s/^IGNORE=\${IGNORE:-}/IGNORE=\${IGNORE:-$IGNORE}/" "$HERE/bin/exitail" > /usr/local/sbin/exitail.new
chmod 755 /usr/local/sbin/exitail.new
mv /usr/local/sbin/exitail.new /usr/local/sbin/exitail
install -m 644 "$HERE/systemd/exitail-killswitch.service" /etc/systemd/system/
install -m 644 "$HERE/systemd/exitail-rotate.service" /etc/systemd/system/
sed "s/@ROTATE_EVERY@/$ROTATE_EVERY/g" "$HERE/systemd/exitail-rotate.timer" > /etc/systemd/system/exitail-rotate.timer
chmod 644 /etc/systemd/system/exitail-rotate.timer
if [ "$MOTD" = off ]; then rm -f /etc/update-motd.d/90-exitail
elif [ -d /etc/update-motd.d ]; then install -m 755 "$HERE/motd/90-exitail" /etc/update-motd.d/90-exitail; fi
# Every start of a tunnel (boot, manual restart) patches first and refuses an unpatched config.
mkdir -p /etc/systemd/system/wg-quick@.service.d
printf '[Service]\nExecStartPre=/usr/local/sbin/exitail prestart %%i\n' > /etc/systemd/system/wg-quick@.service.d/exitail.conf
chmod 644 /etc/systemd/system/wg-quick@.service.d/exitail.conf
systemctl daemon-reload
systemctl enable --now exitail-killswitch.service

# A tunnel whose config was deleted or replaced keeps running, unmanaged
# (two were up at once on 2026-10-15). Take it down -- but only if it carries
# what `exitail up` added: other WireGuard interfaces on this host are not ours.
for i in $(wg show interfaces); do
  [ -f "$WG_DIR/$i.conf" ] && continue
  $EXITAIL routed "$i" ||
    iptables -t nat -C POSTROUTING -o "$i" -j MASQUERADE 2>/dev/null || continue
  systemctl disable --now "wg-quick@$i" 2>/dev/null || true
  $EXITAIL down "$i"; ip link del "$i" 2>/dev/null || true
  echo "removed stale tunnel: $i"
done

# Start: the one asked for, else whatever is running, else the first.
PICK=${1:-$($EXITAIL list | awk '/\(running/ { print $1 }')}
[ -n "$PICK" ] || PICK=$($EXITAIL list | head -n1)
[ -n "$PICK" ] || { echo "install stopped: no config in $WG_DIR could be patched (see the messages above)" >&2; exit 1; }
# Stopped until the tunnel is up: a re-install's old timer must not keep rotating after a failure.
systemctl disable --now exitail-rotate.timer 2>/dev/null || true
stopped() {
  # `exitail off` in another terminal stops this use and removes the kill switch.
  if systemctl is-active -q exitail-killswitch.service; then
    echo "install stopped: $PICK did not come up. The kill switch is ON, so exit-node traffic
is blocked, and the rotation timer was not started. Then either:
  sudo exitail rotate     try the other configs, then re-run ./install.sh
  sudo exitail off        undo all routing" >&2
  else
    echo "install stopped: interrupted by \`exitail off\`. Exit-node traffic uses the normal
route again. Re-run ./install.sh to start over." >&2
  fi
  exit 1
}
$EXITAIL use "$PICK" || stopped

# A running tunnel never re-reads its config: restart it if its MTU is stale.
if [ "$(cat /sys/class/net/"$PICK"/mtu 2>/dev/null)" != "$MTU" ]; then
  systemctl restart "wg-quick@$PICK" || stopped
  echo "$PICK: restarted for MTU $MTU"
fi

if [ "$ROTATE_EVERY" = off ]; then
  echo "rotation: off"
else
  systemctl enable --now exitail-rotate.timer
  echo "rotation: every $ROTATE_EVERY (+ up to 10m)"
fi

echo; $EXITAIL list
