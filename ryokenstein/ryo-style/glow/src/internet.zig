//! The internet window: the connection, a test of its speed, DNS and Wi-Fi. What the kernel knows is in
//! net.zig; changing something is NetworkManager's work, asked through its own program, `nmcli`.
//! Without NetworkManager, DNS and Wi-Fi don't show.

const std = @import("std");
const zui = @import("zui");
const kit = @import("kit.zig");
const look = @import("look.zig");
const light = @import("light.zig");
const net_mod = @import("net.zig");
const fault = @import("fault.zig");
const Job = @import("job.zig").Job;
const App = @import("app.zig").App;
const Name = @import("app.zig").Name;
const Ui = zui.Ui;
const Rect = zui.draw.Rect;
const sys = zui.os.sys;
const put = kit.put;
const style = kit.style;
const ms = std.time.ns_per_ms;
const second = std.time.ns_per_s;

/// Who tells which name is which address. `own`: something else, that somebody set.
pub const Dns = enum {
    auto,
    cloudflare,
    google,
    quad9,
    own,

    fn servers(d: Dns) [2][*:0]const u8 {
        return switch (d) {
            .auto, .own => .{ "", "" },
            .cloudflare => .{ "1.1.1.1 1.0.0.1", "2606:4700:4700::1111 2606:4700:4700::1001" },
            .google => .{ "8.8.8.8 8.8.4.4", "2001:4860:4860::8888 2001:4860:4860::8844" },
            .quad9 => .{ "9.9.9.9 149.112.112.112", "2620:fe::fe 2620:fe::9" },
        };
    }
    /// Who is asked how quickly the internet answers.
    fn answers(d: Dns) [4]u8 {
        return switch (d) {
            .auto, .own, .cloudflare => .{ 1, 1, 1, 1 },
            .google => .{ 8, 8, 8, 8 },
            .quad9 => .{ 9, 9, 9, 9 },
        };
    }
};

pub const Spot = struct {
    name: Name,
    /// 1 to 4.
    bars: u8,
    /// Anybody can join.
    open: bool,
    on: bool,
    /// It has a password, and nobody ever told us which.
    asks: bool = false,
};

const Trial = struct {
    phase: enum { none, down, up, done, failed } = .none,
    began: u64 = 0,
    /// Where counting began, once it is up to speed.
    from: ?struct { at: u64, total: u64 } = null,
    result: [2]f64 = .{ 0, 0 },
    until: u64 = 0,

    fn runs(q: *const Trial) bool {
        return q.phase == .down or q.phase == .up;
    }
};
/// So long each way, and so much of it is only getting up to speed.
const trial_long = 5 * second;
const trial_warm = 1500 * ms;

