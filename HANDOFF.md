# Handoff: a Master-8-cp control program (Zig, Windows / macOS / Linux)

To whoever builds this: read `README.md` in this folder first. It holds everything known about
the device and its protocol. The sources behind it are in `reference/` (manuals, AMPI's SDK, and
community code). This note covers what to build, why it is built this way, and what is still
unknown.

## The goal

The owner has an older **A.M.P.I. Master-8-cp** 8-channel pulse stimulator. Its rear panel has a
square USB-B port and a DB-9 RS-232 port, with a toggle switch to choose between them. They want:

1. **A program to control it by hand**: a GUI showing all 8 channels of the current paradigm
   (mode, duration, interval, delay, M), the internal trigger connections, and paradigm switching.
   It needs manual trigger buttons and an all-off button.
2. **Control from their recording software, dimna** (`~/dimna`): an open-source Zig program that
   acquires, displays and records from an Open Ephys board on Windows 10/11, macOS (Apple
   silicon) and Linux (Wayland). Its README and `docs/` describe it.

All three platforms are required, with the same behaviour on each, just as dimna does it.

## Language: Zig

- **dimna is Zig** (`minimum_zig_version = "0.17.1"`). Its own platform layers already exist and
  have been tried on all three systems: Win32/AppKit/Wayland windows, Vulkan/Metal drawing,
  DirectWrite/Core Text/fontconfig text (`src/gui/`, `src/os_*.zig`). If the Master-8 code is a
  Zig module, dimna can import it directly: no FFI, no second toolchain, one build. The
  standalone GUI can reuse dimna's window, drawing and text code instead of adding a toolkit.
- **The serial port needs nothing outside the standard library and OS calls**: termios on
  Linux and macOS, `CreateFileW`/`SetCommState` on Windows. A crate or library buys almost
  nothing here.
- Zig cross-compiles all three targets from one machine, which dimna already relies on.
- **Rust** would have a mature `serialport` crate and egui. It loses on dimna integration (a C
  ABI boundary and two toolchains in one build). **C** has no advantage over Zig and loses its
  safety checks and build system.
- Zig 0.17's standard library has changed recently (for example the `Io` interface: dimna calls
  `file.sync(io)`). **Copy dimna's idioms rather than older Zig examples from the web.** Build
  with the same Zig version dimna pins.

## What is known about the device (details in README.md)

- **The protocol is ASCII keystrokes.** One letter per front-panel key (Appendix C table in
  README). Sending the letter is exactly the same as pressing the key. Spaces are ignored. There is
  no framing, checksum or acknowledgement.
  - Time values are mantissa, ENTER, exponent, ENTER, with exponent 0 = s, 3 = ms, 6 = µs.
    Example: `D 2 1.4 E 3 E` sets the duration of channel 2 to 1.4 ms.
  - A single digit `c` triggers channel c by hand.
  - `A p E` switches paradigm, after which you must **wait about 100 ms** before the next command.
- **Read-back**:
  - `B 1 E` makes the box echo its front-panel display text; `B 0 E` stops it.
  - `H A E` dumps the whole current paradigm.
  - `H c E` gives one channel.
  - `H X E` gives an 8×8 connection table using `*` and `+`.
  - CHECK replies come even when B=0.
  - `B 2 E` is needed only to stream the clock or stop-watch.
- **Limits** are in README Table 1, including the cross-parameter rules (Interval > Duration +
  9 µs, or + 59 µs in TRAIN, and so on). On a violation the box shows `Xc Err`.
- **USB = Prolific PL-2303** USB-to-serial bridge (USB VID `067B`, PID `2303`). It is the same
  protocol as the DB-9 port. Serial settings are 19200 8N1 with no flow control (as the Brody
  Lab code used it) and can be changed from the front panel. 9600 is the other likely value.

## Still unknown: verify these on the hardware before relying on them

The first deliverable should therefore be a **probe tool** (step 1 below). These cannot be
settled from documentation:

1. The baud rate and format this unit is set to. The owner can press ALL twice on the panel
   to see it.
2. **The exact text the box sends back**: the `H A E` dump, `H c E`, the `B 1` echo, and the
   line endings. No source documents the format, and the GUI's state parser depends on it.
