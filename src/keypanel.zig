//! The Master-8 front panel as a keystroke grammar, for the key-panel UI (m8ctl panel).
//!
//! Each front-panel key has a keyboard letter of its own (chosen to be easy to remember), and
//! each press is transcribed to the box's serial code (README, Appendix C). After every press
//! the panel lists the keys that may come next, so only sequences the manual describes can be
//! typed. A sequence is sent whole when it is complete, never part-typed: Esc abandons it and
//! nothing reaches the box.
//!
//! Pure: no I/O. The grammar follows the manual's keystroke examples; what has not yet been
//! seen on the real box is listed in docs/panel.md.

const std = @import("std");
const protocol = @import("protocol.zig");
const Mode = protocol.Mode;
const Param = protocol.Param;

/// One key the user may press next.
pub const Option = struct {
    /// The keyboard key (upper case; digits and '.' as themselves).
    key: u8,
    /// For a range of keys (channels 1-8, digits 0-9): the last one. 0 for a single key.
    last: u8 = 0,
    /// What it is on the front panel, or what it means here.
    label: []const u8,
};

pub const What = enum {
    mode,
    param,
    connect,
    disconnect,
    check,
    trigger,
    all_off,
    clear_paradigm,
    clear_all,
    paradigm_switch,
    paradigm_copy,
    clear_display,
    clock_display,
    stopwatch,
    clock_reset,
    timer_show,
    timer_cancel,
    timer_set,
    /// PC only, not a panel key: one 1 ms pulse on a channel, its settings put back after.
    test_pulse,

    /// Changes that need the user to say yes first (HANDOFF.md, "Rules for this project").
    pub fn needsConfirm(w: What) bool {
        return switch (w) {
            .clear_paradigm, .clear_all, .paradigm_switch, .paradigm_copy => true,
            else => false,
        };
    }
};

/// A complete sequence.
pub const Done = struct {
    what: What,
    /// Channel, source channel, or paradigm (0 = ALL or none).
    a: u8 = 0,
    /// Target channel or paradigm (0 = ALL or none).
    b: u8 = 0,
    mode: Mode = .off,
    param: Param = .duration,
    /// The value as typed, for .param: mantissa x 10^p (seconds, or a count for M).
    value: protocol.Quantity = .{ .m = 0, .p = 0 },
    /// Timer: hours and minutes.
    hours: u8 = 0,
    minutes: u8 = 0,
};

pub const State = enum {
    idle,
    mode_ch,
    mode_e,
    off_a,
    off_aa,
    off_aaa,
    param_ch,
    value,
    exp,
    exp_e,
    x_first,
    x_dst,
    x_e,
    xx_src,
    xx_dst,
    xx_e,
    h_first,
    h_ch,
    h_ch_x,
    h_x,
    h_xx,
    h_x_ch,
    h_a,
    a_first,
    a_p,
    a_copy,
    w_first,
    w_off,
    w_ch,
    w_ch_e,
    w_hours,
    w_minutes,
    p_ch,
    p_e,
};

pub const Token = struct {
    /// The keyboard key pressed.
    key: u8,
    /// The front-panel key it stands for, in words.
    name: []const u8,
    /// The bytes it sends (one key, or more when one press stands for several).
    bytes: [3]u8 = undefined,
    len: u8 = 0,

    pub fn sends(t: *const Token) []const u8 {
        return t.bytes[0..t.len];
    }
};

/// pc: keys of this program, with no front-panel key behind them.
pub const Group = enum { mode, param, command, clock, pc };

pub const TopKey = struct { key: u8, name: []const u8, code: u8, group: Group };