pub const Internet = struct {
    net: net_mod.Net = .{},
    ping: net_mod.Ping = .{},
    /// Null: NetworkManager isn't there, or has no say in this connection.
    dns: ?Dns = null,
    /// Whether Wi-Fi is on. Null: this PC has none.
    radio: ?bool = null,
    spots: [24]Spot = undefined,
    count: usize = 0,
    joining: Name = .{},
    /// How the last try to join one ended, for whoever wants to know (settings/state.zig).
    joined: ?struct { name: Name, wrong: ?fault.Heard } = null,

    asks: struct { look: bool = false, scan: bool = false, dns: ?Dns = null, radio: ?bool = null, join: bool = false } = .{},
    doing: enum { look, dns, radio, join } = .look,
    job: Job = .{},
    look_at: u64 = 0,
    secret: [256]u8 = undefined,
    secret_len: usize = 0,

    trial: Trial = .{},
    trial_job: Job = .{},
    light: light.Painter = .{},
    copied: struct { router: bool = false, until: u64 = 0 } = .{},
    scroll: kit.Scroll = .{},
    slide: kit.Slide = .{},
    switched: zui.motion.Track = .{},

    pub fn deinit(s: *Internet, gpa: std.mem.Allocator) void {
        s.ping.close();
        s.job.deinit(gpa);
        s.trial_job.deinit(gpa);
        s.light.deinit(gpa);
        std.crypto.secureZero(u8, &s.secret);
    }

    pub fn opened(s: *Internet, live: bool) void {
        s.scroll = .{};
        s.slide = .{};
        s.trial = .{};
        s.copied = .{};
        s.joined = null;
        s.asks.look = true;
        s.asks.scan = false;
        if (live) s.ping.open((s.dns orelse Dns.auto).answers());
    }
    /// Nobody looks any more: no questions, and no test.
    pub fn closed(s: *Internet) void {
        s.net.shows = 0;
        s.ping.close();
        s.trial_job.stop();
        s.trial = .{};
        s.asks.look = false;
    }

    pub fn setDns(s: *Internet, d: Dns) void {
        s.dns = d;
        s.asks.dns = d;
    }
    pub fn setRadio(s: *Internet, on: bool) void {
        s.radio = on;
        s.asks.radio = on;
        s.count = 0;
    }
    /// First without a password: it may be known, or none is needed.
    pub fn join(s: *Internet, name: []const u8, secret: []const u8) void {
        s.joining = .of(name);
        s.joined = null;
        s.secret_len = @min(secret.len, s.secret.len);
        @memcpy(s.secret[0..s.secret_len], secret[0..s.secret_len]);
        s.asks.join = true;
    }

    /// Not after all.
    pub fn drop(s: *Internet) void {
        s.asks.join = false;
        s.joining = .{};
        std.crypto.secureZero(u8, &s.secret);
        if (s.doing == .join) s.job.stop();
    }

    /// Something about the connection changed.
    pub fn changed(s: *Internet, open: bool) bool {
        if (!s.net.look()) return false;
        if (open) s.asks.look = true;
        return true;
    }

    // ── what others do for us ────────────────────────────────────────────────────────────────

    /// Lets the next thing begin, and takes what the last one said.
    pub fn step(s: *Internet, app: *App, now: u64, open: bool) void {
        if (s.job.step(app.gpa)) |good| {
            s.ended(app, good, now, open);
            app.stir();
        }
        if (open and s.radio == true and !s.asks.look and s.look_at != 0 and now >= s.look_at) {
            s.asks.look = true;
            s.asks.scan = true;
        }
        if (!s.job.runs()) s.next(app, now, open);
        s.try_(app, now);
    }

    fn next(s: *Internet, app: *App, now: u64, open: bool) void {
        const a = &s.asks;
        const link = sys.Path.from(s.net.link.name.slice()) catch return;
        if (a.radio) |on| {
            a.radio = null;
            _ = s.begin(app, .radio, &.{ "nmcli", "radio", "wifi", if (on) "on" else "off" }, "");
        } else if (a.dns) |d| {
            a.dns = null;
            const to = d.servers();
            _ = s.begin(app, .dns, &.{ "sh", "-c", set_dns, "sh", link.z(), to[0], to[1] }, "");
        } else if (a.join) {
            a.join = false;
            const name = sys.Path.from(s.joining.slice()) catch return;
            defer std.crypto.secureZero(u8, &s.secret);
            // A password never goes where other programs could read it.
            s.secret[@min(s.secret_len, s.secret.len - 1)] = '\n';
            const with = s.secret_len > 0;
            const begun = s.begin(app, .join, &.{ "sh", "-c", join_one, "sh", name.z(), if (with) "--ask" else "--terse" }, if (with) s.secret[0..@min(s.secret_len + 1, s.secret.len)] else "");
            // Nobody waits for one that never began.
            if (!begun and app.live) {
                s.ended(app, false, now, open);
                app.stir();
            }
        } else if (a.look) {
            a.look = false;
            _ = s.begin(app, .look, &.{ "sh", "-c", look_at_all, "sh", link.z(), if (a.scan) "auto" else "no" }, "");
        }
    }
    fn begin(s: *Internet, app: *App, what: @FieldType(Internet, "doing"), argv: []const [*:0]const u8, input: []const u8) bool {
        s.doing = what;
        return app.live and s.job.start(app.env, argv, input);
    }

    fn ended(s: *Internet, app: *App, good: bool, now: u64, open: bool) void {
        switch (s.doing) {
            .look => {
                if (good) s.heard(s.job.said.items) else {
                    s.dns = null;
                    s.radio = null;
                }
                // What is known at once first; then what a look around finds, now and then.
                s.look_at = if (s.asks.scan) now + 12 * second else now;
                return;
            },
            .join => {
                const name = s.joining;
                s.joining = .{};
                const wrong: ?fault.Heard = if (good) null else fault.network(s.job.said.items);
                s.joined = .{ .name = name, .wrong = wrong };
                app.joined(name.slice(), wrong);
            },
            .dns => if (open) s.ping.open((s.dns orelse Dns.auto).answers()),
            .radio => {},
        }
        s.asks.look = open;
    }

    /// The parts of what `look_at_all` prints.
    pub fn heard(s: *Internet, said: []const u8) void {
        var parts = std.mem.splitSequence(u8, said, "\n=\n");
        const dns = parts.next() orelse "";
        const radio = parts.next() orelse "";
        const spots = parts.next() orelse "";
        // What was asked for since is more right.
        if (s.asks.dns == null) s.dns = if (std.mem.find(u8, dns, "ipv4.") == null) null else dnsOf(dns);
        if (s.asks.radio == null) s.radio = radioOf(radio);
        s.count = 0;
        if (s.radio != true) return;
        var lines = std.mem.splitScalar(u8, spots, '\n');
        while (lines.next()) |words| s.spot(words);
        // Which are known. If that couldn't be found out, none is taken for new.
        const saved = parts.next() orelse "";
        const all = std.mem.eql(u8, std.mem.trim(u8, parts.next() orelse "", "\n"), "all");
        for (s.spots[0..s.count]) |*o| o.asks = o.asks and all and !known(saved, o.name.slice());
        // The one in use first, then the strongest.
        std.mem.sort(Spot, s.spots[0..s.count], {}, struct {
            fn less(_: void, a: Spot, b: Spot) bool {
                if (a.on != b.on) return a.on;
                return if (a.bars != b.bars) a.bars > b.bars else std.mem.lessThan(u8, a.name.slice(), b.name.slice());
            }
        }.less);
    }

    fn known(saved: []const u8, name: []const u8) bool {
        var lines = std.mem.splitScalar(u8, saved, '\n');
        while (lines.next()) |words| {
            var it: Fields = .{ .rest = words };
            if (std.mem.eql(u8, (it.next() orelse continue).slice(), name)) return true;
        }
        return false;
    }

    fn spot(s: *Internet, words: []const u8) void {
        var it: Fields = .{ .rest = words };
        const on = std.mem.eql(u8, (it.next() orelse return).slice(), "*");
        const strength = std.fmt.parseInt(u32, (it.next() orelse return).slice(), 10) catch return;
        const lock = it.next() orelse return;
        const name = it.next() orelse return;
        if (name.len == 0) return;
        const bars: u8 = @intCast(std.math.clamp((strength + 24) / 25, 1, 4));
        const open = lock.len == 0 or std.mem.eql(u8, lock.slice(), "--");
        // Several boxes with one name are one network.
        for (s.spots[0..s.count]) |*o| if (std.mem.eql(u8, o.name.slice(), name.slice())) {
            o.on = o.on or on;
            o.asks = o.asks and !on;
            o.bars = @max(o.bars, bars);
            return;
        };
        if (s.count == s.spots.len) return;
        s.spots[s.count] = .{ .name = name, .bars = bars, .open = open, .on = on, .asks = !open and !on and std.mem.find(u8, lock.slice(), "802.1X") == null };
        s.count += 1;
    }

    // ── the test ─────────────────────────────────────────────────────────────────────────────

    fn try_(s: *Internet, app: *App, now: u64) void {
        const q = &s.trial;
        if (q.phase == .done and now >= q.until) {
            q.phase = .none;
            app.stir();
        }
        if (!q.runs()) return;
        s.net.count(now);
        app.stir();
        const way: usize = if (q.phase == .down) 0 else 1;
        if (q.from == null and now -| q.began >= trial_warm) q.from = .{ .at = now, .total = s.net.total[way] };
        if (s.trial_job.step(app.gpa) == null and s.trial_job.runs()) {
            if (now -| q.began < trial_long) return;
            s.trial_job.stop();
        }
        s.trial_job.said.clearRetainingCapacity();
        const from = q.from orelse {
            s.net.shows = 0;
            q.phase = .failed;
            return;
        };
        q.result[way] = @as(f64, @floatFromInt(s.net.total[way] -| from.total)) * second / @as(f64, @floatFromInt(@max(1, now -| from.at)));
        s.net.shows = 0;
        if (q.result[way] < 5000) {
            q.phase = .failed;
        } else if (way == 0) {
            s.tryWay(app, .up, now);
        } else {
            q.phase = .done;
            q.until = now + 6 * second;
        }
    }
    fn tryWay(s: *Internet, app: *App, phase: @FieldType(Trial, "phase"), now: u64) void {
        s.trial.phase = phase;
        s.trial.began = now;
        s.trial.from = null;
        s.net.shows = if (phase == .down) 0 else 1;
        if (!app.live) return;
        const down = phase == .down;
        var argv: [64][*:0]const u8 = undefined;
        var n: usize = 0;
        const start = [_][*:0]const u8{ "curl", "-s", "--max-time", "9", "--parallel", "--parallel-immediate", "--parallel-max", "6" };
        const load = [_][*:0]const u8{ "-o", "/dev/null", "https://speed.cloudflare.com/__down?bytes=90000000" };
        const send = [_][*:0]const u8{ "-o", "/dev/null", "-X", "POST", "-T", "/dev/zero", "https://speed.cloudflare.com/__up" };
        for (start) |w| {
            argv[n] = w;
            n += 1;
        }
        // Six at a time, and enough of them for all the seconds.
        for (0..if (down) @as(usize, 14) else 6) |_| for (if (down) @as([]const [*:0]const u8, &load) else &send) |w| {
            argv[n] = w;
            n += 1;
        };
        if (!s.trial_job.start(app.env, argv[0..n], "")) s.trial.phase = .failed;
    }
    pub fn begins(s: *Internet, app: *App) void {
        if (s.trial.runs() or s.net.link.way == .none) return;
        s.trial = .{};
        // The line gets full on purpose: what is late now says nothing.
        s.ping.forgive();
        if (app.live) s.net.count(app.time);
        s.tryWay(app, .down, app.time);
    }

    pub fn testing(s: *const Internet) bool {
        return s.trial.runs();
    }
    /// When something here is due.
    pub fn deadline(s: *const Internet, now: u64, open: bool) ?u64 {
        if (!open) return null;
        var at: u64 = std.math.maxInt(u64);
        if (s.trial.runs()) at = now + 110 * ms;
        if (s.trial.phase == .done) at = @min(at, s.trial.until);
        if (s.copied.until > now) at = @min(at, s.copied.until);
        if (s.radio == true and !s.job.runs() and s.look_at != 0) at = @min(at, @max(now, s.look_at));
        return if (at == std.math.maxInt(u64)) null else at;
    }
};

