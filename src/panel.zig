//! m8ctl panel: the Master-8 front panel on the keyboard, in a terminal.
//!
//! Each front-panel key is one letter (keypanel.zig). After each key a pane lists the keys
//! that may come next. A sequence goes to the box only when it is complete; Esc drops it.
//! With no --port it finds the one PL-2303 port; with none, or --sim, it drives the simulator.
//!
//! Safety (HANDOFF.md, "Rules for this project"):
//! - On connect only read-backs are sent (H A E).
//! - '!' sends OFF ALL ENTER at any moment, whatever is half-typed.
//! - Paradigm switch/copy and clearing memory ask for Y first.
//! - Settings are checked against Table 1 with the channel's current state before they
//!   are sent, and read back after; a difference is shown.

const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const master8 = @import("master8");
const probe = @import("probe.zig");
const keypanel = master8.keypanel;
const protocol = master8.protocol;
const readback = master8.readback;
const device = master8.device;
const Sim = master8.sim.Sim;

pub const usage =
    \\  m8ctl panel [--port P] [--baud N] [--format 8N1]
    \\      The front panel on the keyboard (a terminal UI). One letter per panel key;
    \\      after each key a pane lists what may come next. Without --port it drives a
    \\      simulator and nothing is sent to a box.
    \\
;

// ---------------------------------------------------------------- the link to the box

const Link = union(enum) {
    sim: *Sim,
    dev: *device.Master8,

    fn send(l: Link, keys: []const u8) !void {
        switch (l) {
            .sim => |s| try s.feed(keys),
            .dev => |m| try m.send(keys),
        }
    }

    /// Sends a CHECK and returns the reply (caller frees).
    fn request(l: Link, gpa: std.mem.Allocator, keys: []const u8) ![]u8 {
        switch (l) {
            .sim => |s| {
                try s.feed(keys);
                const out = try s.takeOutput();
                if (out.len == 0) {
                    gpa.free(out);
                    return error.NoReply;
                }
                return out;
            },
            .dev => |m| return m.request(keys),
        }
    }
};

// ---------------------------------------------------------------- the terminal

const Key = union(enum) {
    char: u8,
    enter,
    escape,
    backspace,
    quit, // Ctrl-C
    none,
};

const Term = if (builtin.os.tag == .windows) WinTerm else PosixTerm;

const PosixTerm = struct {
    const posix = std.posix;
    orig: posix.termios,

    fn enter() !PosixTerm {
        const orig = try posix.tcgetattr(posix.STDIN_FILENO);
        var t = orig;
        t.lflag.ICANON = false;
        t.lflag.ECHO = false;
        t.lflag.ISIG = false; // Ctrl-C comes as a key, so the terminal is always restored
        t.lflag.IEXTEN = false;
        t.iflag.IXON = false;
        t.iflag.ICRNL = false;
        t.cc[@intFromEnum(posix.V.MIN)] = 0;
        t.cc[@intFromEnum(posix.V.TIME)] = 0;
        try posix.tcsetattr(posix.STDIN_FILENO, .FLUSH, t);
        return .{ .orig = orig };
    }

    fn leave(t: *PosixTerm) void {
        posix.tcsetattr(posix.STDIN_FILENO, .FLUSH, t.orig) catch {};
    }

    /// Rows, columns of the terminal; 0, 0 if unknown.
    fn size(_: *PosixTerm) [2]u16 {
        var ws: posix.winsize = undefined;
        const rc = posix.system.ioctl(posix.STDOUT_FILENO, posix.T.IOCGWINSZ, @intFromPtr(&ws));
        if (posix.errno(rc) != .SUCCESS) return .{ 0, 0 };
        return .{ ws.row, ws.col };
    }

    fn readByte(_: *PosixTerm, timeout_ms: i32) ?u8 {
        var fds = [1]posix.pollfd{.{ .fd = posix.STDIN_FILENO, .events = posix.POLL.IN, .revents = 0 }};
        const ready = posix.poll(&fds, timeout_ms) catch return null;
        if (ready == 0) return null;
        var b: [1]u8 = undefined;
        const n = posix.read(posix.STDIN_FILENO, &b) catch return null;
        return if (n == 1) b[0] else null;
    }
};

