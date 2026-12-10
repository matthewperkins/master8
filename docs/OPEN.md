# What is verified and what is not

As of 2026-12-04. The device questions themselves are in `HANDOFF.md`, under "Still unknown".

## Verified

- Windows 10 (rig, Zig 0.17.1): `zig build` and `zig build test` pass.
- `m8ctl ports` lists the rig's ports through SetupAPI. COM1 (motherboard UART) is shown as the
  DB-9 route, and COM4 is flagged as Intel AMT Serial-over-LAN.
- With the Master-8 plugged in by USB, `m8ctl ports` lists it as COM3, `067B:2303`. The
  hardware ID is `USB\VID_067B&PID_2303&REV_0202`: an old PL-2303HXA/XA chip.
- Windows 10 driver: Prolific 3.8.43.0 (2024-05, `oem94.inf`) is installed and refuses this chip
  (code 10). Opening COM3 fails, so nothing reaches the box.
- `m8ctl probe` refuses COM4 (AMT), refuses to guess when there is no PL-2303 port, and reports
  PortNotFound for a missing port.
- Cross-builds for x86_64-linux-gnu and aarch64-macos compile and link.

- After the legacy driver 3.3.11.152 was installed (via johnstevenson/pl2303-legacy 1.1.0),
  COM3 works.
- **Probe on the real box, 2026-12-04, USB, 19200 8N1** (captures in `testdata/`):
  - The box had been set to **7** data bits. Its replies read as 8N1 were garbled
    (`testdata/probe-2026-12-04-box-at-7bit/`), even though it understood our 8-bit commands.
    The owner set it to 8N1 on the panel (BT 8, PR 0, SB 1).
  - `H A E`, `H 1 E`, `H X E` and `H E` replies are captured in
    `testdata/probe-2026-12-04-8N1/`.
    - Lines end CR LF.
    - Values are a 4-digit mantissa plus a negative exponent: `0008. -3` = 8 ms. Unset
      values read `FFFF. FF`.
    - Modes seen: `OF`, `TR`, `TG`.
  - Commands sent at full speed with no gaps work (`H1E` paced and unpaced gave identical
    replies). Spaces are ignored.
  - The `H A E` reply **pauses about 630 ms** after the connection table, then sends the
    channel lines about 27 ms apart. The whole reply takes about 1.2 s. `device.zig`
    therefore stops reading when the reply is complete (`readback.complete`), not after a
    short silence.
  - `m8ctl dump` (device layer) works on the real box.
  - `B 1 E` then `Y`, and `H 1 E` with echo on, produced no echo. It is not yet known what
    the echo sends.

- **First writes, 2026-12-04, channels 7 and 8 only**, each read back and matching:
  `O7E`, `G8E`, `D85E3E` (5 ms), five manual triggers `8`, `I7500E3E`, `F7E`, `X78E`.
  - **Scope:** ch 8 follows ch 7 through the internal connection, with its rising edge about
    **120 µs** after ch 7's (owner's reading, by eye on the scope). The manuals give no
    figure for this.
  - **Consequence for timing:** a channel triggered through an internal connection lags its
    source by about 120 µs. To record when a stimulus happened, record the stimulating
    channel's own output (split it with a BNC T), not a connected copy.
  - Then `XX78E` (disconnect, the manual's form), `O7E`, `O8E`: all read back as sent.
  - Not yet checked: the five single 5 ms pulses, and the pulse widths on analog inputs 7
    and 8 in a recording.

- **Linux, 2026-12-10** (CachyOS, kernel 7.3, Zig 0.17.1, the same box on USB): `zig build`
  and `zig build test` pass (21 tests). `m8ctl ports` finds the PL-2303 as `/dev/ttyUSB0`
  through sysfs. `m8ctl dump --port /dev/ttyUSB0 --baud 19200` returned the whole paradigm
  and the connection table, so `serial_posix.zig` works at 19200 8N1 for read-backs. Access
  came from the udev rule `70-master8.rules` (uaccess, and a `/dev/master8` link); no group
  change. Nothing has been written to the box from Linux yet.

## Not yet tried
- The `B 1` echo during value entry. Modes not seen yet: FR, DC, GT. A mantissa with digits
  after the decimal point.

## Guesses in the code, to settle on the box (channels 7 and 8)

`sim.zig` reproduces the captured `H A E`, `H 1 E`, `H X E` and `H E` replies byte for byte.
These parts of it are guesses:

1. ~~Direction of the connection table.~~ **Verified 2026-12-04**: rows are sources. After
   `X 7 8 E` the mark appeared in row 7, column 8.
2. **Mode codes DC and GT** for DC and gate. OF, TR, TG and FR have been seen (FR on
   2026-12-04, channels 7 and 8 set to free-run from the panel).
3. **How a decimal mantissa is stored.** The guess is that `D 7 1.4 E 3 E` reads back as
   `0014. -4`.
4. **What happens on a limit error.** The guess is that the box refuses the new value and
   keeps the old one, besides showing `Xc Err`.
5. **The order of modes in the `H E` reply.** TG before TR was seen; the rest is guessed.
6. Whether `Z a b E` disconnects like `X X a b E`, and whether an empty exponent means 0.
   The code sends only the manual's forms, so neither matters yet.
- Whether Windows sleeps of 1–2 ms between characters are really that short. The probe calls
  `timeBeginPeriod(1)`, and the log records how long each command took to send.
- Linux: writes (set, mode, trigger, connect) and the probe have not been run; see above for what has.
- macOS: never run. Whether it drives a PL-2303 without Prolific's driver.