/// The first-level keys: the front panel, as letters, in the order the legend shows them.
pub const top = [_]TopKey{
    .{ .key = 'F', .name = "FREE-RUN", .code = 'F', .group = .mode },
    .{ .key = 'T', .name = "TRAIN", .code = 'N', .group = .mode },
    .{ .key = 'R', .name = "TRIG", .code = 'G', .group = .mode },
    .{ .key = 'G', .name = "GATE", .code = 'T', .group = .mode },
    .{ .key = 'C', .name = "DC", .code = 'C', .group = .mode },
    .{ .key = 'O', .name = "OFF", .code = 'O', .group = .mode },
    .{ .key = 'D', .name = "DURATION", .code = 'D', .group = .param },
    .{ .key = 'L', .name = "DELAY", .code = 'L', .group = .param },
    .{ .key = 'I', .name = "INTERVAL", .code = 'I', .group = .param },
    .{ .key = 'M', .name = "M-PULSES", .code = 'M', .group = .param },
    .{ .key = 'X', .name = "CONNECT", .code = 'X', .group = .command },
    .{ .key = 'H', .name = "CHECK", .code = 'H', .group = .command },
    .{ .key = 'A', .name = "ALL", .code = 'A', .group = .command },
    .{ .key = 'B', .name = "CLEAR-DISPLAY", .code = 'Y', .group = .command },
    .{ .key = 'K', .name = "CLOCK-DISPLAY", .code = 'Q', .group = .clock },
    .{ .key = 'S', .name = "STOP-WATCH", .code = 'S', .group = .clock },
    .{ .key = 'Z', .name = "CLOCK-RESET", .code = 'R', .group = .clock },
    .{ .key = 'W', .name = "TIMER", .code = 'W', .group = .clock },
    // code 0: sends nothing itself; the program does the steps (see panel.zig, testPulse).
    .{ .key = 'P', .name = "PULSE 1 ms", .code = 0, .group = .pc },
};

pub fn topEntry(key: u8) ?TopKey {
    for (top) |t| if (t.key == key) return t;
    return null;
}

fn modeOf(key: u8) ?Mode {
    return switch (key) {
        'F' => .free_run,
        'T' => .train,
        'R' => .trig,
        'G' => .gate,
        'C' => .dc,
        'O' => .off,
        else => null,
    };
}

fn paramOf(key: u8) ?Param {
    return switch (key) {
        'D' => .duration,
        'L' => .delay,
        'I' => .interval,
        'M' => .m,
        else => null,
    };
}

const digit_names = [_][]const u8{ "0", "1", "2", "3", "4", "5", "6", "7", "8", "9" };

pub const Result = union(enum) {
    /// Not a key that may come next; nothing changed.
    rejected,
    /// Accepted; more keys needed.
    more,
    /// Accepted; the sequence is complete.
    done: Done,
};