/// Windows console: virtual-terminal input and output, no line input or echo.
/// NOT YET RUN on Windows; it compiles.
const WinTerm = struct {
    const DWORD = u32;
    const HANDLE = *anyopaque;
    const BOOL = i32;
    extern "kernel32" fn GetStdHandle(n: DWORD) callconv(.winapi) ?HANDLE;
    extern "kernel32" fn GetConsoleMode(h: HANDLE, mode: *DWORD) callconv(.winapi) BOOL;
    extern "kernel32" fn SetConsoleMode(h: HANDLE, mode: DWORD) callconv(.winapi) BOOL;
    extern "kernel32" fn SetConsoleOutputCP(cp: u32) callconv(.winapi) BOOL;
    extern "kernel32" fn WaitForSingleObject(h: HANDLE, ms: DWORD) callconv(.winapi) DWORD;
    extern "kernel32" fn ReadFile(h: HANDLE, buf: [*]u8, n: DWORD, got: *DWORD, ov: ?*anyopaque) callconv(.winapi) BOOL;
    const STD_INPUT: DWORD = @bitCast(@as(i32, -10));
    const STD_OUTPUT: DWORD = @bitCast(@as(i32, -11));
    const ENABLE_PROCESSED_INPUT: DWORD = 0x1;
    const ENABLE_LINE_INPUT: DWORD = 0x2;
    const ENABLE_ECHO_INPUT: DWORD = 0x4;
    const ENABLE_VIRTUAL_TERMINAL_INPUT: DWORD = 0x200;
    const ENABLE_VIRTUAL_TERMINAL_PROCESSING: DWORD = 0x4;

    in: HANDLE,
    out: HANDLE,
    in_mode: DWORD = 0,
    out_mode: DWORD = 0,

    fn enter() !WinTerm {
        var t: WinTerm = .{
            .in = GetStdHandle(STD_INPUT) orelse return error.NoConsole,
            .out = GetStdHandle(STD_OUTPUT) orelse return error.NoConsole,
        };
        if (GetConsoleMode(t.in, &t.in_mode) == 0) return error.NoConsole;
        if (GetConsoleMode(t.out, &t.out_mode) == 0) return error.NoConsole;
        const in_mode = (t.in_mode & ~(ENABLE_LINE_INPUT | ENABLE_ECHO_INPUT | ENABLE_PROCESSED_INPUT)) | ENABLE_VIRTUAL_TERMINAL_INPUT;
        _ = SetConsoleMode(t.in, in_mode);
        _ = SetConsoleMode(t.out, t.out_mode | ENABLE_VIRTUAL_TERMINAL_PROCESSING);
        _ = SetConsoleOutputCP(65001);
        return t;
    }

    fn leave(t: *WinTerm) void {
        _ = SetConsoleMode(t.in, t.in_mode);
        _ = SetConsoleMode(t.out, t.out_mode);
    }

    const COORD = extern struct { x: i16, y: i16 };
    const SMALL_RECT = extern struct { left: i16, top: i16, right: i16, bottom: i16 };
    const CONSOLE_SCREEN_BUFFER_INFO = extern struct {
        size: COORD,
        cursor: COORD,
        attributes: u16,
        window: SMALL_RECT,
        max_window: COORD,
    };
    extern "kernel32" fn GetConsoleScreenBufferInfo(h: HANDLE, info: *CONSOLE_SCREEN_BUFFER_INFO) callconv(.winapi) BOOL;

    fn size(t: *WinTerm) [2]u16 {
        var info: CONSOLE_SCREEN_BUFFER_INFO = undefined;
        if (GetConsoleScreenBufferInfo(t.out, &info) == 0) return .{ 0, 0 };
        return .{ @intCast(@max(0, info.window.bottom - info.window.top + 1)), @intCast(@max(0, info.window.right - info.window.left + 1)) };
    }

    fn readByte(t: *WinTerm, timeout_ms: i32) ?u8 {
        if (WaitForSingleObject(t.in, @intCast(@max(timeout_ms, 0))) != 0) return null;
        var b: [1]u8 = undefined;
        var got: DWORD = 0;
        if (ReadFile(t.in, &b, 1, &got, null) == 0 or got != 1) return null;
        return b[0];
    }
};

fn readKey(t: *Term, timeout_ms: i32) Key {
    const b = t.readByte(timeout_ms) orelse return .none;
    return switch (b) {
        3 => .quit,
        '\r', '\n' => .enter,
        8, 127 => .backspace,
        27 => {
            // A lone Esc, or the start of an arrow/function-key sequence: swallow the rest.
            if (t.readByte(30) == null) return .escape;
            while (t.readByte(10)) |_| {}
            return .none;
        },
        else => .{ .char = std.ascii.toUpper(b) },
    };
}

// ---------------------------------------------------------------- the app

/// What the last sequence sent and what came back: the bottom of the screen shows only this.
const log_lines = 24;

