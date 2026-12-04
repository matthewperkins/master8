//! `m8ctl probe`: find out how this Master-8 talks, without changing any of its settings.
//!
//! It sends only CHECK read-backs (`H ...`), the read-back echo switch (`B 1 E`, then
//! `B 0 E`), and CLEAR DISPLAY (`Y`). Every byte sent and received goes to a log with
//! timestamps, as hex and as text, and each step's received bytes are also saved raw, so they
//! can become the readback parser's test fixtures.
//!
//! What the run answers (HANDOFF.md "Still unknown"):
//!   1. the baud rate (tries 19200, then 9600, unless --baud is given)
//!   2. the exact text of H A E, H 1 E, H X E, H E and the B 1 echo, with line endings
//!   3. whether the box keeps up with a command sent without gaps between characters

const std = @import("std");
const builtin = @import("builtin");
const master8 = @import("master8");
const serial = master8.serial;
const Io = std.Io;
const Allocator = std.mem.Allocator;

pub const Options = struct {
    port: []const u8,
    /// Tried in order until one gets a readable reply to `H A E`.
    bauds: []const u32,
    /// Data bits, parity and stop bits; `baud` is taken from `bauds`.
    format: serial.Config = .{},
    char_delay_ms: u32 = 2,
    out_dir: []const u8,
    /// How long to wait for the first byte of a reply.
    first_byte_ms: u32 = 1500,
    /// A reply is over after this long with no new byte.
    quiet_ms: u32 = 700,
    /// Hard limit per step.
    max_step_ms: u32 = 10_000,
};

const Step = struct {
    name: []const u8,
    send: []const u8,
    /// null: use Options.char_delay_ms.
    char_delay_ms: ?u32 = null,
    /// Listen this long when nothing is sent (the first step).
    listen_ms: u32 = 0,
    what: []const u8,
};

/// Detection steps, run at each candidate baud until one gets a reply.
const detect_steps = [_]Step{
    .{ .name = "listen", .send = "", .listen_ms = 1500, .what = "anything sent unprompted (is read-back B=1 or B=2 already on?)" },
    .{ .name = "check-all", .send = "HAE", .what = "H A E: dump of the current paradigm" },
};

/// Run once the baud is known.
const rest_steps = [_]Step{
    .{ .name = "check-ch1", .send = "H1E", .what = "H 1 E: channel 1 mode and D, L, I, M" },
    .{ .name = "check-conn", .send = "HXE", .what = "H X E: 8x8 connection table" },
    .{ .name = "check-modes", .send = "HE", .what = "H E: modes of active channels and current paradigm" },
    .{ .name = "check-ch1-nodelay", .send = "H1E", .char_delay_ms = 0, .what = "H 1 E again with no gap between characters: does the box keep up?" },
    .{ .name = "check-all-spaces", .send = "H A E", .what = "H A E with spaces, as the manual writes it: are spaces ignored?" },
    .{ .name = "echo-on", .send = "B1E", .what = "B 1 E: echo the display to the PC from now on" },
    .{ .name = "clear-display", .send = "Y", .what = "CLEAR DISPLAY, with echo on: what does the echo look like?" },
    .{ .name = "check-ch1-echo", .send = "H1E", .what = "H 1 E with echo on: does the reply change?" },
    .{ .name = "echo-off", .send = "B0E", .what = "B 0 E: echo off again" },
};

pub const Result = struct {
    baud: ?u32,
    log_path: []const u8,
};

