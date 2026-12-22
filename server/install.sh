#!/bin/sh
# Install the HIL bench server side. Run as root on the bench host from a checkout:
#   sudo ./server/install.sh
# Assumes the prerequisites in README.md (packages, `bench` service account).
# Idempotent; re-run after pulling changes.
set -e
cd "$(dirname "$0")"
U=bench
H=$(getent passwd "$U" | cut -d: -f6)
[ -n "$H" ] || { echo "install.sh: create the '$U' account first (see README)" >&2; exit 1; }

# labgrid in a venv owned by the service account
if [ ! -x "$H/labgrid-venv/bin/labgrid-client" ]; then
  runuser -u "$U" -- python3 -m venv "$H/labgrid-venv"
  runuser -u "$U" -- "$H/labgrid-venv/bin/pip" install -q 'labgrid==26.1'
fi
install -d -o "$U" -g "$U" -m 755 "$H/labgrid" /srv/hil /srv/hil/work
grep -q LG_COORDINATOR "$H/.profile" 2>/dev/null || \
  echo 'export LG_COORDINATOR=127.0.0.1:20408; export PATH=$HOME/labgrid-venv/bin:$PATH' >> "$H/.profile"

install -m 755 hil hil-scan /usr/local/bin/
install -m 644 systemd/labgrid-coordinator.service systemd/labgrid-exporter.service \
  systemd/hil-rescan@.service /etc/systemd/system/
install -m 644 udev/90-hil.rules /etc/udev/rules.d/
install -m 440 sudoers/bench-hil /etc/sudoers.d/bench-hil
visudo -cq
if [ ! -s /srv/hil/wiring.json ]; then   # analog wiring, see wiring.example.json
  echo '{}' > /srv/hil/wiring.json; chown "$U:$U" /srv/hil/wiring.json; chmod 644 /srv/hil/wiring.json
fi

udevadm control --reload
systemctl daemon-reload
systemctl enable --now labgrid-coordinator >/dev/null
/usr/local/bin/hil-scan --probe --restart
systemctl enable --now labgrid-exporter >/dev/null
sleep 4
systemctl is-active labgrid-coordinator labgrid-exporter
