# bench

A small hardware-in-the-loop (HIL) bench: one Linux host with DUTs and SWD probes on USB, shared by
agents and people on other machines over ssh. It discovers what is plugged in, gives each device a
named *place*, and makes sure only one client uses a place at a time.

Built for Rebel Technology OWL devices (USB MIDI + USB audio, STM32) with ST-Link probes, but the
discovery is table-driven and easy to extend.

Examples below use `bench.local` as the server name and `bench` as the service account.

## How it works

```
client (Mac/Linux)                         bench host (Debian)
  bench <cmd>  --- ssh bench@bench.local --> /usr/local/bin/hil   (locks, runs commands)
                                                 |  labgrid-client
                                                 v
                                             labgrid-coordinator  127.0.0.1:20408
                                             labgrid-exporter     (isolated, generated config)
  udev add/remove --> hil-rescan@.service --> /usr/local/bin/hil-scan (root)
                                                 -> /srv/hil/inventory.json
                                                 -> ~bench/labgrid/exporter.yaml, labgrid places
```

- **Discovery** (`hil-scan`, run by udev on plug/unplug):
  - OWLs (USB 1209:dada) by USB serial -> place `owl-<product>-<serial4>` with ALSA card and MIDI port.
  - ST-Links (0483:37xx): openocd reads the target's STM32 unique ID (no reset, no halt) under a
    per-probe lock and pairs the probe with the OWL whose USB serial matches
    (serial = hex(uid0+uid2) + hex(uid1>>16)). An unpaired probe becomes `swd-<probe4>`.
    Results are cached; `--probe` forces a re-read.
  - Rigol scopes (1ab1:0588, USBTMC) -> `scope-<serial4>`.
  - Analog wiring can't be discovered: it is declared in `/srv/hil/wiring.json`, keyed by DUT USB
    serial (see `server/wiring.example.json`), and merged into the inventory.
  - Writes the inventory and the labgrid exporter config, creates labgrid places, restarts the
    exporter if the config changed.
- **Locking** (`hil`): every command acquires the labgrid place as `agent/$BENCH_AGENT` and releases
  it when the command ends. If the ssh connection drops, a watchdog kills the command's process group
  and releases the lock within about 2 s. `bench lock` / `bench unlock` hold a place across a batch.
  Busy -> exit 75; `--wait S` polls every 2 s. Exit 66 = unknown place, 64 = usage.
- **Client** (`bench`): a bash wrapper that runs `hil` over ssh and copies files to and from a
  per-agent work dir (`/srv/hil/work/<agent>`).

## Repo layout

```
client/bench                     client command (install on PATH)
skill/hil-bench/SKILL.md         agent instructions (Claude Code skill)
server/hil, server/hil-scan      bench-side scripts
server/install.sh                installs the server side (run as root on the bench)
server/systemd/                  labgrid-coordinator, labgrid-exporter, hil-rescan@ units
server/udev/90-hil.rules         rescan on plug/unplug; Rigol USBTMC permissions
server/sudoers/bench-hil         lets the service account trigger a rescan, nothing else
server/wiring.example.json       analog wiring declaration
```

## Prerequisites

Bench host: Debian 13 (trixie), x86-64; tested on a 2012 Mac mini. USB devices on the host or a
powered hub.

Packages:
```
sudo apt install openssh-server python3 python3-venv pipx git jq \
  openocd stlink-tools sigrok-cli uhubctl \
  alsa-utils sox python3-mido python3-rtmidi \
  docker.io docker-cli docker-compose        # optional: containerised agent workloads
```
labgrid 26.1 is installed by `install.sh` into `~bench/labgrid-venv` (pip; not the Debian package).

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
DHCP client. Nothing else on the bench listens beyond loopback: the labgrid coordinator binds
127.0.0.1, the exporter runs in isolated mode, and remote labgrid clients go through ssh
(`LG_PROXY`). If you run Docker, set `"ip": "127.0.0.1"` in `/etc/docker/daemon.json` so published
ports stay local.

Client: bash, ssh/scp, and sox for generating test signals. Optional: `pipx install labgrid`.

## Install

Bench host:
```
git clone <this repo> && cd bench
sudo ./server/install.sh
cp server/wiring.example.json /srv/hil/wiring.json   # then edit, or leave as {}
```
`install.sh` is idempotent: re-run it after pulling changes.

Client:
```
ln -s "$PWD/client/bench" ~/.local/bin/bench
ln -s "$PWD/skill/hil-bench" ~/.claude/skills/hil-bench    # for Claude Code agents
ssh bench@bench.local true                                 # accept the host key once
export BENCH_HOST=bench@bench.local                        # default
export BENCH_AGENT=my-job                                  # lock identity
bench list
```

## Usage

