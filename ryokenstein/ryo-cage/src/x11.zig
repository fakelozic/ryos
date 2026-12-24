//! Our end of a line to an X11 server: the bytes, not what they are for (that is `x11_wm.zig`).
//!
//! X11 is a talk in one direction with answers now and then. Every request has a number, counted by both
//! sides; an answer, an error and an event carry the number of the last request the server had read. So a
//! question is noted with its number, and when an answer comes the note says what was asked.
//!
//! Nothing here waits. The X11 server is an app of ours at the same time and may be waiting for us.

const std = @import("std");
const zui = @import("zui");
const sys = zui.os.sys;
const linux = std.os.linux;
const Allocator = std.mem.Allocator;

/// The numbers of the requests we use.
pub const op = struct {
    pub const create_window = 1;
    pub const change_attributes = 2;
    pub const destroy_window = 4;
    pub const map_window = 8;
    pub const configure_window = 12;
    pub const get_geometry = 14;
    pub const intern_atom = 16;
    pub const get_atom_name = 17;
    pub const change_property = 18;
    pub const delete_property = 19;
    pub const get_property = 20;
    pub const set_selection_owner = 22;
    pub const convert_selection = 24;
    pub const send_event = 25;
    pub const set_input_focus = 42;
    pub const get_input_focus = 43;
    pub const query_extension = 98;
    pub const kill_client = 113;
};

/// The numbers of the events we read.
pub const ev = struct {
    pub const failed = 0;
    pub const reply = 1;
    pub const focus_in = 9;
    pub const focus_out = 10;
    pub const create = 16;
    pub const destroy = 17;
    pub const unmap = 18;
    pub const map = 19;
    pub const map_request = 20;
    pub const reparent = 21;
    pub const configure = 22;
    pub const configure_request = 23;
    pub const property = 28;
    pub const selection_clear = 29;
    pub const selection_request = 30;
    pub const selection = 31;
    pub const client_message = 33;
    /// Longer than the others.
    pub const generic = 35;
};

/// What to be told of a window.
pub const mask = struct {
    pub const structure = 1 << 17;
    pub const substructure = 1 << 19;
    pub const substructure_redirect = 1 << 20;
    pub const focus = 1 << 21;
    pub const property = 1 << 22;
};

/// Atoms that have the same number everywhere.
pub const atom = struct {
    pub const none = 0;
    pub const primary = 1;
    pub const atom = 4;
    pub const cardinal = 6;
    pub const resource_manager = 23;
    pub const string = 31;
    pub const window = 33;
    pub const wm_hints = 35;
    pub const wm_name = 39;
    pub const wm_normal_hints = 40;
    pub const wm_class = 67;
    pub const wm_transient_for = 68;
};

/// A message of 32 bytes or more, as it came.
pub const Bytes = struct {
    all: []const u8,

    pub fn byte(b: Bytes, at: usize) u8 {
        return b.all[at];
    }

    pub fn half(b: Bytes, at: usize) u16 {
        return std.mem.readInt(u16, b.all[at..][0..2], .little);
    }

    pub fn signed(b: Bytes, at: usize) i16 {
        return @bitCast(b.half(at));
    }

    pub fn word(b: Bytes, at: usize) u32 {
        return std.mem.readInt(u32, b.all[at..][0..4], .little);
    }

    /// What it is, without the mark that another app sent it.
    pub fn kind(b: Bytes) u8 {
        return b.all[0] & 0x7f;
    }

    pub fn fromApp(b: Bytes) bool {
        return b.all[0] & 0x80 != 0;
    }
};