const Log = struct {
    io: Io,
    w: *Io.Writer,
    out: *Io.Writer,
    t0: Io.Timestamp,

    fn secs(l: *Log) f64 {
        const ns = l.t0.durationTo(Io.Timestamp.now(l.io, .awake)).nanoseconds;
        return @as(f64, @floatFromInt(ns)) / 1e9;
    }

    /// To the log file and the terminal.
    fn say(l: *Log, comptime fmt: []const u8, args: anytype) void {
        l.w.print("[{d:>11.6}] # " ++ fmt ++ "\n", .{l.secs()} ++ args) catch {};
        l.out.print(fmt ++ "\n", args) catch {};
        l.out.flush() catch {};
    }

    fn data(l: *Log, dir: []const u8, bytes: []const u8) void {
        l.w.print("[{d:>11.6}] {s} {d:>4} B  ", .{ l.secs(), dir, bytes.len }) catch {};
        for (bytes) |b| l.w.print("{X:0>2} ", .{b}) catch {};
        l.w.writeAll(" \"") catch {};
        escape(l.w, bytes) catch {};
        l.w.writeAll("\"\n") catch {};
    }
};

/// Printable ASCII as is, \r \n \t, everything else \xNN.
pub fn escape(w: *Io.Writer, bytes: []const u8) Io.Writer.Error!void {
    for (bytes) |b| switch (b) {
        '\r' => try w.writeAll("\\r"),
        '\n' => try w.writeAll("\\n"),
        '\t' => try w.writeAll("\\t"),
        '\\' => try w.writeAll("\\\\"),
        '"' => try w.writeAll("\\\""),
        0x20...0x21, 0x23...0x5b, 0x5d...0x7e => try w.writeByte(b),
        else => try w.print("\\x{X:0>2}", .{b}),
    };
}

/// Share of bytes that are printable ASCII or CR/LF/TAB. A reply at the wrong baud is mostly not.
pub fn printableShare(bytes: []const u8) f32 {
    if (bytes.len == 0) return 0;
    var n: usize = 0;
    for (bytes) |b| {
        if ((b >= 0x20 and b < 0x7f) or b == '\r' or b == '\n' or b == '\t') n += 1;
    }
    return @as(f32, @floatFromInt(n)) / @as(f32, @floatFromInt(bytes.len));
}

pub fn run(io: Io, arena: Allocator, out: *Io.Writer, opts: Options) !Result {
    try Io.Dir.cwd().createDirPath(io, opts.out_dir);
    const log_path = try std.fs.path.join(arena, &.{ opts.out_dir, "probe.log" });
    const file = try Io.Dir.cwd().createFile(io, log_path, .{});
    defer file.close(io);
    var file_buf: [8192]u8 = undefined;
    var fw: Io.File.Writer = .init(file, io, &file_buf);
    var log: Log = .{ .io = io, .w = &fw.interface, .out = out, .t0 = Io.Timestamp.now(io, .awake) };
    defer fw.interface.flush() catch {};

    try writeHeader(io, arena, &log, opts);

    var found: ?u32 = null;
    var summary: std.ArrayList(Summary) = .empty;

    for (opts.bauds) |baud| {
        var cfg = opts.format;
        cfg.baud = baud;
        var port = serial.Port.open(opts.port, cfg) catch |e| {
            log.say("open {s} at {f}: {s} (OS error {d})", .{ opts.port, cfg, @errorName(e), serial.last_os_error });
            return e;
        };
        defer port.close();
        log.say("opened {s} at {f}, {d} ms between characters", .{ opts.port, cfg, opts.char_delay_ms });

        var replied = false;
        for (detect_steps, 0..) |step, i| {
            const got = try runStep(io, arena, &log, &port, opts, baud, i, step);
            try summary.append(arena, .{ .baud = baud, .step = step, .rx = got });
            if (std.mem.eql(u8, step.name, "check-all") and got.len > 0) {
                const share = printableShare(got);
                if (share >= 0.8) {
                    replied = true;
                } else {
                    log.say("reply is only {d:.0}% printable: probably the wrong baud rate", .{share * 100});
                }
            }
        }
        if (!replied) {
            log.say("no readable reply at {d} baud", .{baud});
            continue;
        }

        found = baud;
        log.say("the box answers at {d} baud", .{baud});
        var echo_on = false;
        for (rest_steps, detect_steps.len..) |step, i| {
            const got = runStep(io, arena, &log, &port, opts, baud, i, step) catch |e| {
                log.say("step {s} failed: {s}", .{ step.name, @errorName(e) });
                if (echo_on) {
                    // Never leave the echo switched on because of a failure in between.
                    _ = runStep(io, arena, &log, &port, opts, baud, 99, rest_steps[rest_steps.len - 1]) catch {};
                }
                return e;
            };
            if (std.mem.eql(u8, step.name, "echo-on")) echo_on = true;
            if (std.mem.eql(u8, step.name, "echo-off")) echo_on = false;
            try summary.append(arena, .{ .baud = baud, .step = step, .rx = got });
        }
        break;
    }

    try writeSummary(&log, summary.items, found, opts);
    return .{ .baud = found, .log_path = log_path };
}

