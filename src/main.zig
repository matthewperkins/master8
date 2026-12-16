//! m8ctl: command-line control of a Master-8-cp.

const std = @import("std");
const builtin = @import("builtin");
const master8 = @import("master8");
const probe = @import("probe.zig");
const control = @import("control.zig");
const panel = @import("panel.zig");
const Io = std.Io;

const usage =
    \\m8ctl {s}: Master-8-cp control
    \\
    \\usage:
    \\  m8ctl ports
    \\      List serial ports, the Master-8's PL-2303 USB bridge first.
    \\
    \\  m8ctl probe [PORT] [--baud auto|N] [--format 8N1] [--char-delay MS] [--out DIR]
    \\      Find out how the box answers, changing none of its settings. It sends only
    \\      CHECK read-backs (H A E, H 1 E, H X E, H E), CLEAR DISPLAY (Y), and the
    \\      read-back echo on and off again (B 1 E ... B 0 E). Everything sent and
    \\      received is saved in DIR (default: probe-<date>-<time>).
    \\      PORT: COM5, /dev/ttyUSB0, ... Omitted: the one PL-2303 port, if exactly one.
    \\      --baud auto (default) tries 19200, then 9600 only if 19200 got no readable
    \\      reply. Bytes sent at the wrong rate arrive as random keys, so if you know the
    \\      rate (press ALL twice on the front panel), give it.
    \\      --format: data bits, parity (N/O/E), stop bits, as set on the box's front
    \\      panel (ALL twice, then ENTER through bits, parity, stop). Default 8N1.
    \\      --char-delay: ms between characters (default 2).
    \\
++ control.usage ++ "\n" ++ panel.usage;

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(arena);

    var out_buf: [4096]u8 = undefined;
    var out_fw: Io.File.Writer = .init(.stdout(), io, &out_buf);
    const out = &out_fw.interface;
    defer out.flush() catch {};

    if (builtin.os.tag == .windows) _ = timeBeginPeriod(1); // 1 ms sleeps for character pacing

    if (args.len < 2) {
        try out.print(usage, .{master8.version});
        return;
    }
    const cmd = args[1];
    if (eql(cmd, "ports")) {
        try cmdPorts(io, arena, out);
    } else if (eql(cmd, "probe")) {
        cmdProbe(io, arena, out, args[2..]) catch |e| switch (e) {
            error.Usage => {
                out.flush() catch {}; // exit() skips the deferred flush
                std.process.exit(2);
            },
            else => {
                out.flush() catch {};
                std.debug.print("m8ctl probe: {s}\n", .{@errorName(e)});
                std.process.exit(1);
            },
        };
    } else if (eql(cmd, "panel")) {
        panel.run(io, arena, init.gpa, init.environ_map, out, args[2..]) catch |e| {
            out.flush() catch {};
            switch (e) {
                error.Usage => std.process.exit(2),
                error.Reported => std.process.exit(1),
                else => {
                    std.debug.print("m8ctl panel: {s}\n", .{@errorName(e)});
                    std.process.exit(1);
                },
            }
        };
    } else if (control.isCommand(cmd)) {
        control.run(io, arena, init.gpa, out, cmd, args[2..]) catch |e| {
            out.flush() catch {};
            switch (e) {
                error.Usage => std.process.exit(2),
                error.Reported => std.process.exit(1),
                else => {
                    std.debug.print("m8ctl {s}: {s}\n", .{ cmd, @errorName(e) });
                    std.process.exit(1);
                },
            }
        };
    } else if (eql(cmd, "help") or eql(cmd, "--help") or eql(cmd, "-h")) {
        try out.print(usage, .{master8.version});
    } else if (eql(cmd, "version") or eql(cmd, "--version")) {
        try out.print("m8ctl {s}\n", .{master8.version});
    } else {
        try out.print("unknown command \"{s}\"\n\n" ++ usage, .{ cmd, master8.version });
        out.flush() catch {};
        std.process.exit(2);
    }
}

const timeBeginPeriod = if (builtin.os.tag == .windows)
    struct {
        extern "winmm" fn timeBeginPeriod(uPeriod: u32) callconv(.winapi) u32;
    }.timeBeginPeriod
else
    undefined;

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

fn cmdPorts(io: Io, arena: std.mem.Allocator, out: *Io.Writer) !void {
    const list = try master8.ports.list(io, arena);
    if (list.len == 0) {
        try out.print("no serial ports found\n", .{});
    }
    for (list) |p| {
        try out.print("{s:<14} ", .{p.name});
        if (p.vid) |v| try out.print("{X:0>4}:{X:0>4}  ", .{ v, p.pid orelse 0 }) else try out.print("           ", .{});
        try out.print("{s}\n", .{p.description});
        const label = p.kind.label();
        if (label.len > 0) try out.print("{s:<14} -> {s}\n", .{ "", label });
    }
    switch (builtin.os.tag) {
        .linux => try out.print("\nBuilt-in and PCIe ports (/dev/ttyS*) are not listed: name them yourself.\n", .{}),
        else => {},
    }
}

