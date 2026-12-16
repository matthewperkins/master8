# m8ctl panel: the front panel on the keyboard

`m8ctl panel` is a terminal UI (built on [libvaxis](https://github.com/rockorager/libvaxis), the
`zig-0.17` branch, pinned in `build.zig.zon`) that works like the Master-8's own keypad. Each front-panel key
has one keyboard letter. After each key, a pane lists only the keys that may come next,
following the keystroke sequences in the manual. A sequence goes to the box only when it is
complete. Esc drops it and nothing is sent.

    m8ctl panel                                 # finds the box's USB port (PL-2303) itself
    m8ctl panel --port /dev/ttyUSB0             # or name it (also COM3, /dev/master8)
    m8ctl panel --port COM3 --baud 19200 --format 8N1
    m8ctl panel --sim                           # simulator: nothing reaches a box

With no --port it uses the one PL-2303 port it finds. If it finds none, or more than one, it runs
the simulator and says why in the title line.

Keys can be typed or clicked: a click on a keypad key, or on a line of the prompt pane, is the
same as typing its key. (A range such as 0-9 in the pane is typed, not clicked.) The screen
follows the terminal's size; when it is too short, the bottom is cut and the channel table stays.

The legend is drawn as the box's own keypad (from a photo of this unit, 2026-12-16): the clock
keys in a column on the left, then a 3 x 8 grid. While a sequence is being typed, the keys that
may come next are lit and the rest are dimmed. On the box, 0 shares a key with TIMER, the
decimal point with M, and ALL with 9; on the keyboard each has its own key.

## Keys

| Panel key | Keyboard | Sends | | Panel key | Keyboard | Sends |
|---|---|---|---|---|---|---|
| FREE-RUN | F | F | | CONNECT | X | X |
| TRAIN | T | N | | CHECK | H | H |
| TRIG | R | G | | ALL | A | A |
| GATE | G | T | | CLEAR-DISPLAY | B (blank) | Y |
| DC | C | C | | CLOCK-DISPLAY | K (clocK) | Q |
| OFF | O | O | | STOP-WATCH | S | S |
| DURATION | D | D | | CLOCK-RESET | Z (zero) | R |
| DELAY | L | L | | TIMER | W | W |
| INTERVAL | I | I | | ENTER | Enter (no letter) | E |
| M | M | M | | digits, point | 0-9 . | 0-9 . |

Within a sequence, the pane offers a few letters of its own:

- After a time value: **S** s, **M** ms, **U** us, in place of ENTER. Each one sends ENTER and
  the exponent (0, 3 or 6); a final ENTER sends the command. `D 2 1.4 M ENTER` sends `D21.4E3E`.
- After an M value and ENTER: **0** (x 1) or **1** (x 10).
- **Y** confirms a paradigm switch or copy, or a memory clear.
- **P**, channel, ENTER fires a test pulse at once (see below).

The keys that work at any time:

- **1-8** on their own trigger that channel by hand.
- **!** sends OFF ALL ENTER at once, whatever is half-typed.
- **Esc** drops the sequence.
- **Backspace** takes back one key.
- **Q** (with nothing typed) or Ctrl-C quits.

**P** (PC only) fires a test pulse: see below.

The front panel's arrow keys and RESET have no serial code in the manual's key table, so
the panel leaves them out.

## What it does besides sending

- **On connect** it sends only `H A E` (a read-back) and fills the channel table from it.
- **Before sending** a mode, a parameter or a connection, it checks the change against Table 1.
  It uses the channel's settings as last read back. If the change breaks a rule, it shows
  `NOT SENT` with the reason.
- **After sending** it reads back what changed (`H c E`, `H X E` or `H A E`). It shows the
  value the box holds and says so if that value differs from what was sent.
- **Paradigm switch, paradigm copy and memory clears** ask for **Y** first. After a switch it
  waits 100 ms (Appendix D) before reading back.
- **CHECK** sequences show the box's reply as it came.
- **Timer and clock keys** just send the keys. Their result is on the box's own display:
  the box sends nothing back for them unless `B 1` echo is on, and that echo has not yet
  been seen working.

## Test pulse (P, channel, ENTER)

The box has no "one pulse with these settings" command: a manual trigger always uses what the
channel has stored. So **P** does it in steps:

1. On ENTER it reads the channel and the connections back. There is no confirmation step.
2. It sets the mode to TRIG first, then DURATION to 1 ms and DELAY to 100 us (the minimum).
   Each change is checked against Table 1, and only the ones that differ are sent.
3. It reads the channel back and fires only if the box holds TRIG, 1 ms and 100 us.
4. It waits 50 ms, then writes back DURATION and DELAY, and the mode last.
5. It reads the channel back again and says whether it matches what it was. It then lists
   anything it could not put back, and the connected channels the pulse also fired.

Things to know:

- **A value stored as unset (FFFF) cannot be written back.** No key sequence unsets a value,
  so it stays at the test value. The report after the pulse says so.
- **The channel's internal connections fire too.** The pulse triggers every channel it is
  connected to, if that channel is in TRIG or TRAIN. The report lists them.
- **A FREE-RUN, TRAIN, GATE or DC channel stops** its output during the test and restarts
  afterwards.
- **The settings are stored in the box and survive power-off.** If the test stops half-way
  (an unplugged cable, a crash), the channel stays changed. Read it back with H, channel,
  ENTER.
- **The pulse is not timed from the PC.** A serial trigger fires 1-16 ms after the key is
  pressed. Take the pulse's time from the recorded Master-8 output.

## Not yet tried

- **On the real box:** the panel, including the test pulse, has only run against the
  simulator (2026-12-16, Linux). The
  keys go through the same serial and device code as `m8ctl`, which has been verified on
  the box from Linux for read-backs, and from Windows for writes on channels 7 and 8.
- **Sequences that come from the manual but have not been seen on the box:**
  - the timer (`W E O 2 E 3 E 45 E`);
  - `H 4 X E` and `H X 7 E`;
  - paradigm copy (`A s d E`);
  - the clock keys.
- **The simulator** answers only `H E`, `H A E`, `H c E` and `H X E`. It does not model the
  clock, the timer display or the `B 1` echo.
- **Windows and macOS:** the panel compiles for both but has not been run on either.
- **Mouse clicks** were tested on Linux by sending the terminal's mouse codes to the panel
  through a pseudo-terminal, not yet with a real mouse in a desktop terminal.
