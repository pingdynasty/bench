#!/bin/bash
# Lock and job tests against a staging install on a bench host, using three test places (no hardware).
# Run on the bench host as the service account:
#   HIL=/path/to/staging/bin/hil HIL_ROOT=/srv/hil/staging HIL_RUN=/srv/hil/staging/run \
#   HIL_BUILDBOT=http://127.0.0.1:8011 bash tests/integration.sh [--no-jobs]
# HIL_ROOT must not be the live /srv/hil. The staging job runner must be running unless --no-jobs.
set -u
: "${HIL:?path to the hil under test}" "${HIL_ROOT:?staging root}" "${HIL_RUN:?staging run dir}"
[ "$HIL_ROOT" != /srv/hil ] || { echo "refusing to test against the live /srv/hil"; exit 2; }
export HIL_ROOT HIL_RUN HIL_BUILDBOT="${HIL_BUILDBOT:-http://127.0.0.1:8011}"
H() { python3 "$HIL" "$@"; }
LG="/home/bench/labgrid-venv/bin/labgrid-client -x 127.0.0.1:20408"
pass=0 fail=0
ok() { if [ "$2" = "$3" ]; then pass=$((pass+1)); echo "ok   $1"; else fail=$((fail+1)); echo "FAIL $1: got '$2', want '$3'"; fi; }
has() { if grep -q -- "$3" <<<"$2"; then pass=$((pass+1)); echo "ok   $1"; else fail=$((fail+1)); echo "FAIL $1: '$3' not in: $2"; fi; }

# test places in the staging inventory and the coordinator
for p in test-a test-b test-shared aa-test; do $LG -p $p create >/dev/null 2>&1; done
python3 - <<EOF
import json; p="$HIL_ROOT/inventory.json"
try: inv = json.load(open(p))
except Exception: inv = {"duts": [], "probes": [], "scopes": [], "shared": []}
inv["shared"] = [s for s in inv.get("shared", []) if not s["place"].startswith("test-") and s["place"] != "aa-test"] + [
  {"place": "test-a", "desc": "test A"}, {"place": "test-b", "desc": "test B", "shares": ["test-shared"]},
  {"place": "test-shared", "desc": "shared test resource"},
  {"place": "aa-test", "desc": "sorts before slot-NN: catches jobs put on a virtual builder"}]
json.dump(inv, open(p, "w"), indent=2)
EOF

echo "# locks"
out=$(H lock test-a 2>&1); ok "agent required" $? 64
HIL_AGENT=A H lock test-a >/dev/null
out=$(HIL_AGENT=B H run test-a -- true 2>&1); ok "busy fails fast" $? 75; has "busy names the holder" "$out" "held by A"
out=$(HIL_AGENT=A H run test-a -- sh -c 'echo $HIL_PLACE $HIL_HELD'); ok "owner runs under session lock" "$out" "test-a test-a"
HIL_AGENT=B H run --wait 1m test-a -- sh -c 'echo B >> '"$HIL_RUN"'/order' & sleep 2
HIL_AGENT=C H run --wait 1m test-a -- sh -c 'echo C >> '"$HIL_RUN"'/order' & sleep 2
rm -f "$HIL_RUN/order"; HIL_AGENT=A H unlock test-a >/dev/null; wait
ok "queue is first come first served" "$(tr -d '\n' < "$HIL_RUN/order")" "BC"
HIL_AGENT=A H lock test-a >/dev/null; t0=$(date +%s)
HIL_AGENT=B H run --wait 3s test-a -- true 2>/dev/null; ok "--wait times out with 75" $? 75
ok "--wait honoured (s)" "$(( $(date +%s) - t0 < 8 ))" 1
HIL_AGENT=A H unlock test-a >/dev/null

