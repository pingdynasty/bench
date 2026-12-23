# bench

A shared hardware-in-the-loop (HIL) bench: one Linux host with DUTs and SWD probes on USB, used by
agents and people on other machines over ssh.

- **Plug and go.** Swap a USB cable; the bench discovers what is connected and names it. Clients
  run `bench list` to see what's there. No configuration to edit when devices change.
- **One device, one user at a time.** Every command and job locks the places it uses, waiting
  clients are served first come, first served, and nothing is ever killed for taking too long.
- **Interactive commands or queued jobs.** Short steps run while you watch; long and overnight work
  is submitted as a job that runs on the bench and survives your connection dropping.
- **Nothing new on the network.** Only sshd listens beyond loopback. ssh is the access control.

Built for Rebel Technology OWL devices (USB MIDI + USB audio, STM32) with ST-Link probes, but
discovery is table-driven and easy to extend. Examples use `bench.local` as the server name.

## Using it

```
export BENCH_AGENT=my-task                 # who you are (required for anything that uses a device)
bench list                                 # what's connected, who holds it, how many are waiting
bench show owl-wizard-1234                 # wiring, notes, probe and environment of one place

bench midi-send owl-wizard-1234 patch.syx  # interactive commands: lock, run, unlock
bench record owl-wizard-1234 5 out.wav
bench run --wait 10m owl-wizard-1234 -- sh -c 'amidi -p "$HIL_MIDI" -d -t 3'

J=$(bench submit --name nightly -f test.sh owl-wizard-1234 -- sh test.sh)   # a job
bench log -f $J                            # follow it; exits with the job's exit code
bench fetch $J                             # its output and files -> ./job-$J
```

`bench help` prints the full reference. The same `bench` command exists on the bench host and inside
jobs, so a test script reads the same wherever it runs.

### Concepts

