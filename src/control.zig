//! m8ctl's commands that talk to the box: dump, set, mode, trigger, connect, disconnect, off.
//! Every change is validated first and read back after; what the box holds is printed.

const std = @import("std");
const Io = std.Io;
const master8 = @import("master8");
const probe = @import("probe.zig");
const protocol = master8.protocol;
const readback = master8.readback;
const device = master8.device;

pub const usage =
    \\  Commands that talk to the box (options: --port P, --baud N, --format 8N1):
    \\  m8ctl dump                          the current paradigm (H A E), read-only
    \\  m8ctl set CH duration|delay|interval TIME   e.g. set 8 duration 2ms
    \\  m8ctl set CH m N                    pulses per train
    \\  m8ctl mode CH off|free|train|trig|dc|gate
    \\  m8ctl trigger CH                    one manual trigger (not timed: see docs)
    \\  m8ctl connect SRC DST / disconnect SRC DST
    \\  m8ctl off CH                        that channel to OFF
    \\  m8ctl off all                       EVERY channel of the paradigm to OFF (O A E)
    \\  TIME: 2ms, 500us, 1.5s. Each change is checked against the manual's limits first,
    \\  then read back from the box.
    \\
;

pub const commands = [_][]const u8{ "dump", "set", "mode", "trigger", "connect", "disconnect", "off" };

pub fn isCommand(cmd: []const u8) bool {
    for (commands) |c| if (std.mem.eql(u8, c, cmd)) return true;
    return false;
}

const Opts = struct {
    port: ?[]const u8 = null,
    cfg: master8.serial.Config = .{},
    rest: []const []const u8,
};

fn parseOpts(arena: std.mem.Allocator, out: *Io.Writer, args: []const [:0]const u8) !Opts {
    var o: Opts = .{ .rest = &.{} };
    var rest: std.ArrayList([]const u8) = .empty;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const a = args[i];
        if (std.mem.eql(u8, a, "--port") or std.mem.eql(u8, a, "--baud") or std.mem.eql(u8, a, "--format")) {
            if (i + 1 >= args.len) {
                try out.print("{s} needs a value\n", .{a});
                return error.Usage;
            }
            i += 1;
            const v = args[i];
            if (std.mem.eql(u8, a, "--port")) {
                o.port = v;
            } else if (std.mem.eql(u8, a, "--baud")) {
                o.cfg.baud = std.fmt.parseInt(u32, v, 10) catch return usageErr(out, "--baud: not a number");
            } else {
                const baud = o.cfg.baud;
                o.cfg = probe.parseFormat(v) orelse return usageErr(out, "--format: e.g. 8N1");
                o.cfg.baud = baud;
            }
        } else try rest.append(arena, a);
    }
    o.rest = rest.items;
    return o;
}

fn usageErr(out: *Io.Writer, msg: []const u8) error{Usage} {
    out.print("{s}\n", .{msg}) catch {};
    return error.Usage;
}

fn findPort(io: Io, arena: std.mem.Allocator, out: *Io.Writer, given: ?[]const u8) ![]const u8 {
    const list = master8.ports.list(io, arena) catch &.{};
    if (given) |p| {
        for (list) |info| if (std.ascii.eqlIgnoreCase(info.name, p) and info.kind == .amt_sol)
            return usageErr(out, "that port is Intel AMT Serial-over-LAN, not the Master-8");
        return p;
    }
    var found: ?[]const u8 = null;
    var n: usize = 0;
    for (list) |info| if (info.isPl2303()) {
        found = info.name;
        n += 1;
    };
    if (n != 1) return usageErr(out, "give the port with --port (no single PL-2303 port found; see m8ctl ports)");
    return found.?;
}

fn channelArg(out: *Io.Writer, s: []const u8) !protocol.Channel {
    const ch = std.fmt.parseInt(u8, s, 10) catch return usageErr(out, "channel must be 1-8");
    if (ch < 1 or ch > 8) return usageErr(out, "channel must be 1-8");
    return ch;
}