echo "# lapse, killed holder, shared, nested, exclusive"
HIL_AGENT=A H lock --idle 2s test-a >/dev/null; sleep 4; H reap >/dev/null
HIL_AGENT=A H run test-a -- true 2>/dev/null; ok "lapsed session lock -> 76" $? 76
HIL_AGENT=A H run test-a -- true; ok "notice is shown once" $? 0
HIL_AGENT=B H run test-a -- sleep 60 & sleep 4
pkill -9 -f "^python3 $HIL run test-a"; sleep 1; H reap >/dev/null; pkill -f '^sleep 60$'
out=$(H list --json | python3 -c 'import json,sys; print([p["owner"] for p in json.load(sys.stdin)["places"] if p["place"]=="test-a"][0])')
ok "reaper frees a place after kill -9" "$out" "None"
out=$(HIL_AGENT=A H run test-b -- sh -c 'echo $HIL_HELD'); ok "shared resource locked with its user" "$out" "test-b,test-shared"
out=$(HIL_AGENT=A H run test-a -- sh -c "python3 $HIL run test-a -- echo nested"); ok "nested call needs no lock" "$out" "nested"
HIL_AGENT=B H run test-a -- sleep 3 & sleep 1.5
HIL_AGENT=A H run --wait 1m --exclusive test-b -- sleep 4 & sleep 4
HIL_AGENT=C H run test-shared -- true 2>/dev/null; ok "exclusive blocks others" $? 75; wait

if [ "${1:-}" != --no-jobs ]; then
  echo "# jobs"
  printf 'echo in=$(cat in.txt); echo out > out.txt; exit 3\n' > /tmp/hil-it.sh; echo hi > /tmp/in.txt
  J=$(tar -c -C /tmp hil-it.sh in.txt | HIL_AGENT=J H submit --files --name it test-a -- sh hil-it.sh 2>/dev/null)
  H wait "$J" 2>/dev/null; ok "job exit code" $? 3
  has "job output" "$(H log "$J")" "in=hi"
  ok "job files kept" "$(cat "$HIL_ROOT/jobs/$J/work/out.txt")" "out"
  HIL_AGENT=A H lock test-a >/dev/null
  J1=$(HIL_AGENT=J H submit test-a -- true 2>/dev/null); J2=$(HIL_AGENT=J H submit test-a -- true 2>/dev/null); sleep 5
  out=$(HIL_AGENT=X H cancel "$J2" 2>&1); ok "cannot cancel others' jobs" $? 77
  HIL_AGENT=J H cancel "$J2" >/dev/null; HIL_AGENT=A H unlock test-a >/dev/null
  H wait "$J1" 2>/dev/null; ok "queued job runs when the place frees" $? 0
  H wait "$J2" 2>/dev/null; ok "cancelled job" $? 130
  J3=$(HIL_AGENT=J H submit test-a -- sleep 300 2>/dev/null); sleep 6; HIL_AGENT=J H cancel "$J3" >/dev/null
  H wait "$J3" 2>/dev/null; ok "cancel a running job" $? 130
  Ja=$(HIL_AGENT=J H submit test-a -- sleep 8 2>/dev/null); Jb=$(HIL_AGENT=J H submit test-shared -- sleep 8 2>/dev/null); sleep 12
  out=$(H jobs --json | python3 -c "import json,sys; print(sorted(j['state'] for j in json.load(sys.stdin) if j['id'] in ($Ja,$Jb)))")
  ok "jobs on different places run in parallel" "$out" "['running', 'running']"
  H wait "$Ja" 2>/dev/null; H wait "$Jb" 2>/dev/null
  Jv=$(HIL_AGENT=J H submit aa-test -- true 2>/dev/null); H wait "$Jv" 2>/dev/null   # creates virtual builder aa-test
  Jw=$(HIL_AGENT=J H submit aa-test -- true 2>/dev/null)
  ok "job never lands on a virtual builder" "$(python3 -c "import json; print(json.load(open('$HIL_ROOT/jobs/$Jw/job.json'))['slot'][:5])")" "slot-"
  timeout 60 python3 "$HIL" wait "$Jw" 2>/dev/null; ok "second job on the same place starts" $? 0
fi
echo "# $pass passed, $fail failed"; [ "$fail" = 0 ]