pub const Panel = struct {
    state: State = .idle,
    tokens: [24]Token = undefined,
    n: u8 = 0,
    d: Done = .{ .what = .mode },
    /// The number being typed: its digits, whether it has a point, its value.
    digits: u8 = 0,
    point: bool = false,
    number: u32 = 0,
    frac: i8 = 0,

    pub fn reset(p: *Panel) void {
        p.* = .{};
    }

    pub fn typed(p: *const Panel) []const Token {
        return p.tokens[0..p.n];
    }

    /// The bytes the typed keys send, written into buf.
    pub fn sends(p: *const Panel, buf: []u8) []const u8 {
        var len: usize = 0;
        for (p.typed()) |*t| {
            const s = t.sends();
            if (len + s.len > buf.len) break;
            @memcpy(buf[len..][0..s.len], s);
            len += s.len;
        }
        return buf[0..len];
    }

    /// Takes back the last key: replays all but it.
    pub fn back(p: *Panel) void {
        if (p.n == 0) return;
        var keys: [24]u8 = undefined;
        const n = p.n - 1;
        for (p.tokens[0..n], 0..) |t, i| keys[i] = t.key;
        p.reset();
        for (keys[0..n]) |k| _ = p.press(k);
    }

    fn push(p: *Panel, key: u8, name: []const u8, bytes: []const u8) void {
        var t: Token = .{ .key = key, .name = name, .len = @intCast(bytes.len) };
        @memcpy(t.bytes[0..bytes.len], bytes);
        p.tokens[p.n] = t;
        p.n += 1;
    }

    fn pushDigit(p: *Panel, key: u8) void {
        p.push(key, if (key == '.') "." else digit_names[key - '0'], &.{key});
    }

    fn enter(p: *Panel) void {
        p.push('E', "ENTER", "E");
    }

    fn finish(p: *Panel, what: What) Result {
        p.enter();
        p.d.what = what;
        return .{ .done = p.d };
    }

    fn single(p: *Panel, what: What) Result {
        p.d = .{ .what = what };
        return .{ .done = p.d };
    }

    /// The value typed, with its exponent digit. Shift the point away: 1.4 ms -> 14 x 10^-4 s.
    /// M counts up, times down.
    fn setValue(p: *Panel, e: u8) void {
        const ex: i8 = @intCast(e - '0');
        p.d.value = .{ .m = p.number, .p = if (p.d.param == .m) ex - p.frac else -ex - p.frac };
    }

    fn startNumber(p: *Panel) void {
        p.digits = 0;
        p.point = false;
        p.number = 0;
        p.frac = 0;
    }

    /// Takes a digit 0-9 into the number being typed, up to max_digits.
    fn numberDigit(p: *Panel, key: u8, max_digits: u8) bool {
        if (key < '0' or key > '9' or p.digits >= max_digits) return false;
        p.number = p.number * 10 + (key - '0');
        p.digits += 1;
        if (p.point) p.frac += 1;
        p.pushDigit(key);
        return true;
    }

    /// The keys that may come next, listed into buf.
    pub fn options(p: *const Panel, buf: []Option) []const Option {
        var l: List = .{ .buf = buf };
        switch (p.state) {
            .idle => {
                for (top) |t| l.add(t.key, t.name);
                l.channels(8, "trigger channel", 0);
            },
            .mode_ch => {
                l.channels(if (p.d.mode == .gate) 2 else 8, "channel", 0);
                if (p.d.mode == .off) l.add('A', "ALL channels");
            },
            .mode_e, .exp_e, .x_e, .xx_e, .h_ch_x, .h_xx, .h_x_ch, .h_a, .w_ch_e => l.add('E', "ENTER"),
            .off_a => {
                l.add('E', "ENTER: all channels off");
                l.add('A', "ALL again: clear this paradigm");
            },
            .off_aa => {
                l.add('E', "ENTER: CLEAR this paradigm");
                l.add('A', "ALL again: clear ALL 8 paradigms");
            },
            .off_aaa => l.add('E', "ENTER: CLEAR ALL 8 PARADIGMS"),
            .param_ch => l.channels(8, "channel", 0),
            .value => {
                if (p.digits < 4) l.digits("digits (4 at most)");
                if (!p.point and p.d.param != .m) l.add('.', "decimal point");
                if (p.digits > 0) {
                    if (p.d.param == .m) {
                        l.add('E', "ENTER: then the exponent");
                    } else {
                        // The unit stands for ENTER and the exponent: 1.4 M sends 1.4 E 3.
                        l.add('S', "s");
                        l.add('M', "ms");
                        l.add('U', "us");
                    }
                }
            },
            .exp => if (p.d.param == .m) {
                l.add('0', "x 1");
                l.add('1', "x 10 (M above 9,999)");
            } else {
                l.add('S', "s   (exponent 0)");
                l.add('M', "ms  (exponent 3)");
                l.add('U', "us  (exponent 6)");
            },
            .x_first => {
                l.channels(8, "source channel", 0);
                l.add('X', "CONNECT again: disconnect");
            },
            .x_dst => l.channels(8, "target channel", p.d.a),
            .xx_src => {
                l.channels(8, "source channel", 0);
                l.add('A', "ALL sources");
            },
            .xx_dst => {
                l.channels(8, "target channel", 0);
                l.add('A', "ALL targets");
            },
            .h_first => {
                l.add('E', "ENTER: modes of all channels");
                l.channels(8, "one channel", 0);
                l.add('X', "CONNECT: connections");
                l.add('A', "ALL: the whole paradigm");
            },
            .h_ch => {
                l.add('E', "ENTER: mode and parameters");
                l.add('X', "CONNECT: its outputs");
            },
            .h_x => {
                l.add('E', "ENTER: all connections");
                l.add('X', "CONNECT again: all connections");
                l.channels(8, "inputs of channel", 0);
            },
            .a_first => l.channels(8, "paradigm", 0),
            .p_ch => l.channels(8, "channel", 0),
            .p_e => l.add('E', "ENTER: fire (settings put back after)"),
            .a_p => {
                l.add('E', "ENTER: SWITCH to this paradigm");
                l.channels(8, "copy it to paradigm", p.d.a);
            },
            .a_copy => l.add('E', "ENTER: COPY (overwrites the target)"),
            .w_first => {
                l.add('E', "ENTER: show the timer");
                l.add('O', "OFF: cancel, or a channel off at a time");
                for ("FTRGC") |k| l.add(k, topEntry(k).?.name);
            },
            .w_off => {
                l.add('E', "ENTER: cancel the timer");
                l.channels(8, "turn this channel off at a time", 0);
            },
            .w_ch => l.channels(if (p.d.mode == .gate) 2 else 8, "channel", 0),
            .w_hours => {
                if (p.digits < 2) l.digits("hour (0-23)");
                if (p.digits > 0) l.add('E', "ENTER: then the minutes");
            },
            .w_minutes => {
                if (p.digits < 2) l.digits("minutes (0-59)");
                if (p.digits > 0) l.add('E', "ENTER: set the timer");
            },
        }
        return buf[0..l.n];
    }

    /// One key press (upper case, digit, '.', or 'E' for ENTER).
    pub fn press(p: *Panel, key: u8) Result {
        const chan: ?u8 = if (key >= '1' and key <= '8') key - '0' else null;
        switch (p.state) {
            .idle => {
                if (chan) |c| {
                    p.pushDigit(key);
                    p.d = .{ .what = .trigger, .a = c };
                    return .{ .done = p.d };
                }
                const t = topEntry(key) orelse return .rejected;
                if (t.code == 0) p.push(key, t.name, "") else p.push(key, t.name, &.{t.code});
                if (modeOf(key)) |m| {
                    p.d = .{ .what = .mode, .mode = m };
                    p.state = .mode_ch;
                    return .more;
                }
                if (paramOf(key)) |pa| {
                    p.d = .{ .what = .param, .param = pa };
                    p.state = .param_ch;
                    return .more;
                }
                p.d = .{ .what = .check };
                switch (key) {
                    'X' => p.state = .x_first,
                    'H' => p.state = .h_first,
                    'A' => p.state = .a_first,
                    'W' => p.state = .w_first,
                    'B' => return p.single(.clear_display),
                    'K' => return p.single(.clock_display),
                    'S' => return p.single(.stopwatch),
                    'Z' => return p.single(.clock_reset),
                    'P' => p.state = .p_ch,
                    else => unreachable,
                }
                return .more;
            },
            .mode_ch => {
                const max: u8 = if (p.d.mode == .gate) 2 else 8;
                if (chan) |c| if (c <= max) {
                    p.pushDigit(key);
                    p.d.a = c;
                    p.state = .mode_e;
                    return .more;
                };
                if (key == 'A' and p.d.mode == .off) {
                    p.push('A', "ALL", "A");
                    p.state = .off_a;
                    return .more;
                }
                return .rejected;
            },
            .mode_e => return if (key == 'E') p.finish(.mode) else .rejected,
            .off_a, .off_aa => {
                if (key == 'E') return p.finish(if (p.state == .off_a) .all_off else .clear_paradigm);
                if (key != 'A') return .rejected;
                p.push('A', "ALL", "A");
                p.state = if (p.state == .off_a) .off_aa else .off_aaa;
                return .more;
            },
            .off_aaa => return if (key == 'E') p.finish(.clear_all) else .rejected,
            .param_ch => {
                const c = chan orelse return .rejected;
                p.pushDigit(key);
                p.d.a = c;
                p.startNumber();
                p.state = .value;
                return .more;
            },
            .value => {
                if (key == '.' and !p.point and p.d.param != .m) {
                    p.point = true;
                    p.pushDigit('.');
                    return .more;
                }
                if (p.digits > 0 and p.d.param == .m and key == 'E') {
                    p.enter();
                    p.state = .exp;
                    return .more;
                }
                if (p.digits > 0 and p.d.param != .m) {
                    const e: u8, const name: []const u8 = switch (key) {
                        'S' => .{ '0', "s" },
                        'M' => .{ '3', "ms" },
                        'U' => .{ '6', "us" },
                        else => return if (p.numberDigit(key, 4)) .more else .rejected,
                    };
                    // One press: ENTER, then the exponent.
                    p.push(key, name, &.{ 'E', e });
                    p.setValue(e);
                    p.state = .exp_e;
                    return .more;
                }
                return if (p.numberDigit(key, 4)) .more else .rejected;
            },
            .exp => {
                const e: u8, const name: []const u8 = if (p.d.param == .m) switch (key) {
                    '0' => .{ '0', "0" },
                    '1' => .{ '1', "1" },
                    else => return .rejected,
                } else switch (key) {
                    'S' => .{ '0', "0 (s)" },
                    'M' => .{ '3', "3 (ms)" },
                    'U' => .{ '6', "6 (us)" },
                    else => return .rejected,
                };
                p.push(key, name, &.{e});
                p.setValue(e);
                p.state = .exp_e;
                return .more;
            },
            .exp_e => return if (key == 'E') p.finish(.param) else .rejected,
            .x_first => {
                if (chan) |c| {
                    p.pushDigit(key);
                    p.d.a = c;
                    p.state = .x_dst;
                    return .more;
                }
                if (key != 'X') return .rejected;
                p.push('X', "CONNECT", "X");
                p.state = .xx_src;
                return .more;
            },
            .x_dst => {
                const c = chan orelse return .rejected;
                if (c == p.d.a) return .rejected;
                p.pushDigit(key);
                p.d.b = c;
                p.state = .x_e;
                return .more;
            },
            .x_e => return if (key == 'E') p.finish(.connect) else .rejected,
            .xx_src, .xx_dst => {
                const v: u8 = if (chan) |c| c else if (key == 'A') 0 else return .rejected;
                if (key == 'A') p.push('A', "ALL", "A") else p.pushDigit(key);
                if (p.state == .xx_src) {
                    p.d.a = v;
                    p.state = .xx_dst;
                } else {
                    p.d.b = v;
                    p.state = .xx_e;
                }
                return .more;
            },
            .xx_e => return if (key == 'E') p.finish(.disconnect) else .rejected,
            .h_first => {
                if (key == 'E') return p.finish(.check);
                if (chan) |c| {
                    p.pushDigit(key);
                    p.d.a = c;
                    p.state = .h_ch;
                } else if (key == 'X') {
                    p.push('X', "CONNECT", "X");
                    p.state = .h_x;
                } else if (key == 'A') {
                    p.push('A', "ALL", "A");
                    p.state = .h_a;
                } else return .rejected;
                return .more;
            },
            .h_ch => {
                if (key == 'E') return p.finish(.check);
                if (key != 'X') return .rejected;
                p.push('X', "CONNECT", "X");
                p.state = .h_ch_x;
                return .more;
            },
            .h_x => {
                if (key == 'E') return p.finish(.check);
                if (key == 'X') {
                    p.push('X', "CONNECT", "X");
                    p.state = .h_xx;
                    return .more;
                }
                _ = chan orelse return .rejected;
                p.pushDigit(key);
                p.state = .h_x_ch;
                return .more;
            },
            .h_ch_x, .h_xx, .h_x_ch, .h_a => return if (key == 'E') p.finish(.check) else .rejected,
            .p_ch => {
                const c = chan orelse return .rejected;
                p.pushDigit(key);
                p.tokens[p.n - 1].len = 0; // the channel is not sent as a key either
                p.d = .{ .what = .test_pulse, .a = c };
                p.state = .p_e;
                return .more;
            },
            .p_e => {
                if (key != 'E') return .rejected;
                p.push('E', "ENTER", "");
                p.d.what = .test_pulse;
                return .{ .done = p.d };
            },
            .a_first => {
                const c = chan orelse return .rejected;
                p.pushDigit(key);
                p.d = .{ .what = .paradigm_switch, .a = c };
                p.state = .a_p;
                return .more;
            },
            .a_p => {
                if (key == 'E') return p.finish(.paradigm_switch);
                const c = chan orelse return .rejected;
                if (c == p.d.a) return .rejected;
                p.pushDigit(key);
                p.d.b = c;
                p.state = .a_copy;
                return .more;
            },
            .a_copy => return if (key == 'E') p.finish(.paradigm_copy) else .rejected,
            .w_first => {
                if (key == 'E') return p.finish(.timer_show);
                const m = modeOf(key) orelse return .rejected;
                const t = topEntry(key).?;
                p.d.mode = m;
                if (m == .off) {
                    // TIMER OFF ENTER (cancel), or the timer turning a channel off: the next
                    // key decides.
                    p.push(key, "OFF", "O");
                    p.state = .w_off;
                } else {
                    // Setting the timer is TIMER, ENTER, then the mode key (manual, 13.3):
                    // this one press stands for ENTER and the mode key.
                    p.push(key, t.name, &.{ 'E', t.code });
                    p.state = .w_ch;
                }
                return .more;
            },
            .w_off => {
                if (key == 'E') return p.finish(.timer_cancel);
                const c = chan orelse return .rejected;
                // It was ENTER, OFF after all.
                const t = &p.tokens[p.n - 1];
                t.bytes[0] = 'E';
                t.bytes[1] = 'O';
                t.len = 2;
                p.pushDigit(key);
                p.d.a = c;
                p.state = .w_ch_e;
                return .more;
            },
            .w_ch => {
                const max: u8 = if (p.d.mode == .gate) 2 else 8;
                const c = chan orelse return .rejected;
                if (c > max) return .rejected;
                p.pushDigit(key);
                p.d.a = c;
                p.state = .w_ch_e;
                return .more;
            },
            .w_ch_e => {
                if (key != 'E') return .rejected;
                p.enter();
                p.startNumber();
                p.state = .w_hours;
                return .more;
            },
            .w_hours, .w_minutes => {
                if (key == 'E' and p.digits > 0) {
                    if (p.state == .w_hours) {
                        p.d.hours = @intCast(p.number);
                        p.enter();
                        p.startNumber();
                        p.state = .w_minutes;
                        return .more;
                    }
                    p.d.minutes = @intCast(p.number);
                    return p.finish(.timer_set);
                }
                // An hour or minute that could not be valid is refused as it is typed.
                if (key >= '0' and key <= '9') {
                    const limit: u32 = if (p.state == .w_hours) 23 else 59;
                    if (p.number * 10 + (key - '0') > limit) return .rejected;
                }
                return if (p.numberDigit(key, 2)) .more else .rejected;
            },
        }
    }
};

