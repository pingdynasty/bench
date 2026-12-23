---
name: hil-bench
description: Use the HIL test bench ("bench", a Linux host on the LAN) to flash, reset, run, benchmark and capture MIDI/audio from real hardware DUTs (Rebel Technology OWL devices, STM32 via ST-Link SWD), interactively or as queued overnight jobs. Use when a task needs hardware-in-the-loop testing, on-device benchmarks, flashing firmware, or checking device output.
---

# HIL bench

`bench` (on PATH) drives a shared bench over ssh. Other agents use it at the same time, and the
operator swaps devices between test scenarios.

## Start every session like this
```
export BENCH_AGENT=<short-unique-name-for-this-task>   # required; shows as owner of your locks and jobs
bench list                                            # what is connected right now, who holds it, queue length
bench show PLACE                                      # wiring, notes, probe, environment of one place
```
Never hard-code place names from an earlier session: read them from `bench list`. Names are stable
per device (a device keeps its name in its bootloader, where `bench list` marks it `[BOOT]`).

## Interactive command or job?
- **Interactive** (`bench run`, `flash`, `midi-send`, `record`, ...): for short steps. The command
  holds its place while it runs; if you are interrupted or your connection drops, it stops and the
  place is released.
- **Job** (`bench submit`): for anything long, unattended or overnight. It queues, runs on the bench
  with no time limit, survives your connection dropping, and keeps its output and files.

```
J=$(bench submit --name macro-cpu -f build/Macro.syx -f bench.sh PLACE -- sh bench.sh)
bench log -f "$J"        # follow; exits with the job's exit code when it ends
bench wait "$J"          # or just block for the exit code
bench fetch "$J" results # job.json, output.log and the job's files -> ./results
bench jobs               # your and others' queued/running/recent jobs
bench cancel "$J"
```
Inside a job script, `bench` works exactly as on the client (`bench midi-send "$HIL_PLACE" x.syx`),
files given with `-f` are in the current directory, and the job's places need no extra locking.

## Locks and waiting
- Every command and job takes its places' locks for its duration; shared resources (e.g. the bench
  line in/out, `audio-pch`) are added automatically.
- Commands fail fast when busy (exit 75); add `--wait 10m` (or `forever`) to queue. Jobs queue by
  default. The queue is first come, first served.
- Several steps that must not be interleaved with other agents: `bench lock PLACE` ... `bench unlock PLACE`.
  A session lock lapses after 1h without a command (`--idle 4h` to change); you then get exit 76 and
  must re-check the device before trusting it. Always unlock when done, even after a failure.
- Timing-sensitive benchmarks: `--exclusive` (on `run` or `submit`) waits until nothing else runs on
  the bench and keeps it that way.
- Never break another agent's lock or cancel their job. If a place stays busy, report it.

## Commands
```
bench run [--wait D] [--exclusive] PLACE[,PLACE] -- CMD...
bench flash PLACE fw.elf [--addr A]          bench reset PLACE           (SWD; .bin needs --addr)
bench midi-send PLACE patch.syx              bench midi-dump PLACE SECONDS [out.syx]
bench record PLACE SECONDS out.wav           (DUT USB audio)
bench play PLACE in.wav                      bench analog-record PLACE SECONDS out.wav
bench loop PLACE in.wav out.wav [usb.wav]    (play through the DUT, record its analog [+USB] output)
bench put FILE... / bench get PATH [DIR]     (your work dir on the bench, $HIL_WORK)
bench rescan [--probe]                       bench help
```
Local input files are uploaded for the command; outputs come back to the local paths you give.
Tools on the bench for `bench run` and jobs: openocd, probe-rs (cargo-flash, cargo-embed), st-flash,
FirmwareSender, dfu-util (`-d 0483:df11`), amidi, arecord/aplay, sox, sigrok-cli, python3 with mido/rtmidi, jq. Run probe tools
inside `bench run PLACE` (or a job) so the place is locked; `probe-rs list` shows the probe's
serial in probe-rs' own format.
Inside `bench run`/jobs: HIL_PLACE HIL_SERIAL HIL_MIDI HIL_ALSA HIL_ANALOG_OUT HIL_ANALOG_IN HIL_OPENOCD
HIL_PROBE_SERIAL HIL_WORK HIL_AGENT HIL_JOB, e.g. `bench run P -- sh -c '$HIL_OPENOCD -c "init; mdw 0x08000000 4; shutdown"'`.

## Exit codes
0 ok, or the command's own code (128+N if killed by signal N) · 64 usage · 66 no such place/job ·
69 bench service unavailable, or job interrupted (resubmit) · 75 busy · 76 your session lock lapsed ·
77 not yours · 130 cancelled.

## Rules
- **Make no assumptions about analog patching.** The ANALOG column is the last declared wiring, not a
  guarantee. If a test needs specific patching (a loopback, a signal into an input), confirm it with
  the operator first, and record in the results how each input was fed.
- Never flash a `.bin` to 0x08000000 on an OWL - that's the bootloader (bench refuses it). Prefer `.elf`/`.hex`.
- Guideline: load patches to RAM (UPLOAD+RUN sysex, FirmwareSender `-run`) rather than storing or
  flashing. Store or flash only when the task needs it, and say so.
- Build on the client, never on the bench.

## Recording benchmarks
- Every result records firmware version, platform (OWL1/2/3), product, MIDI port and block size,
  plus each image's size and sha256. Devices drift between runs; a size jump explains a load change
  faster than the device does.
- OWL status reply: `CPU: n% Memory: m[ Overruns: k]`. Firmware version: CC 67 = 0x20. Settings
  (including `BS`, block size): CC 67 = 3.
- The overrun count at the first poll includes the load; only overruns after it reject a row.
- `Error 0x60` is a patch overrun and gives no figure: load a light patch straight away and read the
  status before the next row.
- For streamed CC rows, record the achieved stream rate: the bench's Python MIDI streamer can fall
  behind a 1 ms period. Use `--exclusive` for timing-sensitive rows.
- The firmware pulls parameters back to the physical knob positions, so CC settings don't stick on
  a device with knobs: send sweeps as CC streams and note the knob positions.
- Compare like with like (build, block size, firmware). When a figure moves, A/B old and new builds
  on the same device before blaming the device. Restore the device's block size at the end.
- In an A/B, check that the two builds are the same design, not only different library trees. To
  isolate a library change, also build the old patch source against the new libraries.
- A bigger image isn't a heavier one: diff the symbols (`nm --size-sort`) before guessing.
- Use `CONFIG=Release` for OwlProgram builds: Debug test builds overflow PATCHRAM.

## Recovery
- An OWL that drops into its bootloader keeps its place name and shows `[BOOT]`. Bring it back with
  the reset sysex: `printf '\xf0\x7d\x52\x7d\xf7' > reset.syx; bench midi-send PLACE reset.syx; bench rescan`.
  Then load a light patch and check its status before measuring again.
- If that doesn't work, stop and ask: `bench reset` (SWD) needs the operator's OK.

Generate analog test signals with sox on the client, e.g.
`sox -n -r 48000 -c 2 -b 16 sweep.wav synth 2 sine 100-8000 vol 0.3`; keep them at or below vol 0.5.