const App = struct {
    io: Io,
    gpa: std.mem.Allocator,
    link: Link,
    where: []const u8,
    live: bool,
    why_sim: []const u8 = "",
    panel: keypanel.Panel = .{},
    para: ?readback.Paradigm = null,
    /// A complete sequence waiting for Y.
    confirm: ?struct { d: keypanel.Done, keys: [64]u8, len: usize } = null,
    /// The test-pulse plan shown while waiting for Y, and the state it will put back.
    plan: [1024]u8 = undefined,
    plan_len: usize = 0,
    pulse_old: ?readback.ChannelState = null,
    note: [160]u8 = undefined,
    note_len: usize = 0,
    log: [log_lines][200]u8 = undefined,
    log_len: [log_lines]usize = @splat(0),
    log_count: usize = 0,
    /// Terminal size, rows x columns, at the last draw.
    size: [2]u16 = .{ 0, 0 },

    fn say(a: *App, comptime fmt: []const u8, args: anytype) void {
        a.note_len = if (std.fmt.bufPrint(&a.note, fmt, args)) |s| s.len else |_| a.note.len;
    }

    fn addLog(a: *App, comptime fmt: []const u8, args: anytype) void {
        if (a.log_count == log_lines) return;
        const i = a.log_count;
        a.log_len[i] = if (std.fmt.bufPrint(&a.log[i], fmt, args)) |s| s.len else |_| a.log[i].len;
        a.log_count += 1;
    }

    /// A new sequence: forget what the last one said.
    fn clearLog(a: *App) void {
        a.log_count = 0;
    }

    fn refreshAll(a: *App) void {
        const text = a.link.request(a.gpa, protocol.check_all) catch |e| {
            a.addLog("  read-back H A E failed: {s}", .{@errorName(e)});
            return;
        };
        defer a.gpa.free(text);
        a.para = readback.parseParadigm(text) catch |e| {
            a.addLog("  could not read the H A E reply: {s}", .{@errorName(e)});
            return;
        };
    }

    fn refreshChannel(a: *App, ch: u8) ?readback.ChannelState {
        var k = [_]u8{ 'H', '0' + ch, 'E' };
        const text = a.link.request(a.gpa, &k) catch |e| {
            a.addLog("  read-back H {d} E failed: {s}", .{ ch, @errorName(e) });
            return null;
        };
        defer a.gpa.free(text);
        const r = readback.parseChannel(text) catch return null;
        if (a.para) |*p| p.channels[ch - 1] = r.state;
        return r.state;
    }

    fn refreshLinks(a: *App) void {
        const text = a.link.request(a.gpa, protocol.check_connections) catch |e| {
            a.addLog("  read-back H X E failed: {s}", .{@errorName(e)});
            return;
        };
        defer a.gpa.free(text);
        const links = readback.parseConnections(text) catch return;
        if (a.para) |*p| p.links = links;
    }

    fn settingsOf(a: *App, ch: u8) ?protocol.Settings {
        const p = a.para orelse return null;
        return device.settingsFrom(p.channels[ch - 1], p.links, ch);
    }

    /// A key from the keyboard.
    fn key(a: *App, k: Key) !bool {
        a.note_len = 0;
        if (a.confirm) |c| {
            a.confirm = null;
            a.plan_len = 0;
            if (k == .char and k.char == 'Y') {
                a.panel.reset();
                a.clearLog();
                a.execute(c.d, c.keys[0..c.len]);
            } else {
                a.panel.reset();
                a.say("Not sent.", .{});
            }
            return true;
        }
        switch (k) {
            .quit => return false,
            .none => {},
            .escape => {
                if (a.panel.n > 0) a.say("Dropped; nothing was sent.", .{});
                a.panel.reset();
            },
            .backspace => a.panel.back(),
            .enter => a.press('E'),
            .char => |c| {
                if (c == '!') {
                    a.panel.reset();
                    a.clearLog();
                    a.addLog("> OAE   ! ALL OFF", .{});
                    a.link.send(protocol.all_off) catch |e| a.addLog("  send failed: {s}", .{@errorName(e)});
                    a.refreshAll();
                } else if (c == 'Q' and a.panel.n == 0) {
                    return false;
                } else if (c == 'E') {
                    // ENTER is the Enter key only: no letter stands for it.
                    a.say("ENTER is the Enter key.", .{});
                } else a.press(c);
            },
        }
        return true;
    }

    fn press(a: *App, c: u8) void {
        switch (a.panel.press(c)) {
            .rejected => a.say("'{c}' cannot come next here: see the pane.", .{if (std.ascii.isPrint(c)) c else '?'}),
            .more => {},
            .done => |d| {
                a.clearLog();
                var buf: [64]u8 = undefined;
                const keys = a.panel.sends(&buf);
                if (d.what == .test_pulse) {
                    // No confirmation: read the channel, fire, put it back, then report
                    // what could not be put back and what else fired.
                    a.panel.reset();
                    if (!a.planPulse(d.a)) return;
                    a.testPulse(d.a);
                    var lines = std.mem.splitScalar(u8, a.plan[0..a.plan_len], '\n');
                    while (lines.next()) |line| if (std.mem.startsWith(u8, line, "  !")) a.addLog("{s}", .{line});
                    a.plan_len = 0;
                    return;
                }
                if (d.what.needsConfirm()) {
                    a.confirm = .{ .d = d, .keys = buf, .len = keys.len };
                    a.say("{s}: press Y to send {s}, any other key to drop it.", .{ confirmText(d.what), keys });
                    return;
                }
                a.execute(d, keys);
                a.panel.reset();
            },
        }
    }

    fn execute(a: *App, d: keypanel.Done, keys: []const u8) void {
        if (d.what == .test_pulse) return a.testPulse(d.a);
        // Check against Table 1 with what the box holds, before anything is sent.
        if (a.precheck(d)) |why| {
            a.addLog("  NOT SENT {s}: {s}", .{ keys, why });
            return;
        }
        if (d.what == .trigger) if (a.para) |p| {
            const m = p.channels[d.a - 1].mode;
            if (m != .trig and m != .train and m != .dc)
                a.addLog("  note: channel {d} is {s}; the box ignores a manual trigger then", .{ d.a, modeName(m) });
        };
        a.addLog("> {s}", .{keys});
        a.link.send(keys) catch |e| {
            a.addLog("  send failed: {s}", .{@errorName(e)});
            return;
        };
        switch (d.what) {
            .mode, .param => {
                const st = a.refreshChannel(d.a) orelse return;
                a.compare(d, st);
            },
            .connect, .disconnect => {
                a.refreshLinks();
                if (d.what == .connect) if (a.para) |p| {
                    const l = p.links[d.a - 1][d.b - 1];
                    a.addLog("  read back: {d} -> {d} {s}", .{ d.a, d.b, switch (l) {
                        .none => "NOT CONNECTED (differs)",
                        .inactive => "connected, inactive (target not TRIG/TRAIN, or source OFF)",
                        .active => "connected, active",
                    } });
                };
            },
            .check => a.showReply(keys),
            .all_off, .clear_paradigm, .clear_all, .paradigm_copy => a.refreshAll(),
            .paradigm_switch => {
                // The manual: wait about 100 ms after switching (Appendix D).
                a.io.sleep(.fromMilliseconds(100), .awake) catch {};
                a.refreshAll();
            },
            .trigger => {},
            else => a.addLog("  sent; the result is on the box's own display", .{}),
        }
    }

    fn precheck(a: *App, d: keypanel.Done) ?[]const u8 {
        var next = switch (d.what) {
            .mode, .param => a.settingsOf(d.a) orelse return null,
            .connect => a.settingsOf(d.a) orelse return null,
            else => return null,
        };
        switch (d.what) {
            .mode => next.mode = d.mode,
            .connect => next.triggers_others = true,
            .param => switch (d.param) {
                .m => next.m = std.math.cast(u32, d.value.toCount() orelse return "M must be a whole number") orelse return "M too large",
                else => {
                    const ns = d.value.toNanoseconds() orelse return "finer than 1 ns";
                    switch (d.param) {
                        .duration => next.duration = ns,
                        .delay => next.delay = ns,
                        .interval => next.interval = ns,
                        .m => unreachable,
                    }
                },
            },
            else => {},
        }
        if (protocol.check(next)) |v| return v.what;
        return null;
    }

    fn compare(a: *App, d: keypanel.Done, st: readback.ChannelState) void {
        var b: [32]u8 = undefined;
        switch (d.what) {
            .mode => a.addLog("  read back: channel {d} {s}{s}", .{ d.a, modeName(st.mode), if (st.mode == d.mode) "" else "  (DIFFERS from what was sent)" }),
            .param => {
                const got = st.params.get(d.param);
                const same = if (got) |g| if (d.param == .m)
                    g.toCount() != null and g.toCount() == d.value.toCount()
                else
                    g.toNanoseconds() != null and g.toNanoseconds() == d.value.toNanoseconds() else false;
                a.addLog("  read back: channel {d} {s} {s}{s}", .{ d.a, paramName(d.param), quantityText(got, d.param == .m, &b), if (same) "" else "  (DIFFERS: the box refused or rounded it)" });
            },
            else => {},
        }
    }

    // ------------------------------------------------ test pulse (key P)
    //
    // The box has no "one pulse with these settings" command: a manual trigger always uses
    // the channel's stored settings. So: read the channel, set it to TRIG with a 1 ms
    // duration and a 100 us delay (the minimum), trigger it, then write back what it had.
    // Order: mode first (so the new duration is checked against TRIG's rules, not the old
    // mode's), then duration and delay; restore duration and delay first, mode last.
    // A value the box held as unset (FFFF) cannot be written back: no key sequence unsets
    // a value. The plan says so before anything is sent.

    const pulse_duration: u64 = 1 * protocol.ns_per_ms;
    const pulse_delay: u64 = protocol.limits.delay_min; // 100 us

    fn plan_add(a: *App, comptime fmt: []const u8, args: anytype) void {
        const s = std.fmt.bufPrint(a.plan[a.plan_len..], fmt ++ "\n", args) catch return;
        a.plan_len += s.len;
    }

    /// Reads the channel and its connections, and writes the plan. False if it cannot.
    fn planPulse(a: *App, ch: u8) bool {
        a.plan_len = 0;
        a.pulse_old = null;
        a.refreshLinks();
        const old = a.refreshChannel(ch) orelse {
            a.addLog("  test pulse: could not read channel {d}; nothing sent", .{ch});
            return false;
        };
        a.pulse_old = old;
        var b: [4][32]u8 = undefined;
        a.plan_add("TEST PULSE on channel {d}: one 1 ms pulse, 100 us after the trigger.", .{ch});
        a.plan_add("  now:   {s}, DURATION {s}, DELAY {s}, INTERVAL {s}, M {s}", .{
            modeName(old.mode),
            quantityText(old.params.duration, false, &b[0]),
            quantityText(old.params.delay, false, &b[1]),
            quantityText(old.params.interval, false, &b[2]),
            quantityText(old.params.m, true, &b[3]),
        });
        a.plan_add("  steps: TRIG {d}, DURATION 1 ms, DELAY 100 us, trigger {d}, then restore", .{ ch, ch });
        if (old.params.duration == null)
            a.plan_add("  ! DURATION was unset (FFFF): it could not be put back and is now 1 ms", .{});
        if (old.params.delay == null)
            a.plan_add("  ! DELAY was unset (FFFF): it could not be put back and is now 100 us", .{});
        switch (old.mode) {
            .free_run, .train, .gate, .dc => a.plan_add("  ! it was {s}: that output stopped during the test and restarted after", .{modeName(old.mode)}),
            else => {},
        }
        if (a.para) |p| {
            var any = false;
            for (p.links[ch - 1], 1..) |l, t| if (l != .none) {
                if (!any) a.plan_add_raw("  ! internal connections: the pulse also triggered channel");
                any = true;
                const s = std.fmt.bufPrint(a.plan[a.plan_len..], " {d}", .{t}) catch continue;
                a.plan_len += s.len;
            };
            if (any) a.plan_add(" (if they are TRIG or TRAIN)", .{});
        }
        a.plan_add("  The settings are stored in the box: if this stops half-way, read channel {d} back.", .{ch});
        return true;
    }

    fn plan_add_raw(a: *App, s: []const u8) void {
        const n = @min(s.len, a.plan.len - a.plan_len);
        @memcpy(a.plan[a.plan_len..][0..n], s[0..n]);
        a.plan_len += n;
    }

    /// Sends keys, logged. False (and logged) on failure.
    fn sendLogged(a: *App, keys: []const u8, what: []const u8) bool {
        a.addLog("> {s}   {s}", .{ keys, what });
        a.link.send(keys) catch |e| {
            a.addLog("  send failed: {s}", .{@errorName(e)});
            return false;
        };
        return true;
    }

    fn testPulse(a: *App, ch: u8) void {
        const old = a.pulse_old orelse return;
        a.pulse_old = null;
        const now = a.refreshChannel(ch) orelse {
            a.addLog("  test pulse: could not read channel {d}; nothing sent", .{ch});
            return;
        };
        if (!std.meta.eql(now, old)) {
            a.addLog("  test pulse: channel {d} changed since the plan was shown; nothing sent", .{ch});
            return;
        }

        // Override, with each change checked as the box would check it.
        var s = a.settingsOf(ch) orelse return;
        var changed_mode = false;
        var changed_duration = false;
        var changed_delay = false;
        override: {
            if (old.mode != .trig) {
                s.mode = .trig;
                if (protocol.check(s)) |v| {
                    a.addLog("  NOT SENT TRIG {d}: {s}", .{ ch, v.what });
                    break :override;
                }
                const k = protocol.setMode(ch, .trig) catch break :override;
                if (!a.sendLogged(k.slice(), "test pulse: TRIG")) break :override;
                changed_mode = true;
            }
            if (nsOf(old.params.duration) != pulse_duration) {
                s.duration = pulse_duration;
                if (protocol.check(s)) |v| {
                    a.addLog("  NOT SENT DURATION 1 ms: {s}", .{v.what});
                    break :override;
                }
                const k = protocol.setTime(.duration, ch, pulse_duration) catch break :override;
                if (!a.sendLogged(k.slice(), "test pulse: DURATION 1 ms")) break :override;
                changed_duration = true;
            }
            if (nsOf(old.params.delay) != pulse_delay) {
                s.delay = pulse_delay;
                if (protocol.check(s)) |v| {
                    a.addLog("  NOT SENT DELAY 100 us: {s}", .{v.what});
                    break :override;
                }
                const k = protocol.setTime(.delay, ch, pulse_delay) catch break :override;
                if (!a.sendLogged(k.slice(), "test pulse: DELAY 100 us")) break :override;
                changed_delay = true;
            }
            // Fire only if the box holds what the pulse needs.
            const st = a.refreshChannel(ch) orelse break :override;
            if (st.mode != .trig or nsOf(st.params.duration) != pulse_duration or nsOf(st.params.delay) != pulse_delay) {
                a.addLog("  test pulse: the box does not hold TRIG / 1 ms / 100 us; NOT fired", .{});
                break :override;
            }
            const t = protocol.trigger(ch) catch break :override;
            if (a.sendLogged(t.slice(), "test pulse: FIRE")) {
                // Let the pulse finish (100 us + 1 ms) before the channel is changed again.
                a.io.sleep(.fromMilliseconds(50), .awake) catch {};
            }
        }

        // Restore whatever was changed: duration and delay first, mode last.
        var ok = true;
        if (changed_duration) ok = a.restoreTime(ch, .duration, old.params.duration) and ok;
        if (changed_delay) ok = a.restoreTime(ch, .delay, old.params.delay) and ok;
        if (changed_mode) {
            if (protocol.setMode(ch, old.mode)) |k| {
                ok = a.sendLogged(k.slice(), "restore mode") and ok;
            } else |_| ok = false;
        }
        const after = a.refreshChannel(ch) orelse {
            a.addLog("  !! could not read channel {d} back after restoring: check it (H {d} E)", .{ ch, ch });
            return;
        };
        const same_mode = after.mode == old.mode;
        const same_d = old.params.duration == null or nsOf(after.params.duration) == nsOf(old.params.duration);
        const same_l = old.params.delay == null or nsOf(after.params.delay) == nsOf(old.params.delay);
        if (ok and same_mode and same_d and same_l) {
            a.addLog("  restored: channel {d} reads back as before{s}", .{ ch, if (old.params.duration == null or old.params.delay == null) " (except values that were unset)" else "" });
        } else {
            a.addLog("  !! channel {d} is NOT as before: mode {s}{s}{s}", .{ ch, if (same_mode) "ok" else "DIFFERS", if (same_d) "" else ", DURATION DIFFERS", if (same_l) "" else ", DELAY DIFFERS" });
        }
    }

    fn restoreTime(a: *App, ch: u8, which: protocol.Param, old: ?protocol.Quantity) bool {
        const q = old orelse return true; // unset: cannot be written back; the plan said so
        const ns = q.toNanoseconds() orelse return false;
        const k = protocol.setTime(which, ch, ns) catch |e| {
            a.addLog("  !! cannot write back {s} ({s})", .{ paramName(which), @errorName(e) });
            return false;
        };
        return a.sendLogged(k.slice(), if (which == .duration) "restore DURATION" else "restore DELAY");
    }

    fn showReply(a: *App, keys: []const u8) void {
        const text = a.link.request(a.gpa, keys) catch |e| {
            a.addLog("  no reply: {s}", .{@errorName(e)});
            return;
        };
        defer a.gpa.free(text);
        // What the box said, as it said it, and the table updated from it where possible.
        if (std.mem.eql(u8, keys, protocol.check_all)) {
            if (readback.parseParadigm(text)) |p| {
                a.para = p;
                a.addLog("  the table above is this reply ({d} bytes)", .{text.len});
                return;
            } else |_| {}
        } else if (std.mem.eql(u8, keys, protocol.check_connections) or std.mem.eql(u8, keys, "HXXE")) {
            const links = readback.parseConnections(text) catch null;
            if (links) |l| if (a.para) |*p| {
                p.links = l;
            };
        } else if (keys.len == 3 and keys[1] >= '1' and keys[1] <= '8') {
            const reply = readback.parseChannel(text) catch null;
            if (reply) |r| if (a.para) |*p| {
                if (r.channel >= 1 and r.channel <= 8) p.channels[r.channel - 1] = r.state;
            };
        }
        var it = std.mem.tokenizeAny(u8, text, "\r\n");
        while (it.next()) |line| {
            if (std.mem.trim(u8, line, " ").len == 0) continue;
            a.addLog("  | {s}", .{line});
        }
    }
};