fn cmdProbe(io: Io, arena: std.mem.Allocator, out: *Io.Writer, args: []const [:0]const u8) !void {
    var port: ?[]const u8 = null;
    var bauds: []const u32 = &.{ 19200, 9600 };
    var char_delay: u32 = 2;
    var format: master8.serial.Config = .{};
    var out_dir: ?[]const u8 = null;

    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const a = args[i];
        if (eql(a, "--baud") or eql(a, "--char-delay") or eql(a, "--out") or eql(a, "--format")) {
            if (i + 1 >= args.len) {
                try out.print("{s} needs a value\n", .{a});
                return error.Usage;
            }
            i += 1;
            const v = args[i];
            if (eql(a, "--baud")) {
                if (!eql(v, "auto")) {
                    const b = std.fmt.parseInt(u32, v, 10) catch {
                        try out.print("--baud: not a number: {s}\n", .{v});
                        return error.Usage;
                    };
                    const one = try arena.alloc(u32, 1);
                    one[0] = b;
                    bauds = one;
                }
            } else if (eql(a, "--format")) {
                format = probe.parseFormat(v) orelse {
                    try out.print("--format: expected e.g. 8N1 or 7E1, not {s}\n", .{v});
                    return error.Usage;
                };
            } else if (eql(a, "--char-delay")) {
                char_delay = std.fmt.parseInt(u32, v, 10) catch {
                    try out.print("--char-delay: not a number: {s}\n", .{v});
                    return error.Usage;
                };
            } else {
                out_dir = v;
            }
        } else if (a.len > 0 and a[0] == '-') {
            try out.print("unknown option {s}\n", .{a});
            return error.Usage;
        } else if (port == null) {
            port = a;
        } else {
            try out.print("one port only\n", .{});
            return error.Usage;
        }
    }

    const list = master8.ports.list(io, arena) catch &.{};
    if (port == null) {
        var found: ?[]const u8 = null;
        var count: usize = 0;
        for (list) |p| if (p.isPl2303()) {
            found = p.name;
            count += 1;
        };
        if (count != 1) {
            try out.print("{s}: name the port, e.g. `m8ctl probe COM5`. Ports seen:\n\n", .{
                if (count == 0) "no PL-2303 (Master-8 USB) port found" else "more than one PL-2303 port",
            });
            try cmdPorts(io, arena, out);
            return error.Usage;
        }
        port = found;
        try out.print("using {s}, the one PL-2303 port\n", .{found.?});
    }
    for (list) |p| {
        if (std.ascii.eqlIgnoreCase(p.name, port.?) and p.kind == .amt_sol) {
            try out.print("{s} is Intel AMT Serial-over-LAN, not a real serial port. Refusing.\n", .{p.name});
            return error.Usage;
        }
    }

    const dir = out_dir orelse try probe.defaultOutDir(io, arena);
    try out.print(
        \\Probing {s}. Read-only: CHECK read-backs, CLEAR DISPLAY, echo on/off.
        \\If an animal is connected to the stimulator outputs, disconnect it first: at a
        \\wrong baud rate the box receives random keys.
        \\
        \\
    , .{port.?});
    out.flush() catch {};

    const r = probe.run(io, arena, out, .{
        .port = port.?,
        .bauds = bauds,
        .char_delay_ms = char_delay,
        .format = format,
        .out_dir = dir,
    }) catch |e| {
        if (builtin.os.tag == .windows and e == error.PortNotFound) for (list) |p| {
            if (std.ascii.eqlIgnoreCase(p.name, port.?) and p.kind == .prolific) try out.print(
                \\
                \\Windows lists {s}, but its driver is not running. In Device Manager it probably
                \\shows code 10: Prolific's current driver refuses older PL-2303 chips (HXA/XA).
                \\See docs/probe.md, "Windows: the PL-2303 driver".
                \\
            , .{p.name});
        };
        return e;
    };
    if (r.baud) |b| {
        try out.print("\nDone: the box answers at {d} {s}. Log and raw replies: {s}\n", .{ b, probe.formatName(format), dir });
    } else {
        try out.print(
            \\
            \\No readable reply. Things to check:
            \\  - the rear toggle is on the connector you are using (USB or Serial); it may
            \\    need a power cycle after switching
            \\  - the baud rate: press ALL twice on the front panel, then --baud N
            \\  - DB-9: a null-modem cable or adapter (TX/RX crossed)
            \\  - the port name (m8ctl ports)
            \\Log: {s}
            \\
        , .{r.log_path});
    }
}