const Summary = struct { baud: u32, step: Step, rx: []const u8 };

fn runStep(io: Io, arena: Allocator, log: *Log, port: *serial.Port, opts: Options, baud: u32, index: usize, step: Step) ![]const u8 {
    log.w.print("\n", .{}) catch {};
    log.say("step {d} {s}: {s}", .{ index, step.name, step.what });

    // Anything left over from before belongs to no step: log it apart.
    var junk: [512]u8 = undefined;
    while (true) {
        const n = try port.read(&junk, 0);
        if (n == 0) break;
        log.data("rx(stale)", junk[0..n]);
    }

    if (step.send.len > 0) {
        const delay = step.char_delay_ms orelse opts.char_delay_ms;
        const t_start = log.secs();
        for (step.send, 0..) |b, i| {
            try port.write(&.{b});
            if (delay > 0 and i + 1 < step.send.len) {
                io.sleep(.fromMilliseconds(delay), .awake) catch {};
            }
        }
        log.data("tx", step.send);
        log.w.print("              # sent {d} characters in {d:.1} ms\n", .{ step.send.len, (log.secs() - t_start) * 1000 }) catch {};
    }

    var got: std.ArrayList(u8) = .empty;
    const first_ms = if (step.send.len == 0) step.listen_ms else opts.first_byte_ms;
    try collect(io, log, port, arena, &got, first_ms, opts.quiet_ms, opts.max_step_ms);

    if (got.items.len == 0) {
        log.say("  -> nothing received", .{});
    } else {
        log.out.print("  -> {d} bytes: \"", .{got.items.len}) catch {};
        escape(log.out, got.items) catch {};
        log.out.print("\"\n", .{}) catch {};
        log.out.flush() catch {};
        log.w.print("              # step total {d} bytes\n", .{got.items.len}) catch {};

        const bin_name = try std.fmt.allocPrint(arena, "{d:0>2}-{s}-{d}.bin", .{ index, step.name, baud });
        const bin_path = try std.fs.path.join(arena, &.{ opts.out_dir, bin_name });
        const f = try Io.Dir.cwd().createFile(io, bin_path, .{});
        defer f.close(io);
        try f.writeStreamingAll(io, got.items);
    }
    log.w.flush() catch {};
    return got.items;
}

/// Reads until `first_ms` passes with nothing, or `quiet_ms` passes after the last byte, or
/// `max_ms` in all. Each chunk is logged as it arrives.
fn collect(io: Io, log: *Log, port: *serial.Port, arena: Allocator, got: *std.ArrayList(u8), first_ms: u32, quiet_ms: u32, max_ms: u32) !void {
    const start = Io.Timestamp.now(io, .awake);
    var last: ?Io.Timestamp = null;
    var buf: [1024]u8 = undefined;
    while (true) {
        const now = Io.Timestamp.now(io, .awake);
        const elapsed = start.durationTo(now).toMilliseconds();
        if (elapsed >= max_ms) {
            log.say("  (still receiving after {d} ms; stopped listening)", .{max_ms});
            break;
        }
        const left: i64 = if (last) |t|
            @as(i64, quiet_ms) - t.durationTo(now).toMilliseconds()
        else
            @as(i64, first_ms) - elapsed;
        if (left <= 0) break;
        const wait: u32 = @intCast(@min(left, @as(i64, max_ms) - elapsed));
        const n = try port.read(&buf, wait);
        if (n > 0) {
            log.data("rx", buf[0..n]);
            try got.appendSlice(arena, buf[0..n]);
            last = Io.Timestamp.now(io, .awake);
        }
    }
}