/// The value of a property. An app may put anything there.
pub const Property = struct {
    kind: u32 = 0,
    /// 8, 16 or 32 bits each; 0: the property isn't there.
    format: u8 = 0,
    /// So many bytes were left out.
    more: u32 = 0,
    bytes: []const u8 = &.{},

    pub fn of(reply: Bytes) Property {
        const each: usize = switch (reply.byte(1)) {
            8, 16, 32 => |n| n / 8,
            else => return .{},
        };
        const len = @min(@as(usize, reply.word(16)) * each, reply.all.len - 32);
        return .{ .kind = reply.word(8), .format = reply.byte(1), .more = reply.word(12), .bytes = reply.all[32..][0 .. len - len % each] };
    }

    /// How many words it has.
    pub fn count(q: Property) usize {
        return if (q.format == 32) q.bytes.len / 4 else 0;
    }

    pub fn word(q: Property, i: usize) ?u32 {
        return if (i < q.count()) std.mem.readInt(u32, q.bytes[i * 4 ..][0..4], .little) else null;
    }

    pub fn has(q: Property, value: u32) bool {
        for (0..q.count()) |i| if (q.word(i).? == value) return true;
        return false;
    }

    pub fn text(q: Property) []const u8 {
        return if (q.format == 8) q.bytes else "";
    }
};

/// Two halves of a word, the first one first.
pub fn two(a: anytype, b: anytype) u32 {
    return @as(u32, low(a)) | @as(u32, low(b)) << 16;
}

fn low(v: anytype) u16 {
    return @truncate(@as(u64, @bitCast(@as(i64, @intCast(v)))));
}