3. Whether the box can take a whole command string at full speed, or needs gaps between
   characters. It is an old microcontroller. Make an inter-character delay configurable,
   defaulting to about 2 ms, then measure.
4. Whether `Z a b E` and `X X a b E` both disconnect. Whether an ENTER with no digits before it
   means exponent 0 (the Brody code relies on this; the manual never shows it).
5. Whether the rear USB/Serial toggle needs a power cycle.

## USB vs DB-9: one protocol, two connectors

Both rear connectors carry the **same serial byte stream**. The USB port is a Prolific PL-2303
USB-to-serial bridge inside the box, so the PC sees it as an ordinary serial port: `COMn`,
`/dev/ttyUSB*`, `/dev/cu.usbserial-*`. The DB-9 brings out the RS-232 signals directly. The
rear toggle selects which connector feeds the box's UART. That is inferred and not stated in
any manual; confirm it with the probe. **The program has no separate code paths for the two
connectors.** It opens a serial port by name. Only port discovery differs: PL-2303 VID:PID for
USB, any port for DB-9.

- **USB is the default.** It needs one plain cable, and modern computers have no DB-9.
- **Reasons to use the DB-9 instead:**
  1. Windows refuses the box's (probably old) PL-2303 chip ("PHASED OUT", code 10). An
     FTDI-based USB-RS232 adapter on the DB-9 avoids Prolific's drivers on all three OSes.
  2. Ground-loop hum in the neural recording. Neither connector isolates the stimulator's
     ground from the PC's. An **isolated** USB-RS232 adapter on the DB-9 is the simple fix.
- The DB-9 needs a **null-modem** cable or adapter (TX↔RX crossed). Use no hardware flow
  control. With 3-wire wiring, the old manual says to jumper RTS–CTS on the Master-8 side.
- **The owner's hardware:** a **SUNIX SUX-SER6427AL(B)** PCIe serial card on a half-height
  (low-profile) bracket. Its chips:
  - **SUNIX SUN2212**: the PCIe UART controller.
  - **Sipex SP3243EB**: the RS-232 line driver/receiver at the DB-9.
  - Chip date codes are from 2017, so the card is newer than its age suggests.
  - It was **not installed** in the Linux machine on 2026-12-04: `lspci` showed no SUNIX
    device (PCI vendor `1fd4`).
  - If fitted, check `lspci -nnk` to see whether the kernel's `8250_pci` driver claims it (it
    should appear as an extra `/dev/ttyS*`). If not, SUNIX has its own Linux driver. On Windows
    it needs SUNIX's driver and appears as `COMn`.
  - It cannot help on the Apple-silicon Mac, which has no slots.
  - The owner finds the low-profile bracket annoying, so a USB route is likely the everyday one.
- Timing is the same either way. Both go through USB on the PC side, except a native card,
  which is slightly better but still not something to timestamp stimuli with. Take pulse
  times from the board's TTL/ADC input.

## Platform notes for the serial port

- **Linux**: the in-kernel `pl2303` driver gives `/dev/ttyUSB*`. The user must be in `uucp`
  (Arch) or `dialout` (Debian/Ubuntu). termios settings: raw mode, `B19200`, CS8, no parity,
  1 stop bit, `CLOCAL|CREAD`, no CRTSCTS, no IXON/IXOFF. Find the device by VID:PID through
  `/sys/class/tty/*/device/../idVendor`, or let the user pick it.
- **macOS**: use `/dev/cu.usbserial-*`, **not** `tty.*` (opening `tty.*` blocks waiting
  for carrier). Use the same termios code as Linux. The baud constants differ; `IOSSIOSPEED` is
  only needed for non-standard rates. **Unverified:** whether current macOS drives a PL-2303
  without Prolific's driver (Prolific ships a DriverKit app). Check this with the owner's Mac.
- **Windows**: open `\\.\COMn` with `CreateFileW`, then call `GetCommState`/`SetCommState`
  (DCB: 19200, 8, NOPARITY, ONESTOPBIT, fOutxCtsFlow/fOutxDsrFlow/fDtrControl/fRtsControl
  off or "enable" only), `SetCommTimeouts` for non-blocking reads, and `PurgeComm`. List ports
  with SetupAPI or `HKLM\HARDWARE\DEVICEMAP\SERIALCOMM`.
  - **Known trap:** Prolific's current Windows drivers refuse older PL-2303HXA/XA chips, the
    kind a unit from about 2010 probably has. Device Manager shows "PHASED OUT… code 10". The
    fix is an older Prolific driver (3.3.2.x). AMPI's own copy is in
    `reference/ampi_software/extracted/USB2_driver/` (v1.2.10, very old, not checked on Windows 11).
    Put this in the user docs.