fn writeHeader(io: Io, arena: Allocator, log: *Log, opts: Options) !void {
    const w = log.w;
    const real = Io.Timestamp.now(io, .real);
    const secs: u64 = @intCast(@divFloor(real.nanoseconds, std.time.ns_per_s));
    try w.print("# m8ctl probe log\n", .{});
    try w.print("# started   {f} UTC\n", .{DateTime.fromUnix(secs)});
    try w.print("# m8ctl     {s}, built for {s}-{s}\n", .{ master8.version, @tagName(builtin.cpu.arch), @tagName(builtin.os.tag) });
    try w.print("# port      {s}\n", .{opts.port});
    try w.print("# bauds     ", .{});
    for (opts.bauds) |b| try w.print("{d} ", .{b});
    try w.print("(format {s}, no flow control)\n", .{formatName(opts.format)});
    try w.print("# pacing    {d} ms between characters; reply over after {d} ms quiet\n", .{ opts.char_delay_ms, opts.quiet_ms });
    try w.print("# lines     [seconds since start] tx/rx <count> B  <hex bytes>  \"<text>\"\n", .{});
    try w.print("#           text escapes: \\r \\n \\t \\\\ \\\" \\xNN\n", .{});
    try w.print("# ports seen on this computer:\n", .{});
    const list = master8.ports.list(io, arena) catch &.{};
    for (list) |p| {
        try w.print("#   {s:<8} ", .{p.name});
        if (p.vid) |v| try w.print("{X:0>4}:{X:0>4} ", .{ v, p.pid orelse 0 }) else try w.print("          ", .{});
        try w.print("{s}  [{s}]\n", .{ p.description, @tagName(p.kind) });
    }
    try w.flush();
}

fn writeSummary(log: *Log, items: []const Summary, found: ?u32, opts: Options) !void {
    const w = log.w;
    try w.print("\n# ---- summary ----\n", .{});
    for (items) |s| {
        try w.print("# {d:>6} baud  {s:<20} sent \"{s}\"  received {d} B ({d:.0}% printable)\n", .{
            s.baud, s.step.name, s.step.send, s.rx.len, printableShare(s.rx) * 100,
        });
    }
    if (found) |b| {
        try w.print("# result: the box answers at {d} {s}\n", .{ b, formatName(opts.format) });
        // Unknown 3: compare the paced and unpaced H 1 E replies.
        var paced: ?[]const u8 = null;
        var fast: ?[]const u8 = null;
        for (items) |s| {
            if (std.mem.eql(u8, s.step.name, "check-ch1")) paced = s.rx;
            if (std.mem.eql(u8, s.step.name, "check-ch1-nodelay")) fast = s.rx;
        }
        if (paced != null and fast != null) {
            const same = std.mem.eql(u8, paced.?, fast.?);
            try w.print("# H 1 E with {d} ms gaps vs no gaps: {s}\n", .{
                opts.char_delay_ms,
                if (same) "identical replies" else "replies DIFFER (see the log)",
            });
        }
    } else {
        try w.print("# result: no readable reply at any baud tried\n", .{});
    }
    try w.flush();
}