pub fn Connection(comptime Ask: type) type {
    return struct {
        const C = @This();

        gpa: Allocator,
        fd: sys.fd_t,
        /// The server took us in.
        open: bool = false,
        ended: bool = false,
        /// Empty: the server closed it.
        reason: []const u8 = "",
        in: std.ArrayList(u8) = .empty,
        in_start: usize = 0,
        out: std.ArrayList(u8) = .empty,
        /// The number of the last request.
        sent: u64 = 0,
        asked: std.ArrayList(Asked) = .empty,
        asked_start: usize = 0,

        // What the server said of itself.
        root: u32 = 0,
        width: u16 = 0,
        height: u16 = 0,
        /// Our own ids are `base` and what `ids` adds.
        base: u32 = 0,
        ids: u32 = 0,
        ids_given: u32 = 0,

        const Asked = struct { number: u64, what: Ask };

        pub const Message = union(enum) {
            event: Bytes,
            answer: struct { to: Ask, bytes: Bytes },
            /// There is no answer: what it was about is gone, most likely.
            refused: Ask,
        };

        /// The longest answer that is read. What we ask for is always shorter.
        const max_answer = 1 << 22;
        /// What may wait for a server that doesn't read.
        const max_waiting = 1 << 24;
        const max_asked = 1 << 17;

        /// Takes the socket.
        pub fn init(gpa: Allocator, fd: sys.fd_t) C {
            var c: C = .{ .gpa = gpa, .fd = fd };
            // "l": our numbers have their small end first. Version 11.0, and nothing to prove who we are.
            c.add(&.{ 'l', 0, 11, 0, 0, 0, 0, 0, 0, 0, 0, 0 });
            return c;
        }

        pub fn deinit(c: *C) void {
            sys.close(c.fd);
            c.in.deinit(c.gpa);
            c.out.deinit(c.gpa);
            c.asked.deinit(c.gpa);
            c.* = undefined;
        }

        pub fn end(c: *C, reason: []const u8) void {
            if (c.ended) return;
            c.ended = true;
            c.reason = reason;
            c.out.clearRetainingCapacity();
        }

        /// A number for something new of ours.
        pub fn newId(c: *C) u32 {
            const step = c.ids & -%c.ids;
            c.ids_given += 1;
            return c.base | (step *% c.ids_given & c.ids);
        }

        /// Whether the app that made `a` made `b` too.
        pub fn sameApp(c: *const C, a: u32, b: u32) bool {
            return (a ^ b) & ~c.ids == 0;
        }

        // ── sending ──────────────────────────────────────────────────────────────────────────

        fn add(c: *C, bytes: []const u8) void {
            if (c.ended) return;
            if (c.out.items.len + bytes.len > max_waiting) return c.end("the X11 server doesn't read any more");
            c.out.appendSlice(c.gpa, bytes) catch c.end("out of memory");
        }

        /// One request: its number, the byte beside it, its words, and last bytes of any length.
        pub fn requestWith(c: *C, code: u8, beside: u8, words: []const u32, bytes: []const u8) void {
            const len = 1 + words.len + (bytes.len + 3) / 4;
            std.debug.assert(len <= std.math.maxInt(u16));
            var head: [4]u8 = .{ code, beside, 0, 0 };
            std.mem.writeInt(u16, head[2..4], @intCast(len), .little);
            c.add(&head);
            for (words) |w| {
                var four: [4]u8 = undefined;
                std.mem.writeInt(u32, &four, w, .little);
                c.add(&four);
            }
            c.add(bytes);
            c.add(@as([3]u8, @splat(0))[0 .. (4 - bytes.len % 4) % 4]);
            c.sent += 1;
        }

        pub fn request(c: *C, code: u8, beside: u8, words: []const u32) void {
            c.requestWith(code, beside, words, "");
        }

        /// The request right before this has an answer, and this is what it will be about.
        pub fn expect(c: *C, what: Ask) void {
            if (c.asked.items.len - c.asked_start >= max_asked) return c.end("the X11 server doesn't answer any more");
            c.asked.append(c.gpa, .{ .number = c.sent, .what = what }) catch c.end("out of memory");
        }

        pub fn setProperty(c: *C, window: u32, name: u32, kind: u32, words: []const u32) void {
            // Always short: the longest is a list of windows.
            c.request2(op.change_property, 0, &.{ window, name, kind, 32, @intCast(words.len) }, words);
        }

        fn request2(c: *C, code: u8, beside: u8, first: []const u32, second: []const u32) void {
            c.requestWith(code, beside, first, "");
            // Its length counts both.
            if (c.ended or second.len == 0) return;
            const at = c.out.items.len - 4 * (1 + first.len);
            std.mem.writeInt(u16, c.out.items[at + 2 ..][0..2], @intCast(1 + first.len + second.len), .little);
            for (second) |w| {
                var four: [4]u8 = undefined;
                std.mem.writeInt(u32, &four, w, .little);
                c.add(&four);
            }
        }

        pub fn setText(c: *C, window: u32, name: u32, kind: u32, text: []const u8) void {
            c.requestWith(op.change_property, 0, &.{ window, name, kind, 8, @intCast(text.len) }, text);
        }

        pub fn dropProperty(c: *C, window: u32, name: u32) void {
            c.request(op.delete_property, 0, &.{ window, name });
        }

        /// At most `most` words of it.
        pub fn askProperty(c: *C, window: u32, name: u32, most: u32, take: bool, what: Ask) void {
            c.request(op.get_property, @intFromBool(take), &.{ window, name, 0, 0, most });
            c.expect(what);
        }

        /// A message to a window's app. `to`: 0, or what those who shall hear it listen for.
        pub fn message(c: *C, window: u32, to: u32, about: u32, kind: u32, data: [5]u32) void {
            c.sendEvent(window, to, [_]u32{ ev.client_message | 32 << 8, about, kind } ++ data);
        }

        /// Any event, as if the server had sent it. Every one is as long as this.
        pub fn sendEvent(c: *C, window: u32, to: u32, event: [8]u32) void {
            c.request(op.send_event, 0, &([_]u32{ window, to } ++ event));
        }

        pub fn askExtension(c: *C, name: []const u8, what: Ask) void {
            c.requestWith(op.query_extension, 0, &.{two(name.len, 0)}, name);
            c.expect(what);
        }

        pub fn askAtom(c: *C, name: []const u8, what: Ask) void {
            c.requestWith(op.intern_atom, 0, &.{two(name.len, 0)}, name);
            c.expect(what);
        }

        pub fn waiting(c: *const C) bool {
            return c.out.items.len > 0;
        }

        /// Sends what the socket takes, without waiting.
        pub fn flush(c: *C) void {
            var from: usize = 0;
            while (from < c.out.items.len) {
                const left = c.out.items[from..];
                from += sys.check(linux.sendto(c.fd, left.ptr, left.len, linux.MSG.NOSIGNAL | linux.MSG.DONTWAIT, null, 0)) catch |err| switch (err) {
                    error.Interrupted => continue,
                    error.WouldBlock => break,
                    else => return c.end(""),
                };
            }
            c.out.replaceRangeAssumeCapacity(0, from, &.{});
        }

        // ── receiving ────────────────────────────────────────────────────────────────────────

        /// Reads the socket once. False when nothing was there.
        pub fn fill(c: *C) bool {
            if (c.ended) return false;
            const room = 1 << 16;
            if (c.in_start > 0) {
                c.in.replaceRangeAssumeCapacity(0, c.in_start, &.{});
                c.in_start = 0;
            }
            c.in.ensureUnusedCapacity(c.gpa, room) catch {
                c.end("out of memory");
                return false;
            };
            const into = c.in.unusedCapacitySlice();
            const got = while (true) {
                break sys.check(linux.recvfrom(c.fd, into.ptr, into.len, linux.MSG.DONTWAIT, null, null)) catch |err| switch (err) {
                    error.Interrupted => continue,
                    error.WouldBlock => return false,
                    else => {
                        c.end("");
                        return false;
                    },
                };
            };
            if (got == 0) {
                c.end("");
                return false;
            }
            c.in.items.len += got;
            return true;
        }

        /// The next whole message already read, or null. Its bytes are good until the next `fill`.
        pub fn next(c: *C) ?Message {
            while (!c.ended) {
                const have = c.in.items[c.in_start..];
                if (!c.open) return c.greet(have);
                if (have.len < 32) return null;
                const b: Bytes = .{ .all = have };
                const long = b.kind() == ev.reply or b.kind() == ev.generic;
                const len = 32 + if (long) @as(usize, b.word(4)) * 4 else 0;
                if (len > max_answer) {
                    c.end("an answer that is too long");
                    return null;
                }
                if (have.len < len) return null;
                c.in_start += len;
                const whole: Bytes = .{ .all = have[0..len] };
                switch (have[0]) {
                    ev.failed, ev.reply => {
                        const what = c.whatFor(whole.half(2), have[0] == ev.reply) orelse continue;
                        return if (have[0] == ev.reply) .{ .answer = .{ .to = what, .bytes = whole } } else .{ .refused = what };
                    },
                    else => return .{ .event = whole },
                }
            }
            return null;
        }

        /// The question with this number, or null if none was one. Older ones will never be answered.
        fn whatFor(c: *C, number: u16, answered: bool) ?Ask {
            defer if (c.asked_start == c.asked.items.len) {
                c.asked.clearRetainingCapacity();
                c.asked_start = 0;
            } else if (c.asked_start > 1024 and c.asked_start * 2 > c.asked.items.len) {
                c.asked.replaceRangeAssumeCapacity(0, c.asked_start, &.{});
                c.asked_start = 0;
            };
            if (c.asked_start == c.asked.items.len) return null;
            const first = c.asked.items[c.asked_start];
            // The server answers in order, so it is the first one, or an error of a request before that.
            if (@as(u16, @truncate(first.number)) != number) {
                if (answered) c.end("an answer to nothing");
                return null;
            }
            c.asked_start += 1;
            return first.what;
        }

        /// The server's first words.
        fn greet(c: *C, have: []const u8) ?Message {
            if (have.len < 8) return null;
            const b: Bytes = .{ .all = have };
            const len = 8 + @as(usize, b.half(6)) * 4;
            if (have.len < len) return null;
            if (have[0] != 1 or len < 40) {
                c.end("the X11 server won't have us");
                return null;
            }
            const formats = 40 + (@as(usize, b.half(24)) + 3) / 4 * 4;
            const screen = formats + @as(usize, b.byte(29)) * 8;
            if (len < screen + 40) {
                c.end("the X11 server has no screen");
                return null;
            }
            c.base = b.word(12);
            c.ids = b.word(16);
            c.root = b.word(screen);
            c.width = b.half(screen + 20);
            c.height = b.half(screen + 22);
            c.open = true;
            c.in_start += len;
            return c.next();
        }
    };
}