- The DB-9 route on any OS is just another serial port (built-in or any USB-RS232 adapter).
  It needs a **null-modem** cable (TX↔RX crossed). The same code handles it.

## Suggested structure

```
src/
  serial.zig          // open/configure/read/write/close; one interface
  serial_posix.zig    // Linux + macOS termios
  serial_windows.zig  // Win32 COM
  ports.zig           // enumerate candidate ports (PL-2303 VID:PID first)
  protocol.zig        // pure: typed commands -> key strings; limit validation; no I/O
  readback.zig        // pure: parse H A E / H c E / H X E / B1 echo text -> state
  device.zig          // a Master8: pacing, 100 ms paradigm wait, write log, read-back sync
  sim.zig             // fake Master-8: parses keystrokes, keeps state, answers CHECKs
  cli.zig             // m8ctl: send/probe/dump/trigger/set ... (scriptable)
  gui/...             // channel table, connection matrix, paradigms, triggers, all-off
```

- **`protocol.zig` and `readback.zig` are pure and fully unit-tested.** Number formatting
  matters: pick the exponent (0/3/6) so the mantissa reproduces the value exactly. The device's
  resolution is about 4 digits of mantissa. Round, then reject what can't be represented, rather
  than sending something the box will silently round. Check every value against Table 1 and the
  cross-parameter rules **before** sending.
- **`sim.zig`**, as dimna has simulated headstages: everything except the physical port should
  run and be testable with no box attached. Its CHECK output should be replaced by real
  captured text once step 1 has produced it.
- Keep the **library free of GUI and dimna dependencies**, so dimna can import it as a module
  (`build.zig.zon` path or git dependency).

## Order of work

1. **Probe tool (`m8ctl probe`), before anything else.** It tries 19200 and 9600 at 8N1, sends
   `H A E`, `H 1 E`, `H X E`, then `B 1 E` with a few harmless keys such as `Y` (clear display),
   then `B 0 E`. It saves the raw bytes (hex and text, with timestamps) to a file. The owner
   runs it on the real box, and that output becomes the readback parser's test fixtures. The
   probe must **only read and clear the display**, never change settings.
2. `protocol.zig` + tests, `sim.zig`, then the CLI (`set`, `mode`, `trigger`, `connect`,
   `paradigm`, `dump`, `off`).
3. The GUI, reusing dimna's GUI layers if they can be pulled out cleanly. Look at
   `~/dimna/src/gui/` and `control.zig` before deciding. Otherwise use the smallest thing that
   runs on all three.
4. dimna integration. Two parts:
   - A Master-8 section in dimna's control window: current paradigm summary, trigger and
     all-off buttons.
   - **Log every command sent, with dimna's sample clock, into the recording.** Look at
     dimna's `events.zig` / `notes.zig` / `record.zig` for where this belongs.
5. Packaging alongside dimna's (`~/dimna/packaging`).

## Rules for this project

- **This drives a stimulator that may be connected to an animal during a recording.**
  - Never send anything on connect except read-backs.
  - Never send `O A A E` / `O A A A E` (clear paradigm / clear all memory) or switch paradigm
    without the user confirming.
  - Keep a one-click / one-key **all-off (`O A E`)** visible at all times.
  - After sending settings, read them back and show any difference or `Err`.
- Serial-sent triggers jitter by milliseconds through USB. **Never present PC-side
  trigger times as stimulus times.** For timing, the Master-8 output (or a TRIG copy of it,
  through an internal connection) should be wired into an Open Ephys TTL/ADC input. dimna
  already records and triggers on those. Say so in the docs.
- Follow dimna's conventions: its docs style (`~/dimna/docs/`), its config file
  (`~/.config/dimna/config.toml`) if settings are shared, and its habit of writing down what was
  verified and what was not (`docs/OPEN.md`). State clearly anything not yet tried on real
  hardware or on a given OS.
- Ask the owner before committing or pushing anything.
