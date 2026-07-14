const DIR: []const u8 = "/sys/class/gpio";
const EXPORT: []const u8 = "export";
const DIRECTION: []const u8 = "direction";
const uS_TO_SEC = 1000 * 1000 * 1000;
const DAY = 86400;
const second: std.Io.Duration = .fromSeconds(1);
const half_second: std.Io.Duration = .fromMilliseconds(500);

const PINS = [_]u16{
    517,
    518,
    525,
    531,
};

fn exportPin(comptime pin: u16, io: std.Io) !void {
    log.debug("export pin {}", .{pin});
    var dir = try std.Io.Dir.openDirAbsolute(io, DIR, .{});
    defer dir.close(io);
    var file = dir.openFile(io, EXPORT, .{ .mode = .write_only }) catch |err| {
        log.err("unable to open export `{s}` `{s}`", .{ DIR, EXPORT });
        return err;
    };
    defer file.close(io);
    const pinname = std.fmt.comptimePrint("{}", .{pin});
    var writer = file.writer(io, &.{});
    writer.interface.writeAll(pinname) catch switch (writer.err.?) {
        error.DeviceBusy => {
            // The internet seems to think this is the error when it's already
            // exported... let's see if it's right.
        },
        else => return writer.err.?,
    };

    const pin_dir = std.fmt.comptimePrint("gpio{}", .{pin});
    var direction_dir = dir.openDir(io, pin_dir, .{}) catch |err| {
        log.err("unable to open pindir `{s}` `{s}`", .{ DIR, pin_dir });
        return err;
    };
    defer direction_dir.close(io);
    var direction_file = try direction_dir.openFile(io, DIRECTION, .{ .mode = .read_write });
    defer direction_file.close(io);
    var buf: [4]u8 = undefined;
    var r = direction_file.reader(io, &buf);
    var w = direction_file.writer(io, &.{});
    try r.interface.fill(3);
    if (!std.mem.eql(u8, buf[0..3], "out")) {
        try w.interface.writeAll("out");
    }
}

const PinLevel = enum(u8) {
    low = '0',
    high = '1',
};

fn pinSet(comptime pin: u16, comptime level: PinLevel, io: std.Io) !void {
    var dir = try std.Io.Dir.openDirAbsolute(io, DIR, .{});
    defer dir.close(io);
    const pinvalue = std.fmt.comptimePrint("gpio{}/value", .{pin});
    var file = try dir.openFile(io, pinvalue, .{ .mode = .read_write });
    defer file.close(io);
    var w = file.writer(io, &.{});

    try w.interface.writeByte(@intFromEnum(level));
}

fn pinGet(comptime pin: u16, io: std.Io) !PinLevel {
    var dir = try std.Io.Dir.openDirAbsolute(io, DIR, .{});
    defer dir.close(io);
    const pinvalue = std.fmt.comptimePrint("gpio{}/value", .{pin});
    var file = try dir.openFile(io, pinvalue, .{ .mode = .read_only });
    defer file.close(io);
    var buf: [2]u8 = undefined;
    var r = file.reader(io, &buf);
    return try r.interface.takeEnum(PinLevel, .native);
}

/// Returns the value the pin was set to
fn pinToggle(comptime pin: u16, io: std.Io) !PinLevel {
    switch (try pinGet(pin, io)) {
        .high => {
            try pinLow(pin, io);
            return .low;
        },
        .low => {
            try pinHigh(pin, io);
            return .high;
        },
    }
}

fn pinLow(comptime pin: u16, io: std.Io) !void {
    try pinSet(pin, .low, io);
}

fn pinHigh(comptime pin: u16, io: std.Io) !void {
    try pinSet(pin, .high, io);
}

fn rave(comptime count: u8, io: std.Io) !void {
    log.err("time to RAVE", .{});
    for (0..count) |_| {
        io.sleep(half_second, .real) catch unreachable;
        inline for (PINS) |pin| try pinHigh(pin, io);
        io.sleep(half_second, .real) catch unreachable;
        inline for (PINS) |pin| try pinLow(pin, io);
    }
}