/// $1: the link. The parts are divided by a line with "=". $2: whether to look around for networks.
const look_at_all: [*:0]const u8 =
    \\export LC_ALL=C.UTF-8
    \\nmcli -t -f WIFI-HW,WIFI radio >/dev/null || exit 1
    \\id=; [ -n "$1" ] && id=$(nmcli -g GENERAL.CON-UUID device show "$1")
    \\[ -n "$id" ] && nmcli -t -f ipv4.dns,ipv4.ignore-auto-dns connection show uuid "$id"
    \\printf '\n=\n'
    \\nmcli -t -f WIFI-HW,WIFI radio
    \\printf '\n=\n'
    \\nmcli -t -f IN-USE,SIGNAL,SECURITY,SSID device wifi list --rescan "$2"
    \\printf '\n=\n'
    \\all=$(nmcli -t -f UUID,TYPE connection show) || exit 0
    \\set --; for id in $(printf '%s\n' "$all" | sed -n 's/:802-11-wireless$//p'); do set -- "$@" uuid "$id"; done
    \\[ $# -eq 0 ] || nmcli -g 802-11-wireless.ssid connection show "$@" || exit 0
    \\printf '\n=\nall\n'
    \\exit 0
;
/// $1: the link. $2, $3: the servers, short and long addresses; empty: whatever the network says.
const set_dns: [*:0]const u8 =
    \\export LC_ALL=C.UTF-8
    \\id=$(nmcli -g GENERAL.CON-UUID device show "$1")
    \\[ -n "$id" ] || exit 1
    \\own=no; [ -n "$2" ] && own=yes
    \\nmcli connection modify uuid "$id" ipv4.dns "$2" ipv4.ignore-auto-dns $own || exit 1
    \\nmcli connection modify uuid "$id" ipv6.dns "$3" ipv6.ignore-auto-dns $own
    \\nmcli device reapply "$1" || nmcli connection up uuid "$id"
;

/// $1: the network. $2: whether it is told a password. Why it didn't work is said as an error.
const join_one: [*:0]const u8 = "export LC_ALL=C.UTF-8; exec nmcli --wait 25 \"$2\" device wifi connect \"$1\" 2>&1";

/// One line of `nmcli -t`: divided by ":", with "\" before one that is meant.
const Fields = struct {
    rest: ?[]const u8,

    fn next(f: *Fields) ?Name {
        const s = f.rest orelse return null;
        var out: Name = .{};
        var i: usize = 0;
        while (i < s.len and s[i] != ':') : (i += 1) {
            if (s[i] == '\\' and i + 1 < s.len) i += 1;
            if (out.len < out.buf.len) {
                out.buf[out.len] = s[i];
                out.len += 1;
            }
        }
        f.rest = if (i < s.len) s[i + 1 ..] else null;
        return out;
    }
};

fn dnsOf(said: []const u8) Dns {
    var servers: []const u8 = "";
    var lines = std.mem.splitScalar(u8, said, '\n');
    while (lines.next()) |l| {
        if (std.mem.startsWith(u8, l, "ipv4.dns:")) servers = l["ipv4.dns:".len..];
    }
    servers = std.mem.trim(u8, servers, " ");
    if (servers.len == 0) return .auto;
    for ([_]Dns{ .cloudflare, .google, .quad9 }) |d| {
        const first = std.mem.span(d.servers()[0]);
        if (std.mem.startsWith(u8, servers, first[0..std.mem.findScalar(u8, first, ' ').?])) return d;
    }
    return .own;
}
fn radioOf(said: []const u8) ?bool {
    var it: Fields = .{ .rest = std.mem.trim(u8, said, "\n") };
    const there = it.next() orelse return null;
    if (!std.mem.eql(u8, there.slice(), "enabled")) return null;
    return std.mem.eql(u8, (it.next() orelse return null).slice(), "enabled");
}

// ── what opens ───────────────────────────────────────────────────────────────────────────────

const wide = 412;
const head = 62;
const shine = 76;
const facts = 6 + 5 * 30 + 8;
const line = 44;
const row = 38;

fn whole(s: *const Internet) f32 {
    var h: f32 = head + 4;
    if (s.net.link.way != .none) h += shine + facts + if (s.dns != null) @as(f32, line) else 0;
    if (s.radio) |on| {
        h += line;
        if (on) h += @as(f32, @floatFromInt(@max(1, s.count))) * row;
    }
    return h;
}
pub fn sizeOf(app: *App) [2]f32 {
    return .{ wide, @min(whole(&app.internet), app.screen[1] - app.high() - 2 * look.gap) };
}

pub fn view(ui: *Ui, app: *App, r: Rect) void {
    const s = &app.internet;
    const p = &app.pal;
    const l = &s.net.link;
    var b: [80]u8 = undefined;
    kit.element(ui, "head");
    kit.sign(ui, app, sign(s), r.x + 16 + 11, r.y + head / 2, p.ink);
    const title: []const u8 = switch (l.way) {
        .none => "Not connected",
        .wired => "Wired",
        .wifi => for (s.spots[0..s.count]) |*o| {
            if (o.on) break o.name.slice();
        } else "Wi-Fi",
        .other => "VPN",
    };
    const x = r.x + 50;
    // The gear lies at the very right (view.zig).
    const right = r.right() - @as(f32, if (app.settings_at != null) 46 else 16);
    const room = right - 96 - 12 - x;
    const w = put(ui, style(.bold, 15), title, x, r.y + 21, .left, room, p.ink);
    if (l.speed > 0) _ = put(ui, style(.text, 15), speedWords(&b, l.speed), x + w, r.y + 21, .left, null, p.sub);
    _ = put(ui, style(.text, 13.5), if (l.way == .none) (if (s.radio != null) "Choose a Wi-Fi network, or plug in a cable" else "Is the cable plugged in?") else if (s.trial.phase == .failed) "The test didn't work" else forWords(&b, app.time, l.since), x, r.y + 42, .left, if (l.way == .none) null else room, p.sub);
    if (l.way != .none) {
        const words = switch (s.trial.phase) {
            .none => "Test speed",
            .down, .up => "Testing",
            .done, .failed => "Test again",
        };
        const face = style(.medium, 13.5);
        const full = kit.wide(ui, face, words) + 22;
        const q: Rect = .{ .x = right - full, .y = r.y + head / 2 - 15, .w = full, .h = 30 };
        const h = kit.press(ui, "test", q);
        kit.element(ui, "test");
        kit.plate(ui, q, if (h.over and !s.trial.runs()) p.track else p.on);
        _ = put(ui, face, words, q.x + full / 2, r.y + head / 2, .middle, null, if (s.trial.runs()) p.sub else p.ink);
        if (h.hit) {
            s.begins(app);
            app.stir();
        }
    }

    const area: Rect = .{ .x = r.x, .y = r.y + head, .w = r.w, .h = r.h - head };
    var y = area.y - s.scroll.begin(ui, app, area, whole(s) - head);
    defer s.scroll.end(ui, app);
    if (l.way != .none) {
        shining(ui, app, .{ .x = r.x, .y = y, .w = r.w, .h = shine });
        y += shine + 6;
        const rates = if (s.trial.phase == .done) s.trial.result else s.net.rate;
        const lost = s.ping.lost(app.time);
        const answer = s.ping.answer();
        const n = &s.net;
        const pairs = [_]struct { []const u8, []const u8 }{
            .{ "Receiving", rateWords(b[0..16], rates[0]) },
            .{ "Sending", rateWords(b[16..32], rates[1]) },
            .{ "Answer time", if (answer) |a| std.fmt.bufPrint(b[32..48], "{d:.0} ms", .{@max(1, a)}) catch "" else dash },
            .{ "Lost", if (lost) |f| std.fmt.bufPrint(b[48..56], "{d:.0}%", .{f * 100}) catch "" else dash },
            .{ "Received", sizeWords(b[56..68], n.total[0]) },
            .{ "Sent", sizeWords(b[68..80], n.total[1]) },
        };
        kit.element(ui, "facts");
        const half = (r.w - 8) / 2;
        for (pairs, 0..) |one, i| {
            const at = r.x + 4 + half * @as(f32, @floatFromInt(i % 2));
            const mid = y + 30 * @as(f32, @floatFromInt(i / 2)) + 15;
            _ = put(ui, style(.text, 13.5), one[0], at + 12, mid, .left, null, p.sub);
            _ = put(ui, style(.medium, 13.5), one[1], at + half - 12, mid, .right, null, p.ink);
        }
        y += 90;
        for ([_]*const Name{ &l.here, &l.router }, [_][]const u8{ "This computer", "Router" }, 0..) |v, words, i| {
            const q: Rect = .{ .x = r.x + 4, .y = y, .w = r.w - 8, .h = 30 };
            const h = kit.row(ui, app, "address", i, q);
            const told = s.copied.until > app.time and s.copied.router == (i == 1);
            _ = put(ui, style(.text, 13.5), words, q.x + 12, y + 15, .left, null, p.sub);
            _ = put(ui, style(.medium, 13.5), if (told) "Copied" else if (v.len > 0) v.slice() else dash, q.right() - 12, y + 15, .right, q.w - 100, p.ink);
            if (h.hit and v.len > 0) {
                app.copy = v.*;
                s.copied = .{ .router = i == 1, .until = app.time + 900 * ms };
                app.stir();
            }
            y += 30;
        }
        y += 8;
        if (s.dns) |d| {
            kit.element(ui, "dns");
            kit.level(ui, r.x, y, r.w, p.hair);
            _ = put(ui, style(.text, 14), "DNS", r.x + 16, y + line / 2, .left, null, p.txt);
            const names = [_][]const u8{ "Automatic", "Cloudflare", "Google", "Quad9", "Own" };
            const new = kit.segmented(ui, app, "servers", r.right() - 16, y + line / 2, names[0..if (d == .own) 5 else 4], 9, @backingInt(d), &s.slide);
            if (new) |i| {
                s.slide.ready = d != .own;
                s.setDns(@fromBackingInt(@as(u3, @intCast(i))));
                app.stir();
            }
            y += line;
        }
    }
    const on = s.radio orelse return;
    kit.element(ui, "radio");
    kit.level(ui, r.x, y, r.w, p.hair);
    _ = put(ui, style(.text, 14), "Wi-Fi", r.x + 16, y + line / 2, .left, null, p.txt);
    if (kit.toggle(ui, app, "wifi", r.right() - 16 - 36, y + line / 2, &s.switched, on)) {
        s.setRadio(!on);
        return app.stir();
    }
    y += line;
    if (!on) return;
    if (s.count == 0) {
        kit.element(ui, "looking");
        _ = put(ui, style(.text, 14), "Looking for networks", r.x + 16, y + 18, .left, null, p.sub);
    }
    for (s.spots[0..s.count]) |*o| {
        const q: Rect = .{ .x = r.x + 4, .y = y, .w = r.w - 8, .h = 36 };
        const h = kit.row(ui, app, "spot", kit.hash(o.name.slice()), q);
        const mid = y + 18;
        const joining = std.mem.eql(u8, o.name.slice(), s.joining.slice());
        for (0..4) |i| {
            const high = ([_]f32{ 5, 7, 9, 12 })[i];
            kit.box(ui, .{ .x = q.right() - 12 - 18 + 5 * @as(f32, @floatFromInt(i)), .y = mid + 6 - high, .w = 3, .h = high }, .{ .radius = 1, .fill = if (i < o.bars) p.txt else p.track });
        }
        const wrong: ?fault.Heard = if (s.joined) |*j| (if (std.mem.eql(u8, o.name.slice(), j.name.slice())) j.wrong else null) else null;
        const says = if (joining) (if (h.over) "Stop" else "Connecting") else if (wrong) |why| fault.short(why) else if (o.on) "Connected" else if (o.open) "No password" else "";
        const took = put(ui, style(.text, 13.5), says, q.right() - 12 - 18 - 11, mid, .right, null, p.sub);
        if (o.on) kit.chosen(ui, app, q);
        _ = put(ui, style(.text, 14), o.name.slice(), q.x + 12, mid, .left, q.w - 24 - 18 - 11 - took - 11, if (o.on or h.over) p.ink else p.txt);
        if (h.hit and !o.on) {
            const name = o.name;
            const ask = o.asks;
            // A try that lasts is stopped by a click, or by one on another network.
            if (s.joining.len > 0) s.drop();
            app.stir();
            if (joining) s.asks.look = true else if (ask) return app.askNetwork(name.slice()) else s.join(name.slice(), "");
        }
        y += row;
    }
}

const dash = "\u{2013}";

pub fn sign(s: *const Internet) kit.Sign {
    return switch (s.net.link.way) {
        .none => .net_off,
        .wifi => .wifi,
        .wired, .other => .net,
    };
}

fn shining(ui: *Ui, app: *App, r: Rect) void {
    const n = &app.internet.net;
    // A little is a little: below 2 MB/s it doesn't fill the picture.
    const top = @max(2e6, std.mem.max(f32, &n.history)) / 0.92;
    var all: [net_mod.steps]f32 = undefined;
    for (&all, n.history) |*a, v| a.* = @max(0.04, v / top);
    light.draw(ui, app, &app.internet.light, "light", r, &all, .{ .base = 12, .top = 10, .side = 16 });
}

/// " 2.5 Gbit/s", to stand behind a name.
fn speedWords(b: []u8, m: u32) []const u8 {
    return (if (m >= 1000) std.fmt.bufPrint(b, " {d} Gbit/s", .{@as(f32, @floatFromInt(m / 100)) / 10}) else std.fmt.bufPrint(b, " {d} Mbit/s", .{m})) catch "";
}
fn rateWords(b: []u8, v: f64) []const u8 {
    return (if (v >= 1e9) std.fmt.bufPrint(b, "{d:.1} GB/s", .{v / 1e9}) else if (v >= 99.95e6) std.fmt.bufPrint(b, "{d:.0} MB/s", .{v / 1e6}) else if (v >= 999.5e3) std.fmt.bufPrint(b, "{d:.1} MB/s", .{v / 1e6}) else std.fmt.bufPrint(b, "{d:.0} KB/s", .{v / 1e3})) catch "";
}
fn sizeWords(b: []u8, n: u64) []const u8 {
    const v: f64 = @floatFromInt(n);
    return (if (v >= 1e12) std.fmt.bufPrint(b, "{d:.1} TB", .{v / 1e12}) else if (v >= 1e9) std.fmt.bufPrint(b, "{d:.1} GB", .{v / 1e9}) else std.fmt.bufPrint(b, "{d:.0} MB", .{v / 1e6})) catch "";
}
fn forWords(b: []u8, now: u64, since: ?u64) []const u8 {
    const minutes = (now -| (since orelse return "Connected")) / (60 * second);
    const h = minutes / 60;
    return (if (minutes == 0) "Connected just now" else if (h == 0) std.fmt.bufPrint(b, "Connected for {d} min", .{minutes}) else if (h < 24) std.fmt.bufPrint(b, "Connected for {d} h {d} min", .{ h, minutes % 60 }) else std.fmt.bufPrint(b, "Connected for {d} {s} {d} h", .{ h / 24, if (h < 48) "day" else "days", h % 24 })) catch "";
}

const t = std.testing;

test "in people's words" {
    var b: [80]u8 = undefined;
    try t.expectEqualStrings(" 2.5 Gbit/s", speedWords(&b, 2500));
    try t.expectEqualStrings(" 1 Gbit/s", speedWords(&b, 1000));
    try t.expectEqualStrings(" 100 Mbit/s", speedWords(&b, 100));
    try t.expectEqualStrings("0 KB/s", rateWords(&b, 0));
    try t.expectEqualStrings("999 KB/s", rateWords(&b, 999e3));
    try t.expectEqualStrings("1.0 MB/s", rateWords(&b, 999.9e3));
    try t.expectEqualStrings("112 MB/s", rateWords(&b, 112e6));
    try t.expectEqualStrings("8.4 GB", sizeWords(&b, 8_400_000_000));
    try t.expectEqualStrings("Connected for 3 h 12 min", forWords(&b, 193 * 60 * second, 60 * second));
    try t.expectEqualStrings("Connected for 1 day 1 h", forWords(&b, 25 * 3600 * second, 0));
    try t.expectEqualStrings("Connected just now", forWords(&b, 5, 90));
}

test "what nmcli says" {
    var s: Internet = .{};
    s.heard("ipv4.dns:\nipv4.ignore-auto-dns:no\n\n=\nmissing:enabled\n\n=\n");
    try t.expect(s.dns == .auto and s.radio == null and s.count == 0);
    s.heard("ipv4.dns:1.1.1.1,1.0.0.1\nipv4.ignore-auto-dns:yes\n\n=\nenabled:enabled\n\n=\n" ++
        \\ :40:WPA2:Cafe\: \\o/
        \\ :55::Open one
        \\*:71:WPA2 WPA3:Maple
        \\ :99:WPA2:Maple
        \\ :12:WPA2:
        \\ :x:WPA2:broken
        \\junk
    );
    try t.expect(s.dns == .cloudflare and s.radio == true);
    try t.expectEqual(3, s.count);
    try t.expectEqualStrings("Maple", s.spots[0].name.slice());
    try t.expect(s.spots[0].on and s.spots[0].bars == 4 and !s.spots[0].open);
    try t.expect(s.spots[1].open and s.spots[1].bars == 3);
    try t.expectEqualStrings("Cafe: \\o/", s.spots[2].name.slice());
    // Only one that has a password nobody told us is asked about at once; none if that isn't known.
    const list = "x\n=\nenabled:enabled\n\n=\n :90:WPA2:New\n :80:WPA2:A\\:b\n :70::Cafe\n :60:WPA2 802.1X:Office\n*:50:WPA2:Mine\n\n=\n";
    for ([_]struct { []const u8, []const u8 }{ .{ "", "" }, .{ "A\\:b\n", "" }, .{ "A\\:b\n\n=\nall\n", "New" } }) |c| {
        var b: [400]u8 = undefined;
        s.heard(try std.fmt.bufPrint(&b, "{s}{s}", .{ list, c[0] }));
        try t.expectEqual(5, s.count);
        for (s.spots[0..s.count]) |*o| try t.expectEqual(std.mem.eql(u8, o.name.slice(), c[1]), o.asks);
    }
    s.heard("ipv4.dns:192.168.1.5\n\n=\nenabled:disabled\n\n=\n");
    try t.expect(s.dns == .own and s.radio == false and s.count == 0);
    s.heard("");
    try t.expect(s.dns == null and s.radio == null);
}