const DateTime = struct {
    y: u16,
    mo: u8,
    d: u8,
    h: u8,
    mi: u8,
    s: u8,

    pub fn fromUnix(secs: u64) DateTime {
        const es: std.time.epoch.EpochSeconds = .{ .secs = secs };
        const yd = es.getEpochDay().calculateYearDay();
        const md = yd.calculateMonthDay();
        const ds = es.getDaySeconds();
        return .{
            .y = yd.year,
            .mo = md.month.numeric(),
            .d = @as(u8, md.day_index) + 1,
            .h = ds.getHoursIntoDay(),
            .mi = ds.getMinutesIntoHour(),
            .s = ds.getSecondsIntoMinute(),
        };
    }

    pub fn format(t: DateTime, w: *Io.Writer) Io.Writer.Error!void {
        try w.print("{d:0>4}-{d:0>2}-{d:0>2} {d:0>2}:{d:0>2}:{d:0>2}", .{ t.y, t.mo, t.d, t.h, t.mi, t.s });
    }

    /// `20261204-153012`, for folder names.
    pub fn compact(t: DateTime, buf: []u8) []const u8 {
        return std.fmt.bufPrint(buf, "{d:0>4}{d:0>2}{d:0>2}-{d:0>2}{d:0>2}{d:0>2}", .{ t.y, t.mo, t.d, t.h, t.mi, t.s }) catch "probe";
    }
};

pub fn defaultOutDir(io: Io, arena: Allocator) ![]const u8 {
    const real = Io.Timestamp.now(io, .real);
    const secs: u64 = @intCast(@divFloor(real.nanoseconds, std.time.ns_per_s));
    var buf: [32]u8 = undefined;
    return std.fmt.allocPrint(arena, "probe-{s}", .{DateTime.fromUnix(secs).compact(&buf)});
}

test "escape" {
    var buf: [64]u8 = undefined;
    var w: Io.Writer = .fixed(&buf);
    try escape(&w, "D1 Err\r\n\x01\"");
    try std.testing.expectEqualStrings("D1 Err\\r\\n\\x01\\\"", w.buffered());
}

test "printable share" {
    try std.testing.expectEqual(@as(f32, 1), printableShare("H1 TRIG\r\n"));
    try std.testing.expect(printableShare("\xff\xfe\x80a") < 0.5);
}

test "date" {
    const t = DateTime.fromUnix(1_796_394_896); // 2026-12-04 15:14:56 UTC
    var buf: [32]u8 = undefined;
    try std.testing.expectEqualStrings("20261204-151456", t.compact(&buf));
}

pub fn parityChar(p: serial.Parity) u8 {
    return switch (p) {
        .none => 'N',
        .odd => 'O',
        .even => 'E',
    };
}

/// `8N1`, `7E1`, ... (static storage; formats are few).
pub fn formatName(c: serial.Config) []const u8 {
    const names = [_][]const u8{ "7N1", "7N2", "7O1", "7O2", "7E1", "7E2", "8N1", "8N2", "8O1", "8O2", "8E1", "8E2" };
    for (names) |n| {
        const p = parseFormat(n).?;
        if (p.data_bits == c.data_bits and p.parity == c.parity and p.stop_bits == c.stop_bits) return n;
    }
    return "?";
}

/// `8N1`, `7E1`, `7O2`, ...
pub fn parseFormat(s: []const u8) ?serial.Config {
    if (s.len != 3) return null;
    var c: serial.Config = .{};
    c.data_bits = switch (s[0]) {
        '7' => 7,
        '8' => 8,
        else => return null,
    };
    c.parity = switch (std.ascii.toUpper(s[1])) {
        'N' => .none,
        'O' => .odd,
        'E' => .even,
        else => return null,
    };
    c.stop_bits = switch (s[2]) {
        '1' => 1,
        '2' => 2,
        else => return null,
    };
    return c;
}

test "parse format" {
    const c = parseFormat("7e2").?;
    try std.testing.expectEqual(@as(u8, 7), c.data_bits);
    try std.testing.expectEqual(serial.Parity.even, c.parity);
    try std.testing.expectEqual(@as(u8, 2), c.stop_bits);
    try std.testing.expect(parseFormat("9N1") == null);
}