fn nsOf(q: ?protocol.Quantity) ?u64 {
    return if (q) |v| v.toNanoseconds() else null;
}

fn confirmText(w: keypanel.What) []const u8 {
    return switch (w) {
        .paradigm_switch => "Switch paradigm",
        .paradigm_copy => "Copy paradigm (overwrites the target)",
        .clear_paradigm => "CLEAR this paradigm (all settings and connections)",
        .clear_all => "CLEAR ALL 8 PARADIGMS",
        else => "Send",
    };
}

fn modeName(m: protocol.Mode) []const u8 {
    return switch (m) {
        .off => "OFF",
        .free_run => "FREE-RUN",
        .train => "TRAIN",
        .trig => "TRIG",
        .dc => "DC",
        .gate => "GATE",
    };
}

fn paramName(p: protocol.Param) []const u8 {
    return switch (p) {
        .duration => "DURATION",
        .delay => "DELAY",
        .interval => "INTERVAL",
        .m => "M",
    };
}

fn quantityText(q: ?protocol.Quantity, is_count: bool, buf: []u8) []const u8 {
    const v = q orelse return "-";
    if (is_count) {
        const n = v.toCount() orelse return "?";
        return std.fmt.bufPrint(buf, "{d}", .{n}) catch "?";
    }
    const ns = v.toNanoseconds() orelse return "?";
    return protocol.formatNs(ns, buf);
}

