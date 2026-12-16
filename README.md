# Master-8-cp: control reference

What has been found about driving an A.M.P.I. Master-8-cp from a computer, gathered on
2026-12-04 for a control program (GUI and/or a link from dimna). The source files are in
`reference/`.

**Driving it by hand:** `m8ctl panel` puts the front panel on the keyboard, one letter per key; see
[docs/panel.md](docs/panel.md).

## The short version

- **The protocol is plain ASCII keystrokes.** Every front-panel key has a one-letter code.
  Sending that letter over the serial line acts exactly like pressing the key, so any
  sequence you can type on the panel you can send from a program. There are no framing
  bytes, no checksum and no handshake. The box is "always listening".
- **USB and DB-9 are the same UART.** AMPI's USB driver (`reference/ampi_software/USB2_driver.zip`)
  is the stock **Prolific PL-2303** USB-to-serial driver. On Linux the in-kernel `pl2303`
  driver handles it as `/dev/ttyUSB*`, so no AMPI software is needed. Either connector
  carries the same ASCII protocol (the rear toggle picks which one feeds the UART; this is
  inferred, not stated in a manual).
- **Serial settings** can be changed from the front panel (Appendix B below). The Brody Lab code
  uses **19200 baud, 8 data bits, no parity, 1 stop bit, no flow control**, and AMPI's old BASIC
  example uses 9600 8N1. Check what your box is set to before connecting (see below).
- **AMPI's SDK** (`AmpiLib.dll`, COM ProgID `AmpiLib.Master8`) is a Windows-only Delphi
  COM wrapper around the same keystrokes. It is useful as a reference for which operations
  exist. It is not needed.

## Sources