const List = struct {
    buf: []Option,
    n: usize = 0,

    fn add(l: *List, key: u8, label: []const u8) void {
        if (l.n < l.buf.len) {
            l.buf[l.n] = .{ .key = key, .label = label };
            l.n += 1;
        }
    }

    fn range(l: *List, first: u8, last: u8, label: []const u8) void {
        if (first > last) return;
        if (l.n < l.buf.len) {
            l.buf[l.n] = .{ .key = first, .last = if (last == first) 0 else last, .label = label };
            l.n += 1;
        }
    }

    /// Channels 1..max as one range, or two either side of skip.
    fn channels(l: *List, max: u8, label: []const u8, skip: u8) void {
        if (skip >= 1 and skip <= max) {
            l.range('1', '0' + skip - 1, label);
            l.range('0' + skip + 1, '0' + max, label);
        } else l.range('1', '0' + max, label);
    }

    fn digits(l: *List, label: []const u8) void {
        l.range('0', '9', label);
    }
};

// ---------------------------------------------------------------- tests

const testing = std.testing;

const Run = struct { d: Done, buf: [64]u8, len: usize };

fn run(keys: []const u8) !Run {
    var p: Panel = .{};
    for (keys, 0..) |k, i| {
        switch (p.press(k)) {
            .rejected => return error.Rejected,
            .more => if (i + 1 == keys.len) return error.Incomplete,
            .done => |d| {
                if (i + 1 != keys.len) return error.TooLong;
                var r: Run = .{ .d = d, .buf = undefined, .len = 0 };
                r.len = p.sends(&r.buf).len;
                return r;
            },
        }
    }
    return error.Incomplete;
}