// ---------------------------------------------------------------- drawing

const bold = "\x1b[1m";
const dim = "\x1b[2m";
const reset = "\x1b[0m";
const red = "\x1b[1;31m";
const yellow = "\x1b[1;33m";
const cyan = "\x1b[36m";
const rule = "  " ++ dim ++ "────────────────────────────────────────────────────────────────────────────" ++ reset ++ "\r\n";

fn draw(a: *App, w: *Io.Writer) !void {
    try w.writeAll("\x1b[H\x1b[2J");
    if (a.live)
        try w.print(" " ++ bold ++ "Master-8 key panel" ++ reset ++ "   " ++ red ++ "LIVE: {s}" ++ reset, .{a.where})
    else
        try w.print(" " ++ bold ++ "Master-8 key panel" ++ reset ++ "   " ++ cyan ++ "SIMULATOR ({s})" ++ reset, .{a.why_sim});
    if (a.para) |p| try w.print("      paradigm {d}", .{p.number});
    try w.writeAll("\r\n" ++ rule);

    // The channels, as last read back.
    try w.writeAll(dim ++ "   ch  mode       DURATION    DELAY       INTERVAL    M       triggers" ++ reset ++ "\r\n");
    if (a.para) |p| {
        for (p.channels, 1..) |st, ch| {
            var b: [4][32]u8 = undefined;
            try w.print("   {d}   {s:<10} {s:<11} {s:<11} {s:<11} {s:<7} ", .{
                ch,
                modeName(st.mode),
                quantityText(st.params.duration, false, &b[0]),
                quantityText(st.params.delay, false, &b[1]),
                quantityText(st.params.interval, false, &b[2]),
                quantityText(st.params.m, true, &b[3]),
            });
            for (p.links[ch - 1], 1..) |l, t| switch (l) {
                .none => {},
                .inactive => try w.print(dim ++ "{d}+ " ++ reset, .{t}),
                .active => try w.print("{d}* ", .{t}),
            };
            try w.writeAll("\r\n");
        }
    } else {
        try w.writeAll("   (not read yet: H A E)\r\n");
        for (0..7) |_| try w.writeAll("\r\n");
    }
    try w.writeAll(rule);

    // The panel as letters, laid out as the box's keypad (photo of the owner's unit,
    // 2026-12-16): the clock column on the left, then a 3 x 8 grid. Keys that may come
    // next are lit; the rest are dimmed while a sequence is being typed.
    var obuf0: [32]keypanel.Option = undefined;
    const offered: []const keypanel.Option = if (a.confirm != null) &.{} else a.panel.options(&obuf0);
    const Cell = struct { key: u8, label: []const u8 };
    // Each cell: the keyboard key in bold, then the panel's label. On the box 0 shares a key
    // with TIMER, the point with M and 9 with ALL: the label shows the second meaning.
    const keypad = [3][8]Cell{
        .{ .{ .key = 'B', .label = "CLEAR" }, .{ .key = 'F', .label = "FREE" }, .{ .key = 'C', .label = "DC" }, .{ .key = 'D', .label = "DURA" }, .{ .key = 'W', .label = "TIMER/0" }, .{ .key = '1', .label = "" }, .{ .key = '2', .label = "" }, .{ .key = '3', .label = "" } },
        .{ .{ .key = 'X', .label = "CNCT" }, .{ .key = 'T', .label = "TRAIN" }, .{ .key = 'G', .label = "GATE" }, .{ .key = 'L', .label = "DELAY" }, .{ .key = 'M', .label = "M/." }, .{ .key = '4', .label = "" }, .{ .key = '5', .label = "" }, .{ .key = '6', .label = "" } },
        .{ .{ .key = 'E', .label = "ENTER" }, .{ .key = 'R', .label = "TRIG" }, .{ .key = 'O', .label = "OFF" }, .{ .key = 'I', .label = "INTER" }, .{ .key = 'H', .label = "CHECK" }, .{ .key = '7', .label = "" }, .{ .key = '8', .label = "" }, .{ .key = '9', .label = "" } },
    };
    const clock = [3]Cell{ .{ .key = 'K', .label = "CLK-DISP" }, .{ .key = 'S', .label = "STOP-W" }, .{ .key = 'Z', .label = "CLK-RST" } };
    // Column widths: clock, five function columns, three digit columns.
    const clock_w = 14;
    const fn_w = 11;
    const digit_w = 4;
    try w.writeAll("  " ++ dim ++ "CLOCK" ++ reset);
    try w.splatByteAll(' ', clock_w - 5);
    try w.writeAll(dim ++ "(the arrow keys and RESET have no serial code)" ++ reset ++ "\r\n");
    const typing = a.panel.n > 0;
    for (0..3) |r| {
        try w.writeAll("  ");
        try keyCell(w, clock[r], clock_w, lit(offered, clock[r].key), typing);
        for (keypad[r], 0..) |c, col| {
            // Dual keys are lit if either meaning may come next.
            var on = lit(offered, c.key);
            if (c.key == 'W') on = on or lit(offered, '0');
            if (c.key == 'M') on = on or lit(offered, '.');
            try keyCell(w, c, if (col < 5) fn_w else digit_w, on, typing);
        }
        // ALL sits on the 9 key; on the keyboard it is A.
        if (r == 2) try keyCell(w, Cell{ .key = 'A', .label = "ALL" }, 0, lit(offered, 'A'), typing);
        try w.writeAll("\r\n");
    }
    try w.writeAll("  " ++ red ++ "!" ++ reset ++ " ALL OFF now   " ++ bold ++ "P" ++ reset ++ " test pulse 1 ms (PC only)   " ++
        bold ++ "Esc" ++ reset ++ " drop   " ++ bold ++ "Bksp" ++ reset ++ " back   " ++ bold ++ "Q" ++ reset ++ " quit\r\n");
    try w.writeAll(rule);

    // What is being typed, and the pane of what may come next.
    var sbuf: [64]u8 = undefined;
    try w.writeAll("  keys  ");
    // Digits and the point run together (1.4, not 1 . 4); everything else is spaced.
    const toks = a.panel.typed();
    for (toks, 0..) |t, ti| {
        const next_numeric = ti + 1 < toks.len and isNumeric(toks[ti + 1]);
        // A parameter's channel digit is followed by the value's digits: keep that gap.
        const is_channel = ti == 1 and (toks[0].key == 'D' or toks[0].key == 'L' or toks[0].key == 'I' or toks[0].key == 'M');
        try w.print(bold ++ "{s}" ++ reset, .{t.name});
        if (!(isNumeric(t) and next_numeric and !is_channel)) try w.writeAll(" ");
    }
    if (a.panel.n > 0) try w.print("  " ++ dim ++ "sends" ++ reset ++ " {s}", .{a.panel.sends(&sbuf)});
    try w.writeAll("\r\n");

    var obuf: [32]keypanel.Option = undefined;
    const opts: []const keypanel.Option = if (a.confirm != null or a.panel.n == 0) &.{} else a.panel.options(&obuf);
    if (opts.len > 0) {
        const rows = (opts.len + 1) / 2;
        const two = opts.len > 6;
        const nrows = if (two) rows else opts.len;
        const width: usize = 36;
        try w.writeAll("  ┌ next ");
        for (0..(if (two) 2 * width else width) - 6) |_| try w.writeAll("─");
        try w.writeAll("┐\r\n");
        for (0..nrows) |r| {
            try w.writeAll("  │ ");
            try cell(w, opts[r], width - 1);
            if (two) {
                if (r + rows < opts.len) try cell(w, opts[r + rows], width) else try w.splatByteAll(' ', width);
            }
            try w.writeAll("│\r\n");
        }
        try w.writeAll("  └");
        for (0..(if (two) 2 * width else width)) |_| try w.writeAll("─");
        try w.writeAll("┘\r\n");
    }
    if (a.confirm != null and a.plan_len > 0) {
        var lines = std.mem.splitScalar(u8, a.plan[0..a.plan_len], '\n');
        while (lines.next()) |line| try w.print("  " ++ yellow ++ "{s}" ++ reset ++ "\r\n", .{line});
    }
    if (a.note_len > 0) {
        const color = if (a.confirm != null) yellow else cyan;
        try w.print("  {s}{s}" ++ reset ++ "\r\n", .{ color, a.note[0..a.note_len] });
    }

    // The last sequence: what was sent and what came back. Plain text, cut to the width.
    try w.writeAll(rule);
    const cols: usize = if (a.size[1] > 4) a.size[1] - 3 else 200;
    for (0..a.log_count) |i| {
        const line = a.log[i][0..a.log_len[i]];
        try w.print("  {s}\r\n", .{line[0..@min(line.len, cols)]});
    }
}