fn timeModeCore(current_time: i64, on_time: u32, off_time: u32) !std.Io.Duration {
    var sleep: i64 = DAY;
    if (current_time == off_time) {
        inline for (PINS) |pin| try pinLow(pin);
        sleep += on_time - off_time;
    } else if (current_time == on_time) {
        inline for (.{PINS[3]}) |pin| try pinHigh(pin);
        sleep += off_time - on_time;
    } else {
        return 30;
    }
    return .fromSeconds(@abs(@mod(sleep, DAY)));
}

fn timeMode(on: u32, off: u32, offset: i32, io: std.Io) !void {
    const mask: i64 = ~@as(i64, 3);
    _ = on;
    _ = off;
    _ = offset;
    _ = io;
    _ = mask;

    while (true) {
        @panic("unreachable");
        //const cal_time = @mod(instant + offset, DAY) & mask;
        //log.debug("current time {} mod DAY {}", .{ instant + offset, cal_time });
        //const sleep_for = try timeModeCore(cal_time, on, off);
        //io.sleep(second, .real);
    }
}

fn oneShot(m: Mode, argv: *std.process.Args.Iterator, io: std.Io) !void {
    var targets: [PINS.len]?u16 = @splat(null);
    var count: usize = 0;
    while (argv.next()) |target| {
        if (count >= PINS.len) @panic("supplied too many pins");
        targets[count] = std.fmt.parseUnsigned(u16, target, 10) catch null;
        count += 1;
    }

    for (0..count) |i| {
        if (targets[i]) |target| {
            inline for (PINS, 0..) |pin, j| {
                if (j == target) {
                    switch (m) {
                        .toggle => _ = try pinToggle(pin, io),
                        .high => _ = try pinHigh(pin, io),
                        .low => _ = try pinLow(pin, io),
                        else => unreachable,
                    }
                    break;
                }
            }
        }
    }
}

const Mode = enum {
    nos,
    rave,
    time,
    toggle,
    high,
    low,
};

fn parseTime(raw_time: []const u8) !i32 {
    const time = std.mem.trim(u8, raw_time, " \t");
    const hour_str, const min_str = if (std.mem.indexOfScalar(u8, time, ':')) |i|
        .{ time[0..i], time[i..] }
    else
        .{ time[0..2], time[2..4] };

    const hour = try std.fmt.parseInt(i32, hour_str, 0);
    const min = try std.fmt.parseInt(i32, min_str, 0);
    log.debug("parsed time {}", .{(hour * 60 + min) * 60});
    return (hour * 60 + min) * 60;
}

pub fn main(init: std.process.Init) !void {
    inline for (PINS) |pin| try exportPin(pin, init.io);

    var on_time: u32 = 27600; // 07:40
    var off_time: u32 = 2400; // 00:40
    var offset: i32 = -25200; // -0700

    var mode: Mode = .nos;
    var argv = init.minimal.args.iterate();
    const arg0 = argv.next();
    _ = arg0;
    while (argv.next()) |arg| {
        if (std.meta.stringToEnum(Mode, arg)) |m| {
            mode = m;
            switch (m) {
                .toggle, .high, .low => {
                    try oneShot(mode, &argv, init.io);
                },
                else => {},
            }
        } else {
            if (std.mem.eql(u8, "--ontime", arg)) {
                on_time = @abs(try parseTime(argv.next() orelse return error.IncompleteArgs));
                log.debug("on time {}", .{on_time});
            } else if (std.mem.eql(u8, "--offtime", arg)) {
                off_time = @abs(try parseTime(argv.next() orelse return error.IncompleteArgs));
                log.debug("off time {}", .{off_time});
            } else if (std.mem.eql(u8, "--offset", arg)) {
                offset = try parseTime(argv.next() orelse return error.IncompleteArgs);
                log.debug("offset {}", .{offset});
            }
        }
    }

    switch (mode) {
        .nos, .rave => try rave(10, init.io),
        .time => try timeMode(on_time, off_time, offset, init.io),
        .toggle, .high, .low => {},
    }
}

const std = @import("std");
const log = std.log;
