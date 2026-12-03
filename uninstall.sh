#!/bin/sh
# Remove exitail completely: undo all routing, delete what install.sh
# installed, and restore each WireGuard config from its newest backup (a backup
# is taken each time a provider's file replaces one, so the newest is current).
#   sudo ./uninstall.sh
set -u
WG_DIR=${WG_DIR:-/etc/wireguard}
[ "$(id -u)" = 0 ] || { echo "run as root (sudo)" >&2; exit 1; }

[ -x /usr/local/sbin/exitail ] && /usr/local/sbin/exitail off

for f in "$WG_DIR"/*.conf; do
  [ -f "$f" ] || continue
  grep -Fq /usr/local/sbin/exitail "$f" || continue
  orig=$(ls "$f".bak-* 2>/dev/null | sort | tail -n1)
  if [ -n "$orig" ]; then cp -p "$orig" "$f"; echo "restored: $(basename "$f")"
  else echo "no backup for $(basename "$f"); left as is" >&2; fi
done

rm -f /usr/local/sbin/exitail /run/exitail.lock /run/exitail.lock.patch /run/exitail.hold \
  /etc/systemd/system/exitail-killswitch.service \
  /etc/systemd/system/exitail-rotate.service \
  /etc/systemd/system/exitail-rotate.timer \
  /etc/update-motd.d/90-exitail \
  /etc/systemd/system/wg-quick@.service.d/exitail.conf
rmdir /etc/systemd/system/wg-quick@.service.d 2>/dev/null   # only if nothing else lives there
systemctl daemon-reload
echo "uninstalled. Backups (*.conf.bak-*) kept in $WG_DIR."