/// Draws into memory, then shows only as many lines as the terminal has rows, so the
/// channel table at the top never scrolls away. The last line gets no newline (it would
/// scroll the screen by one).
fn show(a: *App, term: *Term, out: *Io.Writer) !void {
    a.size = term.size();
    var buf: [64 * 1024]u8 = undefined;
    var w: Io.Writer = .fixed(&buf);
    draw(a, &w) catch {}; // full buffer: show what fits
    const frame = w.buffered();
    const rows: usize = if (a.size[0] > 0) a.size[0] else 50;
    var shown: usize = 0;
    var it = std.mem.splitSequence(u8, frame, "\r\n");
    while (it.next()) |line| {
        if (shown == rows) break;
        if (shown > 0) try out.writeAll("\r\n");
        try out.writeAll(line);
        shown += 1;
    }
    try out.writeAll(reset);
    try out.flush();
}

fn isNumeric(t: keypanel.Token) bool {
    return t.name.len == 1 and (std.ascii.isDigit(t.name[0]) or t.name[0] == '.');
}

fn lit(offered: []const keypanel.Option, key: u8) bool {
    for (offered) |o| {
        if (o.key == key) return true;
        if (o.last != 0 and key >= o.key and key <= o.last) return true;
    }
    return false;
}

/// One keypad key: the keyboard key in bold, then the panel's label, padded to width.
/// While a sequence is typed, keys that may come next are in reverse video, others dim.
fn keyCell(w: *Io.Writer, c: anytype, width: usize, on: bool, typing: bool) !void {
    const style = if (!typing) "" else if (on) "\x1b[7m" else dim;
    // ENTER has no letter: it is the Enter key, shown by name.
    if (c.key == 'E') {
        try w.print("{s}" ++ bold ++ "ENTER" ++ reset, .{style});
        if (width > 5) try w.splatByteAll(' ', width - 5);
        return;
    }
    try w.print("{s}" ++ bold ++ "{c}" ++ reset ++ "{s}", .{ style, c.key, style });
    var used: usize = 1;
    if (c.label.len > 0) {
        try w.print(" {s}", .{c.label});
        used += 1 + c.label.len;
    }
    try w.writeAll(reset);
    if (width > used) try w.splatByteAll(' ', width - used);
}