pub fn run(io: Io, arena: std.mem.Allocator, gpa: std.mem.Allocator, out: *Io.Writer, cmd: []const u8, args: []const [:0]const u8) !void {
    const o = try parseOpts(arena, out, args);
    const r = o.rest;
    const port_name = try findPort(io, arena, out, o.port);

    var port = master8.serial.Port.open(port_name, o.cfg) catch |e| {
        try out.print("cannot open {s} at {f}: {s}\n", .{ port_name, o.cfg, @errorName(e) });
        return error.Reported;
    };
    defer port.close();
    var log_ctx: Logger = .{ .out = out };
    var m: device.Master8 = .{
        .port = &port,
        .io = io,
        .gpa = gpa,
        .on_send = .{ .ctx = &log_ctx, .func = Logger.sent },
    };

    const eq = std.mem.eql;
    if (eq(u8, cmd, "dump")) {
        if (r.len != 0) return usageErr(out, "dump takes no arguments");
        try printParadigm(out, try m.paradigm());
    } else if (eq(u8, cmd, "set")) {
        if (r.len != 3) return usageErr(out, "set CH duration|delay|interval|m VALUE");
        const ch = try channelArg(out, r[0]);
        const which: protocol.Param = if (eq(u8, r[1], "duration")) .duration else if (eq(u8, r[1], "delay")) .delay else if (eq(u8, r[1], "interval")) .interval else if (eq(u8, r[1], "m")) .m else return usageErr(out, "parameter: duration, delay, interval or m");
        const result = if (which == .m) blk: {
            const n = std.fmt.parseInt(u32, r[2], 10) catch return usageErr(out, "m: a whole number");
            break :blk m.setM(ch, n);
        } else blk: {
            const ns = protocol.parseTime(r[2]) catch return usageErr(out, "time: e.g. 2ms, 500us, 1.5s");
            break :blk m.setTime(ch, which, ns);
        };
        try report(&m, out, ch, result);
    } else if (eq(u8, cmd, "mode")) {
        if (r.len != 2) return usageErr(out, "mode CH off|free|train|trig|dc|gate");
        const ch = try channelArg(out, r[0]);
        const mode: protocol.Mode = if (eq(u8, r[1], "off")) .off else if (eq(u8, r[1], "free")) .free_run else if (eq(u8, r[1], "train")) .train else if (eq(u8, r[1], "trig")) .trig else if (eq(u8, r[1], "dc")) .dc else if (eq(u8, r[1], "gate")) .gate else return usageErr(out, "mode: off, free, train, trig, dc or gate");
        try report(&m, out, ch, m.setMode(ch, mode));
    } else if (eq(u8, cmd, "trigger")) {
        if (r.len != 1) return usageErr(out, "trigger CH");
        const ch = try channelArg(out, r[0]);
        const st = try m.channel(ch);
        if (st.mode != .trig and st.mode != .train)
            try out.print("note: channel {d} is {s}; the box ignores a manual trigger unless TRIG or TRAIN\n", .{ ch, st.mode.code() });
        try m.trigger(ch);
    } else if (eq(u8, cmd, "connect") or eq(u8, cmd, "disconnect")) {
        if (r.len != 2) return usageErr(out, "connect|disconnect SRC DST");
        const a = try channelArg(out, r[0]);
        const b = try channelArg(out, r[1]);
        const links = (if (eq(u8, cmd, "connect")) m.connect(a, b) else m.disconnect(a, b)) catch |e| {
            try report(&m, out, a, e);
            return;
        };
        try printLinks(out, links);
    } else if (eq(u8, cmd, "off")) {
        if (r.len != 1) return usageErr(out, "off CH | off all");
        if (eq(u8, r[0], "all")) {
            try m.allOff();
            try printParadigm(out, try m.paradigm());
        } else {
            const ch = try channelArg(out, r[0]);
            try report(&m, out, ch, m.setMode(ch, .off));
        }
    } else unreachable;
}

const Logger = struct {
    out: *Io.Writer,
    fn sent(ctx: *anyopaque, keys: []const u8) void {
        const l: *Logger = @ptrCast(@alignCast(ctx));
        // CHECKs are not worth showing; changes are.
        if (keys.len > 0 and keys[0] == 'H') return;
        l.out.print("> {s}\n", .{keys}) catch {};
    }
};

fn report(m: *device.Master8, out: *Io.Writer, ch: protocol.Channel, result: device.Error!void) !void {
    result catch |e| switch (e) {
        error.WouldViolate => {
            const v = m.last_violation.?;
            try out.print("NOT SENT: {s} (the box would show {c}{d} Err)\n", .{ v.what, v.letter, ch });
            return error.Reported;
        },
        error.NotApplied => {
            try out.print("SENT, BUT THE BOX DOES NOT HOLD IT. Channel {d} now reads:\n", .{ch});
            try printChannel(out, ch, try m.channel(ch));
            return error.Reported;
        },
        error.OutOfRange => {
            try out.print("NOT SENT: out of the manual's range (Table 1)\n", .{});
            return error.Reported;
        },
        error.NotRepresentable => {
            try out.print("NOT SENT: needs more than 4 digits or finer than 1 us; the box would round it\n", .{});
            return error.Reported;
        },
        else => return e,
    };
    try out.print("ok, read back:\n", .{});
    try printChannel(out, ch, try m.channel(ch));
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

fn printChannel(out: *Io.Writer, ch: protocol.Channel, st: readback.ChannelState) !void {
    var b: [4][32]u8 = undefined;
    try out.print("  {d}  {s:<8} D {s:<10} L {s:<10} I {s:<10} M {s}\n", .{
        ch,
        @tagName(st.mode),
        quantityText(st.params.duration, false, &b[0]),
        quantityText(st.params.delay, false, &b[1]),
        quantityText(st.params.interval, false, &b[2]),
        quantityText(st.params.m, true, &b[3]),
    });
}

fn printLinks(out: *Io.Writer, links: readback.Links) !void {
    try out.print("connections (source -> target):\n", .{});
    var any = false;
    for (links, 1..) |row, a| for (row, 1..) |l, b| {
        if (l == .none) continue;
        any = true;
        try out.print("  {d} -> {d}  {s}\n", .{ a, b, if (l == .active) "active" else "inactive (target not TRIG/TRAIN, or source OFF)" });
    };
    if (!any) try out.print("  none\n", .{});
}

fn printParadigm(out: *Io.Writer, p: readback.Paradigm) !void {
    try out.print("paradigm {d}\n", .{p.number});
    for (p.channels, 1..) |st, ch| try printChannel(out, @intCast(ch), st);
    try printLinks(out, p.links);
}
