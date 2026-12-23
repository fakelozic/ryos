//! The file with all names, `~/.cache/scout/names`.
//!
//!   header   64 bytes: magic, folders, bytes of names, length of the root's path, and a number
//!            for the places that were left out
//!   root     the path everything is below, without a "/" at its end, filled up to 8 bytes
//!   folders  16 bytes each, by depth, then by flags, then as the folders they are in
//!   names    for each folder in turn what is in it: one byte that says what it is, then its name
//!   gap      128 zero bytes, so that a search may read a little too far
//!   stamps   8 bytes for each folder: what tells whether it changed since. 0 when that isn't sure
//!   sum      8 bytes over all before it
//!
//! The byte before a name is "/" for a folder and 0 for anything else. Neither can be part of a
//! name, so the names need no lengths, and a search finds where one starts.
//!
//! What is good for the same search is together: a search starts with the best places, and most of
//! the time it can leave the last ones out.

const std = @import("std");
const sys = @import("os").sys;
const linux = std.os.linux;

pub const magic = "SCOUT03\n";
pub const header = 64;
pub const folder_size = 16;
pub const pad = 128;

pub const Flags = packed struct(u8) {
    /// Below a folder that holds a project (it has a ".git").
    in_project: bool = false,
    /// Made by a program or copied in from elsewhere: "build", "vendor" and such.
    low: bool = false,
    /// Below `~/.config`.
    settings: bool = false,
    /// It holds the ".git" itself.
    project: bool = false,
    _: u4 = 0,

    /// Those that count in a search.
    pub inline fn place(f: Flags) u3 {
        return @truncate(@as(u8, @bitCast(f)));
    }
};

pub const Folder = struct {
    /// Where its entries start, counted from the first name.
    start: usize,
    parent: usize,
    /// Where its own name starts, in its parent's entries.
    name: usize,
    name_len: usize,
    depth: u8,
    flags: Flags,
};

pub fn padded(n: usize) usize {
    return std.mem.alignForward(usize, n, 8);
}

