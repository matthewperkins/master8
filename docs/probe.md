# Running the probe

`m8ctl probe` finds out how this Master-8 answers, and saves the exact bytes, without changing
any of its settings. Its output becomes the test fixtures for the read-back parser.

## Build

Zig 0.17.1, the same version dimna pins. On the rig's Windows side it is at
`C:\Users\<you>\zig-x86_64-windows-0.17.1\zig.exe` (not on PATH). MSVC is not needed:
Zig brings its own Windows import libraries.

```
zig build            # -> zig-out/bin/m8ctl(.exe)
zig build test
zig build -Dtarget=x86_64-linux-gnu   # cross-build for the CachyOS side
```

## Run

1. Disconnect any animal from the stimulator outputs. The probe sends only read-backs, but at a
   wrong baud rate the box receives random keys.
2. Optional, recommended: press **ALL twice** on the front panel to read the baud rate, then
   **CLEAR DISPLAY**.
3. Connect, then list the ports:
   ```
   m8ctl ports
   ```
   The Master-8's USB port shows as `067B:2303 Prolific USB-to-Serial Comm Port (COMn)`.
4. Run the probe:
   ```
   m8ctl probe COM5 --baud 19200
   ```
   Leave out `--baud` to try 19200, then 9600. Leave out the port to use the only PL-2303 port.
5. Send back the whole `probe-<date>-<time>/` folder: `probe.log` plus one `.bin` per reply.

## What it sends, in order

| Step | Sends | Why |
|---|---|---|
| listen | nothing, 1.5 s | Is the box already streaming (B=1/B=2)? |
| check-all | `HAE` | The paradigm dump: the main thing the GUI parses. This also detects the baud rate. |
| check-ch1 | `H1E` | One channel |
| check-conn | `HXE` | Connection table |
| check-modes | `HE` | Modes summary |
| check-ch1-nodelay | `H1E` with no gaps | Does the box keep up at full speed? |
| check-all-spaces | `H A E` | Are spaces really ignored? |
| echo-on | `B1E` | Turn on the display echo |
| clear-display | `Y` | What does the echo look like? |
| check-ch1-echo | `H1E` | Does a CHECK reply change with echo on? |
| echo-off | `B0E` | Echo off again (also sent if a step fails in between) |

The default gap between characters is 2 ms (`--char-delay`). A reply counts as finished after
0.7 s with no new byte.

Note: if the box had echo on (B=1) before the probe, it is left at B=0 afterwards. The `listen`
step shows whether it was on.

## Windows: the PL-2303 driver

This rig's box has a PL-2303 at `REV_0202`, an HXA/XA chip. Prolific's current driver (3.8.x,
which Windows Update installs) refuses it: Device Manager shows code 10. There are three ways
round this:

1. **Use the legacy driver for HXA/XA chips:**
   [johnstevenson/pl2303-legacy](https://github.com/johnstevenson/pl2303-legacy)
   (Windows 10/11 x64). The often-quoted 3.3.2.102 driver is reported to read but sometimes fail
   to write on Windows 10, and writing is all this program does, so avoid it.
   - AMPI's copy (`reference/ampi_software/extracted/USB2_driver/`) is only an XP-era installer.
   - Windows Update may put 3.8.x back later.
2. **Use the DB-9 connector instead.** Connect the box's DB-9 to the rig's COM1 with a null-modem
   cable (or an FTDI-based USB-RS232 adapter), and set the rear toggle to Serial. No Prolific
   driver is involved.
3. **Use CachyOS.** The Linux kernel's `pl2303` driver supports HXA/XA chips.