test "a request has its length, and bytes end on a whole word" {
    var pair: [2]sys.fd_t = undefined;
    _ = try sys.check(linux.socketpair(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.NONBLOCK, 0, &pair));
    defer sys.close(pair[1]);
    var c: Connection(u8) = .init(std.testing.allocator, pair[0]);
    defer c.deinit();
    c.out.clearRetainingCapacity();
    c.setText(7, 8, 9, "hello");
    try std.testing.expectEqualSlices(u8, &.{ 18, 0, 8, 0, 7, 0, 0, 0, 8, 0, 0, 0, 9, 0, 0, 0, 8, 0, 0, 0, 5, 0, 0, 0, 'h', 'e', 'l', 'l', 'o', 0, 0, 0 }, c.out.items);
    c.out.clearRetainingCapacity();
    c.setProperty(7, 8, 9, &.{ 1, 2 });
    try std.testing.expectEqual(32, c.out.items.len);
    try std.testing.expectEqual(8, c.out.items[2]);
    c.out.clearRetainingCapacity();
    c.message(1, 0, 2, 3, .{ 4, 5, 6, 7, 8 });
    try std.testing.expectEqual(44, c.out.items.len);
    try std.testing.expectEqual(11, c.out.items[2]);
    try std.testing.expectEqualSlices(u8, &.{ 33, 32, 0, 0, 2, 0, 0, 0, 3, 0, 0, 0 }, c.out.items[12..24]);
    try std.testing.expectEqual(@as(u32, 0xfffe_0003), two(3, -2));
}