| | |
|---|---|
| **Place** | Something you can lock: a DUT (`owl-wizard-1234`), a probe on a non-OWL target (`swd-…`), a scope (`scope-…`), or a shared resource (`audio-pch`, the bench's own line in/out). Names are stable per USB serial: a device keeps its name while in its bootloader (shown as `[BOOT]`) and across re-plugging. |
| **Agent** | `BENCH_AGENT`, the name your locks and jobs show. Unique per task. |
| **Command** | `run`, `flash`, `reset`, `midi-send`, `midi-dump`, `record`, `play`, `analog-record`, `loop`. Holds its places while it runs. Ctrl-C, killing the client, or a dropped connection stops it and releases them. |
| **Job** | `submit`. Queued and run on the bench. No time limit, survives disconnects, keeps `output.log` and its files for 30 days. `jobs`, `log`, `wait`, `cancel`, `fetch`. |
| **Session lock** | `lock` / `unlock`. Holds places across several commands. Lapses after 1h without a command (`--idle` to change); the owner's next command then exits 76. |
| **Work dir** | `$HIL_WORK`: your per-agent dir on the bench (`put`, `get`), or the job's own dir in a job. Commands run there. |

### Conventions

- **Waiting:** commands fail fast when busy (exit 75) unless given `--wait D`; jobs wait forever
  unless given `--wait D`. D is `90`, `90s`, `10m`, `2h`, `1d` or `forever`. Waiters are served in
  arrival order.
- **Files:** local inputs (`flash`, `midi-send`, `play`, `loop`, `submit -f`) are uploaded for the
  command; outputs (`record`, `analog-record`, `midi-dump`, `loop`) come back to the local paths you give.
- **Shared resources** are locked automatically with the places that use them.
- **`--exclusive`** (on `run` or `submit`) waits until nothing else is running on the bench and keeps it
  that way, for timing-sensitive benchmarks. Other agents' session locks stay; their commands wait.
- **Exit codes:** 0, or the command's own code (128+N if killed by signal N) · 64 usage · 66 no such
  place or job · 69 bench service unavailable, or job interrupted · 75 busy · 76 your session lock
  lapsed · 77 not yours · 130 cancelled.
- **Environment** inside commands and jobs: `HIL_PLACE HIL_PLACES HIL_SERIAL HIL_PRODUCT HIL_MIDI
  HIL_ALSA HIL_ANALOG_OUT HIL_ANALOG_IN HIL_PROBE_SERIAL HIL_OPENOCD HIL_WORK HIL_AGENT HIL_JOB`.
- **People:** `bench ui` opens the job runner's web view through an ssh tunnel
  (http://localhost:8010); `bench ssh` opens a shell as the service account.

## How it works

```
client                                    bench host (Debian)
 bench <cmd> ──ssh bench@bench.local──▶  hil (`bench`)  ── labgrid-client ──▶ labgrid-coordinator 127.0.0.1:20408
                                           │ commands run here, holding locks        ▲
                                           │ submit ──▶ buildbot 127.0.0.1:8010 ──▶ worker ──▶ hil job-exec N
 udev plug/unplug ──▶ hil-rescan@ ──▶ hil-scan (root) ──▶ inventory.json, exporter.yaml, labgrid places
 timer (60 s) ──▶ hil reap: lapse idle session locks, clean up after killed holders, prune old jobs
```

- **Discovery (`hil-scan`).** OWLs (USB 1209:dada) by serial, with ALSA card and MIDI port. ST-Links
  (0483:37xx): openocd reads the target's STM32 unique ID (no reset, no halt) and pairs the probe with
  the OWL whose serial matches (serial = hex(uid0+uid2) + hex(uid1>>16)); results are cached. Rigol
  scopes (1ab1:0588). The operator file `/srv/hil/devices.json` adds a name, notes and the analog
  wiring per serial (see `server/devices.example.json`); analog wiring creates the shared place.
- **Locking (`hil`).** Layers, taken in this order and released in reverse:
  1. labgrid place ownership as `agent/<BENCH_AGENT>`. A free place with no queue is acquired
     directly; otherwise through a labgrid reservation (served by priority, then age).
  2. a per-place flock, which orders one agent's own commands under its session lock.
  3. a host lock: shared for everything, exclusive for `--exclusive`.
  A record of each holder lives in `/run/hil`. The reaper releases places whose holder died (even
  `kill -9`). At boot, `hil-boot` releases everything and marks running jobs interrupted.
- **Jobs.** `bench submit` allocates a job number and a runner slot, unpacks files into
  `/srv/hil/jobs/N/work`, and starts a Buildbot build of `hil job-exec N`. Buildbot gives the
  persistent queue, logs, history and web view. Its configuration is static (32 identical slot
  builders, grouped by place in the web view), so devices never require a reconfig. `job-exec`
  takes the locks, runs the job with no inactivity or total timeout, and writes `job.json` and
  `output.log`. A job is never re-run automatically: if the runner or bench restarts mid-job it is
  marked `interrupted` (exit 69); resubmit it.
- **Client (`bench`).** A bash wrapper around ssh and tar. It needs no other software.

## Repo layout

```
client/bench                     client command (install on PATH)
skill/hil-bench/SKILL.md         agent instructions (Claude Code skill)
server/hil                       bench-side command (also installed as `bench`)
server/hil-scan                  discovery (run by udev as root)
server/buildbot/master.cfg       job runner configuration (static)
server/install.sh                installs or updates the server side
server/systemd/                  labgrid, buildbot, rescan, reap and boot units
server/tmpfiles/hil.conf         /run/hil
server/udev/90-hil.rules         rescan on plug/unplug; Rigol USBTMC permissions
server/sudoers/bench-hil         lets the service account trigger a rescan, nothing else
server/devices.example.json      operator device file: names, notes, analog wiring
tests/test_units.py              unit tests (python3 -m unittest discover tests)
tests/integration.sh             lock and job tests against a staging install on a bench host
```

## Prerequisites

Bench host: Debian 13 (trixie), x86-64; tested on a 2012 Mac mini. USB devices on the host or a
powered hub.

Packages:
```
sudo apt install openssh-server python3 python3-venv git jq \
  openocd stlink-tools sigrok-cli uhubctl \
  alsa-utils sox python3-mido python3-rtmidi dfu-util \
  docker.io docker-cli docker-compose        # optional: containerised agent workloads
```
Device tools for agents (installed by hand; `bench run` and jobs use them):
- **probe-rs** (probe-rs-tools 0.32.0: `probe-rs`, `cargo-flash`, `cargo-embed`): the
  `x86_64-unknown-linux-gnu` release tarball from github.com/probe-rs/probe-rs, checksum checked,
  binaries in `/usr/local/bin`; its udev rules from https://probe.rs/files/69-probe-rs.rules in
  `/etc/udev/rules.d/`. probe-rs names an ST-Link/V2 with a different serial string than openocd
  (`probe-rs list`); with one probe attached, `--probe` can be left out.
- **FirmwareSender** (github.com/pingdynasty/FirmwareSender): the `FirmwareSender-ubuntu` build
  artifact of the latest successful CI run on master (built on Ubuntu 20.04, runs on Debian 13), in
  `/usr/local/bin`. The 2021 v0.2 release lacks newer options such as `-erase`.
- **amidi** (alsa-utils) and **sox** from Debian. SendMIDI/ReceiveMIDI have no Linux releases and
  are not needed: amidi covers sending and receiving.
- Debian's `stlink-tools` udev rules make ST-Links world-writable (`MODE:="0666"`). Mask them with
  copies of the same name in `/etc/udev/rules.d/` that set `MODE="0660", GROUP="plugdev"`.
- **dfu-util** from Debian, plus `/etc/udev/rules.d/70-stm32-dfu.rules` giving plugdev the STM32
  ROM DFU bootloader:
  `SUBSYSTEM=="usb", ATTRS{idVendor}=="0483", ATTRS{idProduct}=="df11", MODE="0660", GROUP="plugdev"`.
  Debian's own rule only tags it `uaccess`, which covers a logged-in desk user, not a service
  account. Pass `-d 0483:df11` (and `-S SERIAL` with several devices): other DFU-capable USB
  devices, such as a Mac's built-in Bluetooth, also show in `dfu-util -l`.

`install.sh` puts labgrid 26.1 into `~bench/labgrid-venv`, and Buildbot 4.3.0 (master, worker, web
view) into `~bench/buildbot-venv`, both with pip. Footprint when idle: about 130 MB RAM and next to
no CPU for Buildbot; about 150 MB disk for its environment.

Service account (no password, ssh keys only):
```
sudo adduser --disabled-password --gecos "" bench
sudo usermod -aG dialout,audio,plugdev,users bench     # + docker if used
sudo install -d -o bench -g bench -m 700 ~bench/.ssh
# add client public keys to ~bench/.ssh/authorized_keys
```

Recommended sshd drop-in (`/etc/ssh/sshd_config.d/10-bench.conf`):
```
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitRootLogin no
AllowUsers <admin> bench
```

Recommended firewall: inbound default-deny allowing only ssh (22/tcp), mDNS (5353/udp), ICMP and the
DHCP client. The bench's own services bind 127.0.0.1 only: labgrid coordinator (20408), Buildbot
web/API (8010) and worker port (9989). The exporter runs in isolated mode. Remote access goes
through ssh: `bench`, `bench ui`, `LG_PROXY=bench@bench.local labgrid-client`. The Buildbot API has
no login of its own; it relies on being reachable only from the host. Don't publish it. If you run
Docker, set `"ip": "127.0.0.1"` in `/etc/docker/daemon.json`.

Client: bash, ssh and tar (macOS and Linux have them); sox for generating test signals.

## Install

Bench host:
```
git clone <this repo> && cd bench
sudo ./server/install.sh
sudoedit /srv/hil/devices.json          # optional: names, notes, analog wiring; then `bench rescan`
```
`install.sh` is idempotent: re-run it after pulling changes. It restarts the job runner, so jobs
running at that moment end as `interrupted`.

Client:
```
ln -s "$PWD/client/bench" ~/.local/bin/bench
ln -s "$PWD/skill/hil-bench" ~/.claude/skills/hil-bench    # for Claude Code agents
ssh bench@bench.local true                                 # accept the host key once
export BENCH_HOST=bench@bench.local                        # the default
```

## Best practices

These apply to people and agents; the skill carries the agent version.

### Places and locks
- Start with `bench list`; don't reuse place names from an earlier session.
- Use one `BENCH_AGENT` per task. Prefer jobs for anything long or unattended.
- Take one `bench lock` for a batch of steps that must not interleave with others, and `bench unlock`
  at the end, even after a failure. If your lock lapsed (exit 76), re-check the device before
  trusting it.
- Never break another client's lock or cancel their job.

### Analog patching
- Make no assumptions about analog patching. `devices.json` and the ANALOG column are the last
  declared state, not a guarantee, and cables move between test scenarios.
- If a test needs specific patching (an audio loopback, a signal into an input, an output into the
  bench line in), confirm it with the operator before running.
- Every result row that uses an input says how it was fed.
- Operators: update `devices.json` whenever you rewire, then `bench rescan`.

### Loading firmware and patches
- Build on the client, never on the bench.
- Guideline: load to RAM (FirmwareSender `-run` or the UPLOAD+RUN sysex) rather than storing a patch
  or flashing firmware. Store or flash only when the task needs it, and say so in the results.
- Hard rule: never flash a `.bin` to 0x08000000 on an OWL (that's the bootloader); `bench flash`
  refuses it.
- Use `CONFIG=Release` for OwlProgram builds: Debug test builds overflow PATCHRAM.
- Block size: the BS sysex changes it in RAM and restarts the patch; saving it is a separate store
  command. Set the device's own block size back at the end.

### Recording benchmarks
- Every result records: firmware version, platform (OWL1/2/3), product, MIDI port, block size.
- Record each image's size and sha256. A size jump between runs explains load changes faster than
  the device does.
- For streamed rows, record the achieved MIDI stream rate, not only the requested one. Use
  `--exclusive` for timing-sensitive rows.
- OWL status reply: `CPU: n% Memory: m[ Overruns: k]`. Firmware version: CC 67 = 0x20. Settings
  (including `BS`): CC 67 = 3.
- The overrun count at the first poll includes the load; only overruns after the first poll reject a row.
- `Error 0x60` is a patch overrun and gives no figure: load a light patch straight away
  (e.g. CleanDigital on OWL3, BucketLite on OWL2) and read the status before the next row.
- Compare like with like: same build, same block size, same firmware. When a figure moves, A/B the
  old and new builds on the same device before blaming the device.
- In an A/B, check that the two builds are the same design, not only different library trees. To
  isolate a library change, also build the old patch source against the new libraries.
- A bigger image isn't a heavier one: diff the symbols (`nm --size-sort`) before guessing.
- The firmware pulls parameters back to the physical knob positions, so a MIDI CC setting doesn't
  stick on a device with knobs. Send "by hand" sweeps as CC streams, and note the knob positions.

### Recovery
- An OWL that drops into its bootloader keeps its place and shows `[BOOT]`. Bring it back with the
  reset sysex (no SWD): `printf '\xf0\x7d\x52\x7d\xf7' > reset.syx; bench midi-send PLACE reset.syx; bench rescan`.
  Then load a light patch before measuring again.
- If the reset sysex doesn't bring it back, stop and ask: `bench reset` (SWD) needs the operator's OK.
- A device that has just overrun repeatedly is not yet known-good: check its status before trusting
  the next figure.

## Known limitations

- **Cooperative only.** `bench run` and `bench ssh` can reach any device on the host; locks protect
  clients that go through the named place, not against a script that opens another device's port.
- **Handover takes a few seconds.** Each labgrid call costs about 0.5 s, so a queued client starts
  2–4 s after the previous holder finishes, and every command carries about 1–2 s of locking overhead.
- **Restarts interrupt jobs.** Rebooting the bench, or restarting or updating the job runner, ends
  running jobs as `interrupted`. They are not re-run automatically.
- **Jobs start 5–10 s after `submit`** (the runner's own scheduling plus locking): fine for long
  work, slow for many tiny steps. Batch small steps into one job script.
- **Up to 32 jobs at once** (waiting or running); more stay queued in the runner until a slot frees.
- **An allocated but abandoned queue entry** (a waiter killed at the moment it was given the place)
  blocks that place for up to 60 s, until labgrid expires the reservation.
- **MIDI streamer lag.** A Python MIDI streamer on a low-power host can fall behind a 1 ms period
  under load. A precomputed stream sent with `amidi`, or a small C streamer, holds the rate better.
- **Work dirs** (`/srv/hil/work/<agent>`) are not cleaned automatically; job dirs are pruned after 30 days.
- **Builds moving between owl-dsp checkouts.** OwlProgram's `Libraries/lib/<platform>` dependency
  files keep the old owl-dsp path. Clean them (and `Build/`) when switching `OWL_DSP`.

## Optional: low-power host tuning

What the reference bench uses to stay quiet when idle: hd-idle (spin down after 10 min), `/` mounted
`noatime,commit=600`, `vm.dirty_writeback_centisecs=6000`, `/tmp` on tmpfs, journald
`Storage=volatile`, zram swap ahead of disk swap, smartd daily, unattended upgrades at night, and no
always-on containers. The reaper makes no labgrid calls and no disk writes while nothing is locked.