fn expectSends(keys: []const u8, expected: []const u8) !void {
    const r = try run(keys);
    try testing.expectEqualStrings(expected, r.buf[0..r.len]);
}

test "the manual's examples, typed with the panel's letters" {
    try expectSends("F3E", "F3E");
    try expectSends("T2E", "N2E");
    try expectSends("R8E", "G8E");
    try expectSends("G1E", "T1E");
    try expectSends("D21.4ME", "D21.4E3E");
    try expectSends("I12SE", "I12E0E");
    try expectSends("L3100UE", "L3100E6E");
    try expectSends("M3100E0E", "M3100E0E");
    try expectSends("X78E", "X78E");
    try expectSends("XX78E", "XX78E");
    try expectSends("XXAAE", "XXAAE");
    try expectSends("OAE", "OAE");
    try expectSends("A7E", "A7E");
    try expectSends("A12E", "A12E");
    try expectSends("HAE", "HAE");
    try expectSends("H4XE", "H4XE");
    try expectSends("HX7E", "HX7E");
    try expectSends("HXXE", "HXXE");
    try expectSends("8", "8");
    try expectSends("B", "Y");
    try expectSends("Z", "R");
    try expectSends("K", "Q");
    // TIMER, ENTER, OFF, 2, ENTER, 3, ENTER, 45, ENTER (manual, section 13.3)
    try expectSends("WO2E3E45E", "WEO2E3E45E");
    try expectSends("WOE", "WOE");
    try expectSends("WE", "WE");
    try expectSends("WF1E9E0E", "WEF1E9E0E");
}