test "answers find their questions, and refusals too" {
    var pair: [2]sys.fd_t = undefined;
    _ = try sys.check(linux.socketpair(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.NONBLOCK, 0, &pair));
    defer sys.close(pair[1]);
    var c: Connection(u8) = .init(std.testing.allocator, pair[0]);
    defer c.deinit();
    c.open = true;
    c.sent = (1 << 16) - 2;
    c.askExtension("A", 'a'); // 65535
    c.request(op.map_window, 0, &.{1}); // 0
    c.askExtension("B", 'b'); // 1
    c.askExtension("C", 'c'); // 2
    var bytes: [32 * 4 + 8]u8 = @splat(0);
    bytes[0] = 1;
    bytes[2] = 0xff;
    bytes[3] = 0xff;
    bytes[4] = 2; // Two more words.
    // Mapping failed: nobody asked about that. Then B has none, and C has one.
    bytes[40 + 1] = 3;
    bytes[72 + 1] = 3;
    bytes[72 + 2] = 1;
    bytes[104] = 1;
    bytes[104 + 2] = 2;
    try sys.writeAll(pair[1], &bytes);
    try std.testing.expect(c.fill());
    const first = c.next().?;
    try std.testing.expectEqual('a', first.answer.to);
    try std.testing.expectEqual(40, first.answer.bytes.all.len);
    try std.testing.expectEqual('b', c.next().?.refused);
    try std.testing.expectEqual('c', c.next().?.answer.to);
    try std.testing.expectEqual(null, c.next());
    try std.testing.expect(!c.ended);
}

test "a property is only as long as what came" {
    var bytes: [40]u8 = @splat(0);
    bytes[0] = 1;
    bytes[1] = 32;
    bytes[16] = 200;
    bytes[32] = 5;
    bytes[36] = 6;
    const q: Property = .of(.{ .all = &bytes });
    try std.testing.expectEqual(2, q.count());
    try std.testing.expect(q.has(6) and !q.has(7));
    try std.testing.expectEqual(null, q.word(2));
    try std.testing.expectEqualStrings("", q.text());
    bytes[1] = 7;
    try std.testing.expectEqual(0, Property.of(.{ .all = &bytes }).format);
}