/// Where the parts of the file are. All checked by `of`, so later reads stay inside.
pub const Layout = struct {
    b: []const u8,
    root_len: usize,
    folders: usize,
    folders_at: usize,
    names_at: usize,
    names_len: usize,
    left_out: u64,

    pub fn of(b: []const u8) ?Layout {
        if (b.len < header + pad or !std.mem.startsWith(u8, b, magic)) return null;
        const folders, const names_len, const root_len = .{ int(u64, b, 8), int(u64, b, 16), int(u64, b, 24) };
        const most = std.math.maxInt(u32);
        if (folders == 0 or folders > most or names_len > most or root_len > 4096) return null;
        const folders_at = header + padded(root_len);
        const names_at = folders_at + folders * folder_size;
        if (names_at + names_len + pad + (folders + 1) * 8 != b.len) return null;
        // A search goes back to the byte before a name, and on to the one behind it.
        if (names_len > 0 and b[names_at] != 0 and b[names_at] != '/') return null;
        if (!std.mem.allEqual(u8, b[names_at + names_len ..][0..pad], 0)) return null;
        const l: Layout = .{ .b = b, .root_len = root_len, .folders = folders, .folders_at = folders_at, .names_at = names_at, .names_len = names_len, .left_out = int(u64, b, 32) };
        var before: usize = 0;
        for (0..folders) |i| {
            const f = l.folder(i);
            if (f.start < before or f.start > names_len) return null;
            if (i > 0 and (f.parent >= i or f.name + f.name_len > names_len)) return null;
            before = f.start;
        }
        return l;
    }

    pub inline fn folder(l: *const Layout, i: usize) Folder {
        const r = l.b[l.folders_at + i * folder_size ..][0..folder_size];
        return .{ .start = int(u32, r, 0), .parent = int(u32, r, 4), .name = int(u32, r, 8), .name_len = r[12], .depth = r[13], .flags = @bitCast(r[14]) };
    }

    /// Which folder the entry at `at` is in.
    pub fn folderOf(l: *const Layout, at: usize) usize {
        var from: usize = 0;
        var to = l.folders;
        while (to - from > 1) {
            const mid = (from + to) / 2;
            if (int(u32, l.b, l.folders_at + mid * folder_size) <= at) from = mid else to = mid;
        }
        return from;
    }

    pub fn stamp(l: *const Layout, i: usize) u64 {
        return int(u64, l.b, l.names_at + l.names_len + pad + i * 8);
    }

    /// Whether the file is as it was written.
    pub fn whole(l: *const Layout) bool {
        var s: Sum = .{};
        s.add(l.b[0 .. l.b.len - 8]);
        return s.done() == int(u64, l.b, l.b.len - 8);
    }

    /// Where the entries of folder `i` end.
    pub inline fn end(l: *const Layout, i: usize) usize {
        return if (i + 1 < l.folders) int(u32, l.b, l.folders_at + (i + 1) * folder_size) else l.names_len;
    }

    pub fn nameOf(l: *const Layout, f: Folder) []const u8 {
        return l.b[l.names_at + f.name ..][0..f.name_len];
    }

    /// The entry whose first byte is at `at`, counted from the first name: its name.
    pub fn nameAt(l: *const Layout, at: usize) []const u8 {
        const from = l.names_at + at + 1;
        const to = l.names_at + l.names_len;
        return l.b[from .. std.mem.findAnyPos(u8, l.b[0..to], from, "\x00/") orelse to];
    }

    /// The full path of `name` in folder `i`.
    pub fn path(l: *const Layout, a: std.mem.Allocator, i: usize, name: []const u8) ![:0]const u8 {
        var len = l.root_len + 1 + name.len;
        var at = i;
        while (at != 0) {
            const f = l.folder(at);
            len += 1 + f.name_len;
            at = f.parent;
        }
        const out = try a.allocSentinel(u8, len, 0);
        @memcpy(out[0..l.root_len], l.b[header..][0..l.root_len]);
        var last = name;
        at = i;
        while (true) {
            len -= last.len;
            @memcpy(out[len..][0..last.len], last);
            len -= 1;
            out[len] = '/';
            if (at == 0) return out;
            const f = l.folder(at);
            last = l.nameOf(f);
            at = f.parent;
        }
    }
};

/// A number over many bytes that is another one when any of them changes. All pieces but the last
/// have to be a multiple of 32 bytes long.
pub const Sum = struct {
    lanes: [4]u64 = .{ 1, 2, 3, 4 },
    len: u64 = 0,

    const by = 0x9e3779b97f4a7c15;

    pub fn add(s: *Sum, b: []const u8) void {
        var h = s.lanes;
        const blocks = b.len / 32;
        for (0..blocks) |i| {
            const r = b[i * 32 ..][0..32];
            inline for (0..4) |k| h[k] = (h[k] ^ int(u64, r, k * 8)) *% by;
        }
        const rest = b[blocks * 32 ..];
        if (rest.len > 0) {
            var last: [32]u8 = @splat(0);
            @memcpy(last[0..rest.len], rest);
            inline for (0..4) |k| h[k] = (h[k] ^ int(u64, &last, k * 8)) *% by;
        }
        s.lanes = h;
        s.len += b.len;
    }
    pub fn done(s: *const Sum) u64 {
        var x = s.len;
        for (s.lanes) |h| x = (x ^ h ^ (h >> 32)) *% by;
        return x ^ (x >> 32);
    }
};

inline fn int(comptime T: type, b: []const u8, at: usize) T {
    return std.mem.readInt(T, b[at..][0..@sizeOf(T)], .little);
}

/// The file, or nothing when it can't be read.
pub fn mapped(path: [*:0]const u8) []align(std.heap.page_size_min) const u8 {
    const fd = sys.open(path, .{ .ACCMODE = .RDONLY }, 0) catch return &.{};
    defer sys.close(fd);
    const size = (sys.fstat(fd) catch return &.{}).size;
    if (size == 0) return &.{};
    const at = sys.check(linux.mmap(null, size, .{ .READ = true }, .{ .TYPE = .PRIVATE }, fd, 0)) catch return &.{};
    return @as([*]align(std.heap.page_size_min) const u8, @ptrFromInt(at))[0..size];
}