test "values" {
    const d = try run("D21.4ME");
    try testing.expectEqual(@as(u64, 1_400_000), d.d.value.toNanoseconds().?);
    try testing.expectEqual(@as(u8, 2), d.d.a);
    const m = try run("M54000E1E");
    try testing.expectEqual(@as(u64, 40000), m.d.value.toCount().?);
}

test "what may not come next is refused" {
    try testing.expectError(error.Rejected, run("G3"));
    try testing.expectError(error.Rejected, run("X77"));
    try testing.expectError(error.Rejected, run("D112345"));
    try testing.expectError(error.Rejected, run("D11.."));
    try testing.expectError(error.Rejected, run("M11."));
    try testing.expectError(error.Rejected, run("DE"));
    try testing.expectError(error.Rejected, run("FA"));
    try testing.expectError(error.Rejected, run("9"));
    try testing.expectError(error.Rejected, run("WO1E24"));
    try testing.expectError(error.Incomplete, run("D21.4M"));
    // A time ends with its unit, not ENTER; M (a count) still takes ENTER.
    try testing.expectError(error.Rejected, run("D21.4E"));
    try testing.expectError(error.Rejected, run("D2M"));
}

test "back replays, and the timer's OFF goes back to a cancel" {
    var p: Panel = .{};
    for ("WO2") |k| _ = p.press(k);
    var buf: [32]u8 = undefined;
    try testing.expectEqualStrings("WEO2", p.sends(&buf));
    p.back();
    try testing.expectEqualStrings("WO", p.sends(&buf));
    try testing.expectEqual(State.w_off, p.state);
}