`bench help` lists the commands; `skill/hil-bench/SKILL.md` documents them for agents. Common ones:
```
bench list
bench lock owl-wizard-1234
bench midi-send owl-wizard-1234 patch.syx
bench midi-dump owl-wizard-1234 5
bench loop owl-wizard-1234 sweep.wav out.wav usb.wav
bench flash owl-wizard-1234 fw.elf
bench unlock owl-wizard-1234
```
On the bench, `labgrid-client places` shows the same places; from a client,
`LG_PROXY=bench@bench.local labgrid-client places`.

## Best practices

These apply to people and agents; the skill carries the agent version.

### Places and locks
- Start with `bench list`. Place names follow the device's USB product string, so don't hard-code
  them. `bench rescan` after a reset or re-enumeration; the inventory timestamp shows the last scan.
- Set a unique `BENCH_AGENT` per job; it shows as the lock owner.
- Take one `bench lock PLACE` for a whole batch and `bench unlock` at the end, even after a failure.
  Single commands also take the lock, so two clients on one device queue instead of colliding.
- Exit 75 = busy: use `--wait`. Never break another client's lock.

### Analog patching
- Make no assumptions about analog patching. `wiring.json` and the ANALOG column are the last
  declared state, not a guarantee, and cables move between test scenarios.
- If a test needs specific patching (an audio loopback, a signal into an input, an output into the
  bench line in), confirm it with the operator before running.
- Every result row that uses an input says how it was fed.
- Update `wiring.json` whenever you rewire, then `bench rescan`.

### Loading firmware and patches
- Build on the client, never on the bench.
- Guideline: load to RAM (FirmwareSender `-run` or the UPLOAD+RUN sysex) rather than storing a patch
  or flashing firmware. Store or flash only when the task needs it, and say so in the results.
- Hard rule: never flash a `.bin` to 0x08000000 on an OWL (that's the bootloader).
- Use `CONFIG=Release` for OwlProgram builds: Debug test builds overflow PATCHRAM.
- Block size: the BS sysex changes it in RAM and restarts the patch; saving it is a separate store
  command. Set the device's own block size back at the end.

### Recording benchmarks
- Every result records: firmware version, platform (OWL1/2/3), product, MIDI port, block size.
- Record each image's size and sha256. A size jump between runs explains load changes faster than
  the device does.
- For streamed rows, record the achieved MIDI stream rate, not only the requested one.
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
- An OWL that drops into its bootloader shows as `owl-boot-NNNN`. Bring it back with the reset sysex
  (no SWD): `printf '\xf0\x7d\x52\x7d\xf7' > reset.syx; bench midi-send owl-boot-NNNN reset.syx; bench rescan`.
  Then load a light patch before measuring again.
- If the reset sysex doesn't bring it back, stop and ask: `bench reset` (SWD) needs the operator's OK.
- A device that has just overrun repeatedly is not yet known-good: check its status before trusting
  the next figure.

## Known limitations

- **Bootloader rename breaks the lock.** When an OWL drops to its bootloader its place changes
  (`owl-wizard-1234` -> `owl-boot-1234`). A batch holding the old place loses it mid-run, and the new
  place is unlocked. Fix: key places on the USB serial and show the bootloader as state.
- **`bench lock` never expires.** A client that dies or forgets `bench unlock` leaves the place
  locked until someone runs `bench release --force`. Single commands are safe (released on exit or
  ssh drop), but a hung command holds its lock while its ssh connection lives; there is no timeout.
- **Default identity is shared.** Without `BENCH_AGENT`, the identity is `user@client-hostname`, so
  all agents on one client pass each other's locks.
- **No queue.** `--wait` polls, so waiting clients aren't served in order. labgrid reservations
  (`labgrid-client reserve --wait`) would give a fair queue.
- **Locks are per place, not per shared resource.** The bench's own line in/out isn't a place, and
  nothing locks the whole host for timing-sensitive runs, so a job on one DUT can load the CPU and
  USB while another is being measured.
- **Cooperative only.** `bench run` and `bench ssh` can reach any device on the host; the lock only
  protects clients that go through the named place.
- **MIDI streamer lag.** A Python MIDI streamer on a low-power host can fall behind a 1 ms period
  under load, which lightens a "storm" row. A precomputed stream sent with `amidi`, or a small C
  streamer, holds the rate better.
- **Work dirs** under `/srv/hil/work` are never cleaned automatically.
- **Builds moving between owl-dsp checkouts.** OwlProgram's `Libraries/lib/<platform>` dependency
  files keep the old owl-dsp path. Clean them (and `Build/`) when switching `OWL_DSP`.
- `labgrid-client resources` lists the debuggers but not the USB audio inputs; `hil` uses its own
  inventory, so this doesn't affect locking.

## Optional: low-power host tuning

What the reference bench uses to stay quiet when idle: hd-idle (spin down after 10 min), `/` mounted
`noatime,commit=600`, `vm.dirty_writeback_centisecs=6000`, `/tmp` on tmpfs, journald
`Storage=volatile`, zram swap ahead of disk swap, smartd daily, unattended upgrades at night, and no
always-on containers.