| What | Where | Notes |
|---|---|---|
| **Old Master-8-cp manual (RS-232 era)**: the key reference | `reference/manuals/Master-8_manual_ucsd_scan.pdf`, OCR in `Master-8-cp_manual_ucsd_scan_OCR.txt` | From [UCSD neurophysics](https://neurophysics.ucsd.edu/Manuals/Master%208/Master%208%20Eight%20Channel%20Programmable%20Pulse%20Generator.pdf). It covers RS-232 pinout, baud setup, the **key-code table**, read-back (`B` codes) and programming notes. The OCR of the code table is garbled; the table below was read from the page image. |
| Current manual (2006, USB era) | `reference/manuals/Master-8_manual_ampi.pdf` / `.txt` | From [ampi.co.il/user-manuals](https://www.ampi.co.il/user-manuals). Modes, parameters, limits and keystroke examples. It drops the protocol appendices. |
| AMPI SDK (two copies, 2012) | `reference/ampi_software/extracted/Master_8_SDK_*` | `Ampilib.doc` is the API manual. The examples are in MATLAB, VBScript, C# and LabVIEW. The "downloadspage" copy adds `AmpiLib64.dll`. From [master-8-downloads](https://www.ampi.co.il/master-8-downloads) and [master-8-sdk](https://www.ampi.co.il/master-8-sdk). |
| AMPI "Master-8 Control" GUI installer | `reference/ampi_software/extracted/Master-8_Control_Setup/Setup.EXE` | A Windows program, not inspected further. |
| USB driver | `reference/ampi_software/extracted/USB2_driver/` | Prolific PL-2303 (`ser2pl.sys`), v1.2.10. |
| **effigies/Master8** (Python, 2016) | `reference/community/effigies-Master8/Master8.py` | [github](https://github.com/effigies/Master8). A pyserial port of the SDK API, written in Python 2. It adds the vp-only codes `V` (voltage) and `J` (ΔV). Its author says it was little tested. |
| **Brody Lab ExperPort `Master8.m`** (MATLAB) | `reference/community/BrodyLab-ExperPort/Master8.m` | [github](https://github.com/Brody-Lab/ExperPort_public/blob/master/Modules/Master8.m). Real rig code over a raw serial port at 19200 8N1. It shows the actual strings sent and parameter-limit checks. |
| dpacheco0921/Master8_obj_MatLab | `reference/community/dpacheco0921-Master8_obj_MatLab/` | [github](https://github.com/dpacheco0921/Master8_obj_MatLab). A MATLAB class over the AmpiLib COM object, so it shows usage patterns only. |
| Others seen, not copied | [cocoanlab/apfmri_preprocessing](https://github.com/cocoanlab) uses `AmpiLib.Master9`. [bradmonk/optotrack](https://github.com/bradmonk/optotrack) holds a copy of the same SDK. | |

## Physical link

- **USB**: PL-2303 bridge. On Linux, `dmesg` should show `pl2303 converter now attached to ttyUSB0`.
  Add yourself to the `uucp` group (Arch) or the `dialout` group (Debian) for access.
- **DB-9 (RS-232)**: the old manual gives a **DB-25** pinout. Pin numbers differ on DB-9, but the
  signals match. Minimum wiring is TX, RX and signal GND, crossed as a null-modem
  (Master TX → PC RX). With 3-wire wiring the manual says to jumper **RTS–CTS on the
  Master-8 side**. A full cable also carries RTS/CTS/DSR/DTR. In software, use **no flow
  control**. AMPI's BASIC example opens the port with `CS,DS` suppressed.

### Appendix B: checking/setting baud and format from the front panel

1. Press **ALL twice**: the current baud rate is shown. Each further ALL steps through
   75, 110, 150, 200, 300, 600, 1200, 2400, 4800, 9600, 19200. Press **ENTER** to latch it.
2. ALL toggles **7/8 data bits**, then ENTER.
3. ALL cycles **parity** (0 none, 1 odd, 2 even), then ENTER.
4. ALL toggles **1/2 stop bits**, then ENTER.
5. Press CLEAR-DISPLAY. Verify with **CHECK, ALL, ENTER**.

Recommended: 19200, 8, 0 (none), 1.

## Key codes (Appendix C)

| Key | Code | Key | Code |
|---|---|---|---|
| DURATION | `D` | FREE-RUN | `F` |
| INTERVAL | `I` | TRAIN | `N` |
| DELAY | `L` | TRIG | `G` |
| M (pulses/train) | `M` | DC | `C` |
| ENTER | `E` | GATE (ch 1, 2 only) | `T` |
| ALL / 9 | `A` / `9` | OFF / 0 | `O` / `0` |
| digits, channels 1–8 | `1`–`8` | decimal point | `.` |
| CHECK | `H` | CONNECT (CNCT/DSCNCT) | `X` |
| CLEAR DISPLAY | `Y` | DISCONNECT | `Z` |
| CLOCK DISPLAY | `Q` | CLOCK RESET | `R` |
| STOP-WATCH | `S` | TIMER | `W` |
| BEGIN (read-back control) | `B` | | |
| *vp model only:* voltage | `V` | *vp only:* ΔV / jump | `J` |

The vp codes come from effigies' code, not from the cp manual. On this unit's panel (photo, 2026-12-16), 0 shares a key with TIMER, the decimal point with M,
and ALL with 9; OFF has a key of its own. These are dual-function keys. Over serial `O` means OFF and `0` means zero, and `A`
means ALL and `9` means nine. Spaces are ignored: the manual's own examples are written
`F 3 E`. AMPI's BASIC example also sends `D 3250 E 3 E` for "D, ch 3, 250, E, 3 (ms), E",
so the first digit after a parameter key is taken as the channel.

## Command grammar (the keystrokes)

Time values are entered as **mantissa, ENTER, exponent, ENTER**, meaning value × 10^-exp s.
Use exponent 0 for s, 3 for ms and 6 for µs.

| Action | Send | Notes |
|---|---|---|
| Set mode | `F c E`, `N c E`, `G c E`, `C c E`, `T c E`, `O c E` | c = 1–8. `O A E` turns all channels off. |
| Duration | `D c <val> E <exp> E` | e.g. `D 2 1.4 E 3 E` sets 1.4 ms |
| Interval (1/rate) | `I c <val> E <exp> E` | `I 1 2 E 0 E` sets 2 s |
| Delay (TRIG mode only) | `L c <val> E <exp> E` | |
| M (pulses per train) | `M c <n> E 0 E` | integer. Exponent 1 only when n > 9999. |
| Manual trigger | `c` | a single digit, e.g. `8`. It also toggles DC mode. Ignored while the channel is still busy. |
| Connect c1 → c2 | `X c1 c2 E` | internal trigger link |
| Disconnect c1 → c2 | `X X c1 c2 E` (manual) or `Z c1 c2 E` (code table) | `X X c A E` drops all outputs of c, `X X A c E` all inputs to c, `X X A A E` everything |
| Switch paradigm | `A p E` | **wait about 100 ms afterwards** (Appendix D) |
| Copy paradigm | `A src dst E` | |
| Clear current paradigm | `O A A E` | |
| Clear ALL paradigms | `O A A A E` | destructive |
| Timer | `W E` (show), `O c E h E m E` (turn ch c off at h:m), `W O E` (cancel) | |

### Limits (Table 1). Out-of-range values show an error on the display.

| Param | Min | Max | Error |
|---|---|---|---|
| M | 1 | 59,900 (SDK doc: 59,990) | `Mx Err` |
| Duration | 40 µs | 3,999 s | `Dx Err` |
| Delay | 100 µs, and > Duration/10,000 | 3,999 s | `Lx Err` |
| Interval | 60 µs | 3,999 s | `Ix Err` |
| | free-run/gate: Interval > Duration + 9 µs | | `Rx Err` |
| | train: Interval > Duration + 59 µs | | `Tx Err` |
| | if the channel triggers others: Interval > 500 µs | | `Cx Err` |

Unset parameters read back as `FFFF FF`. The defaults are 0.1 s duration and 0.2 s interval.
TRAIN has no delay: chain a TRIG channel in front of it. Only EXT1 and EXT2 take external
triggers, at 5–10 V, and they drive channels 1 and 2. Settings take effect on the final ENTER and
persist across power-off.

## Reading back from the box

- `B 1 E`: from now on the box echoes **everything shown on its display** to the PC.
  `B 0 E`: stop.
- `B 2 E`: needed to read the running CLOCK or STOP-WATCH. Read, then set B back to 0 or 1
  straight away, because it streams continuously.
- A `CHECK` sent from the PC is answered at once, even with B=0:
  - `H E`: modes of all active channels and the current paradigm
  - `H c E`: mode and D, L, I, M of channel c
  - `H X E` (or `H X X E`): an 8×8 connection table. `*` marks a live link (target in TRIG/TRAIN
    and source not OFF). `+` marks a link that exists but is inactive.
  - `H A E`: **dump of the whole current paradigm**, with connections, modes and every parameter.
    Use this to sync a GUI with the box. The exact text format is not documented, so capture
    it from your unit.
- There is **no acknowledgement** of commands. To confirm a write, read it back (`H c E`) or
  watch for `Err` in the B=1 echo.

## Notes for the dimna integration

- Treat the Master-8 as a **configurator plus soft trigger**, not as a timing source to trust
  from the PC side. A serial-sent `c` trigger has USB-serial jitter of about 1–16 ms. For
  sample-accurate alignment, wire the Master-8 output (or a TRIG copy of it via `X`) into a
  board ADC/TTL input. dimna already does "Scope-like triggering on EXT input", so that gives
  the true pulse times in the recording.
- A minimal driver is about 50 lines over a serial port in any language. Zig can use
  `std.posix` termios directly on `/dev/ttyUSB0`. Encode each operation as the strings
  above, pace writes, sleep about 100 ms after paradigm switches, and parse `H A E` for state.

## Open questions to check on the real box

1. Current baud/format: press ALL twice on the panel.
2. Whether `Z c1 c2 E` and `X X c1 c2 E` behave the same.
3. How a blank exponent ENTER is parsed. Brody's code sends `D 1 0.001 E E` and
   `M c n E E`, while the manual uses explicit exponents. Stick to the manual's form.
4. The exact text of the `H A E` dump and of the `B 1` echo, for writing a parser.
5. Whether the rear USB/Serial toggle needs a power cycle after switching.
6. A firmware/serial number, which may be visible in the `H A E` or `CHECK, ALL` output.

## Licence

MIT; see `LICENSE`. The manuals, AMPI's SDK and community code under `reference/` are
other people's, are not part of this repository, and stay local.