test "the test pulse is not transcribed: the program does its steps" {
    const r = try run("P3E");
    try testing.expectEqual(What.test_pulse, r.d.what);
    try testing.expectEqual(@as(u8, 3), r.d.a);
    try testing.expect(!r.d.what.needsConfirm()); // P c ENTER fires at once
    try testing.expectEqual(@as(usize, 0), r.len);
}

test "confirmation is asked for paradigm changes and clears" {
    try testing.expect((try run("A3E")).d.what.needsConfirm());
    const c = try run("OAAAE");
    try testing.expectEqual(What.clear_all, c.d.what);
    try testing.expect(c.d.what.needsConfirm());
    try testing.expect(!(try run("OAE")).d.what.needsConfirm());
}

test "every option offered is accepted" {
    // Walk the grammar breadth-first a few levels: nothing the pane lists may be refused.
    var stack: [4096]Panel = undefined;
    var n: usize = 1;
    stack[0] = .{};
    var seen: usize = 0;
    while (n > 0 and seen < 20000) {
        n -= 1;
        const p = stack[n];
        seen += 1;
        var obuf: [24]Option = undefined;
        for (p.options(&obuf)) |o| {
            const is_digits = o.key == '0' and o.last == '9';
            var k = o.key;
            while (k <= @max(o.key, o.last)) : (k += 1) {
                var q = p;
                switch (q.press(k)) {
                    // Hours and minutes refuse a digit that would make them impossible.
                    .rejected => if (!is_digits) return error.OfferedButRefused,
                    .more => if (n < stack.len) {
                        stack[n] = q;
                        n += 1;
                    },
                    .done => {},
                }
            }
        }
    }
}
