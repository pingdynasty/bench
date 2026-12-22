#!/bin/sh
# Install or update the bench server side. Run as root on the bench host from a checkout:
#   sudo ./server/install.sh
# Prerequisites: see README.md (packages, the `bench` service account). Idempotent.
# Updating while jobs run: the job runner restarts, so running jobs end as "interrupted".
set -e
cd "$(dirname "$0")"
U=bench
H=$(getent passwd "$U" | cut -d: -f6)
[ -n "$H" ] || { echo "install.sh: create the '$U' account first (see README)" >&2; exit 1; }
as_bench() { (cd / && runuser -u "$U" -- "$@"); }   # cd /: bench may not read the checkout dir

# Python environments owned by the service account (pinned versions)
[ -x "$H/labgrid-venv/bin/labgrid-client" ] || { as_bench python3 -m venv "$H/labgrid-venv"; as_bench "$H/labgrid-venv/bin/pip" install -q 'labgrid==26.1'; }
[ -x "$H/buildbot-venv/bin/buildbot" ] || { as_bench python3 -m venv "$H/buildbot-venv"
  as_bench "$H/buildbot-venv/bin/pip" install -q 'buildbot==4.3.0' 'buildbot-worker==4.3.0' 'buildbot-www==4.3.0'; }

install -d -o "$U" -g "$U" -m 755 "$H/labgrid" /srv/hil /srv/hil/work /srv/hil/jobs
grep -q LG_COORDINATOR "$H/.profile" 2>/dev/null || \
  echo 'export LG_COORDINATOR=127.0.0.1:20408; export PATH=$HOME/labgrid-venv/bin:$PATH' >> "$H/.profile"

# programs: `bench` on the host is the same program as `hil` (scripts read the same everywhere)
install -m 755 hil hil-scan /usr/local/bin/
ln -sf hil /usr/local/bin/bench

# job runner: master + local worker, sharing a generated worker password (never in the repo)
if [ ! -f /srv/hil/buildbot/buildbot.tac ]; then
  as_bench "$H/buildbot-venv/bin/buildbot" create-master -q /srv/hil/buildbot
fi
[ -s /srv/hil/buildbot/worker.secret ] || { umask 077; python3 -c 'import secrets; print(secrets.token_hex(24))' > /srv/hil/buildbot/worker.secret; }
chown "$U:$U" /srv/hil/buildbot/worker.secret; chmod 600 /srv/hil/buildbot/worker.secret
install -o "$U" -g "$U" -m 644 buildbot/master.cfg /srv/hil/buildbot/master.cfg
if [ ! -f /srv/hil/buildbot-worker/buildbot.tac ]; then
  as_bench "$H/buildbot-venv/bin/buildbot-worker" create-worker -q /srv/hil/buildbot-worker 127.0.0.1:9989 bench "$(cat /srv/hil/buildbot/worker.secret)"
fi
as_bench "$H/buildbot-venv/bin/buildbot" checkconfig /srv/hil/buildbot >/dev/null
rm -f /srv/hil/buildbot/state.sqlite          # database now lives in /run (see master.cfg)

# operator device file (names, notes, analog wiring); migrate the older wiring.json once
if [ ! -s /srv/hil/devices.json ]; then
  if [ -s /srv/hil/wiring.json ]; then
    python3 -c 'import json; w=json.load(open("/srv/hil/wiring.json")); print(json.dumps({s: {"analog": v} for s, v in w.items()}, indent=2))' > /srv/hil/devices.json
  else echo '{}' > /srv/hil/devices.json; fi
  chown "$U:$U" /srv/hil/devices.json; chmod 644 /srv/hil/devices.json
fi

install -m 644 systemd/*.service systemd/*.timer /etc/systemd/system/
install -m 644 tmpfiles/hil.conf /etc/tmpfiles.d/hil.conf
install -m 644 udev/90-hil.rules /etc/udev/rules.d/
install -m 440 sudoers/bench-hil /etc/sudoers.d/bench-hil
visudo -cq
systemd-tmpfiles --create /etc/tmpfiles.d/hil.conf
chown "$U:$U" /run/hil; chmod 775 /run/hil

udevadm control --reload
systemctl daemon-reload
systemctl enable --now labgrid-coordinator >/dev/null
/usr/local/bin/hil-scan --probe --restart >/dev/null
systemctl enable --now labgrid-exporter >/dev/null
systemctl enable hil-boot.service >/dev/null
systemctl enable --now hil-reap.timer >/dev/null
systemctl enable hil-buildbot.service hil-buildbot-worker.service >/dev/null
systemctl restart hil-buildbot.service; sleep 5; systemctl restart hil-buildbot-worker.service
sleep 4
systemctl is-active labgrid-coordinator labgrid-exporter hil-buildbot hil-buildbot-worker hil-reap.timer