fn cell(w: *Io.Writer, o: keypanel.Option, width: usize) !void {
    var kb: [3]u8 = .{ o.key, '-', o.last };
    const k: []const u8 = if (o.key == 'E') "Ent" else if (o.last != 0) &kb else kb[0..1];
    try w.print(bold ++ "{s:<3}" ++ reset ++ " ", .{k});
    const room = width - 5;
    const label = o.label[0..@min(o.label.len, room)];
    try w.writeAll(label);
    try w.splatByteAll(' ', room - label.len + 1);
}

// ---------------------------------------------------------------- entry

pub fn run(io: Io, arena: std.mem.Allocator, gpa: std.mem.Allocator, out: *Io.Writer, args: []const [:0]const u8) !void {
    var port_name: ?[]const u8 = null;
    var cfg: master8.serial.Config = .{};
    var force_sim = false;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const opt = args[i];
        if (std.mem.eql(u8, opt, "--sim")) {
            force_sim = true;
            continue;
        }
        const known = std.mem.eql(u8, opt, "--port") or std.mem.eql(u8, opt, "--baud") or std.mem.eql(u8, opt, "--format");
        if (!known or i + 1 >= args.len) {
            try out.print("panel: unknown option or missing value: {s}\n\n" ++ usage, .{opt});
            return error.Usage;
        }
        i += 1;
        const v = args[i];
        if (std.mem.eql(u8, opt, "--port")) {
            port_name = v;
        } else if (std.mem.eql(u8, opt, "--baud")) {
            cfg.baud = std.fmt.parseInt(u32, v, 10) catch return error.Usage;
        } else {
            const baud = cfg.baud;
            cfg = probe.parseFormat(v) orelse return error.Usage;
            cfg.baud = baud;
        }
    }

    var sim = Sim.init(gpa);
    defer sim.deinit();
    var port: master8.serial.Port = undefined;
    var dev: device.Master8 = undefined;
    var where_buf: [96]u8 = undefined;
    var app: App = .{ .io = io, .gpa = gpa, .link = .{ .sim = &sim }, .where = "", .live = false };
    // No --port: the one PL-2303 (the Master-8's USB bridge), if there is exactly one.
    // Connecting sends only a read-back (H A E), so finding it by itself is safe.
    var why_sim: []const u8 = "--sim given";
    if (port_name == null and !force_sim) {
        var found: ?[]const u8 = null;
        var count: usize = 0;
        for (master8.ports.list(io, arena) catch &.{}) |info| if (info.isPl2303()) {
            found = info.name;
            count += 1;
        };
        if (count == 1) port_name = found else why_sim = if (count == 0)
            "no Master-8 (PL-2303) port found; see m8ctl ports, or give --port"
        else
            "more than one PL-2303 port: give --port";
    }
    if (force_sim) port_name = null;
    app.why_sim = why_sim;
    if (port_name) |p| {
        for (master8.ports.list(io, arena) catch &.{}) |info|
            if (std.ascii.eqlIgnoreCase(info.name, p) and info.kind == .amt_sol) {
                try out.print("{s} is Intel AMT Serial-over-LAN, not the Master-8. Refusing.\n", .{p});
                return error.Reported;
            };
        port = master8.serial.Port.open(p, cfg) catch |e| {
            try out.print("cannot open {s} at {f}: {s}\n", .{ p, cfg, @errorName(e) });
            return error.Reported;
        };
        dev = .{ .port = &port, .io = io, .gpa = gpa };
        app.link = .{ .dev = &dev };
        app.live = true;
        app.where = std.fmt.bufPrint(&where_buf, "{s} {f}", .{ p, cfg }) catch p;
    }
    defer if (app.live) port.close();

    var term = Term.enter() catch |e| {
        try out.print("panel needs a terminal (stdin is not one: {s})\n", .{@errorName(e)});
        return error.Reported;
    };
    defer term.leave();
    try out.writeAll("\x1b[?1049h\x1b[?25l"); // alternate screen, cursor hidden
    defer {
        out.writeAll("\x1b[?25h\x1b[?1049l") catch {};
        out.flush() catch {};
    }

    // On connect: read-backs only.
    app.say("Reading the box (H A E)...", .{});
    try show(&app, &term, out);
    app.refreshAll();
    app.note_len = 0;
    if (app.live)
        app.say("Connected. Only read-backs have been sent. Type a panel key.", .{})
    else
        app.say("Simulator: try D 2 1.4 M ENTER  (channel 2 duration 1.4 ms).", .{});

    try show(&app, &term, out);
    while (true) {
        // Wait for a key; every 200 ms look for a resize and redraw if there was one.
        const k = readKey(&term, 200);
        if (k == .none) {
            const now = term.size();
            if (now[0] != app.size[0] or now[1] != app.size[1]) try show(&app, &term, out);
            continue;
        }
        if (!try app.key(k)) break;
        try show(&app, &term, out);
    }
}
