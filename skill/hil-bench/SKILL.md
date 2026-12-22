---
name: hil-bench
description: Use the HIL test bench ("bench", a Linux host on the LAN) to flash, reset, run, benchmark and capture MIDI/audio from real hardware DUTs (Rebel Technology OWL devices, STM32 via ST-Link SWD). Use when a task needs hardware-in-the-loop testing, on-device benchmarks, flashing firmware, or checking device output.
---

# HIL bench

The `bench` command (on PATH) talks to the bench over ssh. Connected devices change between
test scenarios, so **always start with `bench list`** - never hard-code place names.

## Rules
- Set a unique identity first: `export BENCH_AGENT=<task-or-agent-name>` (shows in lock owner).
  Without it every agent on the machine shares one identity and their locks don't separate them.
- Every command takes the place's lock for its duration. Exit **75 = busy**: retry later or pass
  `--wait SECONDS` right after the subcommand. Don't break other agents' locks; only use
  `bench release --force PLACE` for a lock that is clearly stale and owned by you.
- For a batch: one `bench lock PLACE` ... `bench unlock PLACE`, and always unlock, even after a
  failure. A `bench lock` does not expire: if you die without unlocking, the place stays locked
  until the operator releases it.
- **Make no assumptions about analog patching.** The ANALOG column is the last declared wiring,
  not a guarantee. If a test needs specific patching (a loopback, a signal into an input), confirm
  it with the operator first, and record in the results how each input was fed.
- Never flash a `.bin` to 0x08000000 on an OWL - that's the bootloader. Prefer `.elf`/`.hex`.
- Guideline: load patches to RAM (UPLOAD+RUN sysex, FirmwareSender `-run`) rather than storing
  or flashing. Store or flash only when the task needs it, and say so.
- Build on the client, never on the bench.

## Commands
```
bench list                               # PLACE, kind, device, SWD yes/-, MIDI port, audio, analog, owner
bench run [--wait S] PLACE -- CMD...     # run CMD on bench; env: HIL_PLACE HIL_SERIAL HIL_MIDI
                                         #   HIL_ALSA HIL_PROBE_SERIAL HIL_OPENOCD HIL_WORK
bench flash PLACE fw.elf                 # copy + program via SWD, verify, reset (.bin needs --addr)
bench reset PLACE                        # SWD reset (operator's OK first, see Recovery)
bench midi-send PLACE patch.syx          # send sysex (e.g. OWL patch upload)
bench midi-dump PLACE SECONDS            # hex dump of MIDI from the DUT (OWL status/sysex, CPU load)
bench record PLACE SECONDS out.wav [arecord args]   # record DUT USB audio to a local file
bench play PLACE in.wav                  # play into the DUT's analog input (places with ANALOG=yes)
bench analog-record PLACE SECONDS out.wav           # record the DUT's analog output
bench loop PLACE in.wav out.wav [usb.wav]           # play in.wav through the DUT, record analog out
                                         #   (+ the DUT's USB audio); recording starts 0.5 s before playback
bench put FILE... / bench get REMOTE [DIR]          # move files to/from $HIL_WORK on bench
bench rescan [--probe]                   # re-discover (automatic on plug/unplug)
```
`HIL_OPENOCD` is a ready openocd command line for the place's probe, e.g.
`bench run P -- sh -c '$HIL_OPENOCD -c "init; mdw 0x08000000 4; shutdown"'`.

## Places
- `owl-<product>-<serial4>`: an OWL DUT (USB MIDI + USB audio; SWD if a probe is wired to it -
  pairing is automatic via the STM32 unique ID). The name follows the USB product string, so an
  OWL in its bootloader shows as `owl-boot-<serial4>` - and that is a different, unlocked place.
- `swd-<probe4>`: an SWD probe attached to a non-OWL target.
- `scope-<serial4>`: Rigol scope (USBTMC), when connected.

Generate analog test signals with sox on the client, e.g.
`sox -n -r 48000 -c 2 -b 16 sweep.wav synth 2 sine 100-8000 vol 0.3`. Keep test signals at or
below vol 0.5 to avoid clipping a DUT input fed from a 0 dB line out.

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
  behind a 1 ms period.
- The firmware pulls parameters back to the physical knob positions, so CC settings don't stick on
  a device with knobs: send sweeps as CC streams and note the knob positions.
- Compare like with like (build, block size, firmware). When a figure moves, A/B old and new builds
  on the same device before blaming the device. Restore the device's block size at the end.
- In an A/B, check that the two builds are the same design, not only different library trees. To
  isolate a library change, also build the old patch source against the new libraries.
- A bigger image isn't a heavier one: diff the symbols (`nm --size-sort`) before guessing.
- Use `CONFIG=Release` for OwlProgram builds: Debug test builds overflow PATCHRAM.

## Recovery
- An OWL that drops into its bootloader comes back with the reset sysex, no SWD:
  `printf '\xf0\x7d\x52\x7d\xf7' > reset.syx; bench midi-send owl-boot-NNNN reset.syx; bench rescan`.
  Then load a light patch and check its status before measuring again.
- If that doesn't work, stop and ask: `bench reset` (SWD) needs the operator's OK.

Bench tools available to `bench run`: openocd, st-flash, amidi, arecord/aplay, sox, sigrok-cli,
python3 with mido/rtmidi, jq. Full reference: README.md in the bench repo.
