//! A made-up computer: the small files that Linux would show of it, for tests and pictures.

const std = @import("std");
const zui = @import("zui");
const sys = zui.os.sys;
const linux = std.os.linux;
const files = zui.os.private_file;

const File = struct { []const u8, []const u8 };
const Link = struct { []const u8, []const u8 };

const cpu = "sys/devices/system/cpu/";
const text = [_]File{
    .{ "etc/os-release", "NAME=RyOS\nPRETTY_NAME=\"RyOS 0.1.5\"\nID=ryos\nBUILD_ID=abc1234-def5678\n" },
    .{ "proc/uptime", "11000.25 60000.00\n" },
    .{ "proc/sys/kernel/osrelease", "7.3.11-arch1-1\n" },
    .{ "var/log/pacman.log", "[2026-12-27T10:11:12+0000] [PACMAN] Running\n" },
    .{ "sys/class/dmi/id/sys_vendor", "Example Computers\n" },
    .{ "sys/class/dmi/id/product_name", "To be filled by O.E.M.\n" },
    .{ "sys/class/dmi/id/board_name", "B560 Example\n" },
    .{ "sys/class/dmi/id/chassis_type", "3\n" },
    .{ "sys/class/dmi/id/bios_version", "F20\n" },
    .{ "sys/class/dmi/id/bios_date", "03/15/2024\n" },
    .{ "sys/class/dmi/id/bios_vendor", "Example Megatrends\n" },
    .{ "sys/firmware/efi/efivars/SecureBoot-8be4df61-93ca-11d2-aa0d-00e098032b8c", "\x06\x00\x00\x00\x00" },
    .{ "sys/class/tpm/tpm0/tpm_version_major", "2\n" },
    .{ "proc/cpuinfo", "processor\t: 0\nvendor_id\t: GenuineIntel\ncpu family\t: 6\nmodel\t\t: 165\nmodel name\t: Intel(R) Core(TM) i5-10400F CPU @ 2.90GHz\nstepping\t: 3\nmicrocode\t: 0xfc\nflags\t\t: fpu lm cx16 popcnt sse4_2 ssse3 avx2 bmi1 bmi2 f16c fma movbe aes vmx\n" },
    .{ "dev/kvm", "" },
    .{ cpu ++ "vulnerabilities/meltdown", "Not affected\n" },
    .{ cpu ++ "vulnerabilities/retbleed", "Mitigation: Enhanced IBRS\n" },
    .{ cpu ++ "vulnerabilities/spectre_v1", "Mitigation: usercopy/swapgs barriers\n" },
    .{ "proc/meminfo", "MemTotal:       16275000 kB\nMemAvailable:   10927000 kB\nSwapTotal:       8000000 kB\n" },
    .{ "proc/swaps", "Filename Type Size Used Priority\n/dev/zram0 partition 8000000 0 100\n" },
    .{ "run/udev/data/+dmi:id", "E:MEMORY_ARRAY_MAX_CAPACITY=137438953472\nE:MEMORY_ARRAY_NUM_DEVICES=4\n" ++
        "E:MEMORY_DEVICE_0_SIZE=8589934592\nE:MEMORY_DEVICE_0_LOCATOR=DIMM A1\nE:MEMORY_DEVICE_0_TYPE=DDR4\nE:MEMORY_DEVICE_0_FORM_FACTOR=DIMM\nE:MEMORY_DEVICE_0_SPEED_MTS=3200\nE:MEMORY_DEVICE_0_CONFIGURED_SPEED_MTS=2666\nE:MEMORY_DEVICE_0_MANUFACTURER=Kingston\nE:MEMORY_DEVICE_0_PART_NUMBER=KF432C16\nE:MEMORY_DEVICE_0_SERIAL_NUMBER=MADEUP-1\nE:MEMORY_DEVICE_0_CONFIGURED_VOLTAGE=1.2\n" ++
        "E:MEMORY_DEVICE_1_SIZE=0\nE:MEMORY_DEVICE_1_LOCATOR=DIMM A2\n" ++
        "E:MEMORY_DEVICE_2_SIZE=8589934592\nE:MEMORY_DEVICE_2_LOCATOR=DIMM B1\nE:MEMORY_DEVICE_2_TYPE=DDR4\nE:MEMORY_DEVICE_2_CONFIGURED_SPEED_MTS=2666\nE:MEMORY_DEVICE_2_MANUFACTURER=Kingston\n" ++
        "E:MEMORY_DEVICE_3_SIZE=0\nE:MEMORY_DEVICE_3_LOCATOR=DIMM B2\n" },
    .{ "usr/share/hwdata/pci.ids", "# made up\n10de  NVIDIA Corporation\n\t1f82  TU117 [GeForce GTX 1650]\n\t10fa  TU116 High Definition Audio Controller\n10ec  Realtek Semiconductor Co., Ltd.\n\t8125  RTL8125 2.5GbE Controller\n144d  Samsung Electronics Co Ltd\n\ta809  NVMe SSD Controller 980 (DRAM-less)\n8086  Intel Corporation\n\t9b53  Comet Lake-S 6c Host Bridge\n\t43ed  Tiger Lake-H USB 3.2 Gen 2x1 xHCI Host Controller\n\t2725  Wi-Fi 6E AX210\n" },
    .{ "usr/share/hwdata/usb.ids", "0781  SanDisk Corp.\n\t5581  Ultra\n1d6b  Linux Foundation\n\t0002  2.0 root hub\n" },
    .{ "usr/share/hwdata/pnp.ids", "GSM\tLG Electronics\n" },
    // Graphics, with a display on it.
    .{ "sys/class/drm/card1/device/vendor", "0x10de\n" },
    .{ "sys/class/drm/card1/device/device", "0x1f82\n" },
    .{ "sys/module/nvidia/version", "595.45\n" },
    .{ "sys/module/nvidia/taint", "OE\n" },
    .{ "sys/class/drm/card1-DP-1/status", "connected\n" },
    .{ "sys/class/drm/card1-HDMI-A-1/status", "disconnected\n" },
    .{ "sys/class/drm/card1-HDMI-A-1/edid", "" },
    // Disks.
    .{ "proc/self/mounts", "/dev/nvme0n1p2 / btrfs rw 0 0\n/dev/nvme0n1p2 /home btrfs rw 0 0\n/dev/nvme0n1p1 /boot vfat rw 0 0\n/dev/sda1 /run/media/me/My\\040stick exfat rw 0 0\n" },
    .{ "sys/block/nvme0n1/size", "1953525168\n" },
    .{ "sys/block/nvme0n1/device/model", "Samsung SSD 980 1TB\n" },
    .{ "sys/block/nvme0n1/device/firmware_rev", "3B4QFXO7\n" },
    .{ "sys/block/nvme0n1/device/serial", "MADEUP-2\n" },
    .{ "sys/block/nvme0n1/device/device/current_link_speed", "8.0 GT/s PCIe\n" },
    .{ "sys/block/nvme0n1/device/device/current_link_width", "4\n" },
    .{ "sys/block/nvme0n1/device/device/max_link_speed", "8.0 GT/s PCIe\n" },
    .{ "sys/block/nvme0n1/device/device/max_link_width", "4\n" },
    .{ "sys/block/nvme0n1/queue/rotational", "0\n" },
    .{ "sys/block/nvme0n1/nvme0n1p1/partition", "1\n" },
    .{ "sys/block/nvme0n1/nvme0n1p2/partition", "2\n" },
    .{ "sys/class/block/nvme0n1/dev", "259:0\n" },
    .{ "sys/class/block/nvme0n1p1/dev", "259:1\n" },
    .{ "sys/class/block/nvme0n1p1/size", "2097152\n" },
    .{ "sys/class/block/nvme0n1p2/dev", "259:2\n" },
    .{ "sys/class/block/nvme0n1p2/size", "1951424512\n" },
    .{ "run/udev/data/b259:1", "E:ID_FS_TYPE=vfat\nE:ID_PART_ENTRY_TYPE=c12a7328-f81f-11d2-ba4b-00a0c93ec93b\n" },
    .{ "run/udev/data/b259:2", "E:ID_FS_TYPE=btrfs\nE:ID_FS_LABEL_ENC=ryos\nE:ID_FS_UUID=made-up\n" },
    .{ "sys/block/sda/size", "62500000\n" },
    .{ "sys/block/sda/device/model", "Ultra\n" },
    .{ "sys/block/sda/device/vendor", "SanDisk\n" },
    .{ "sys/block/sda/queue/rotational", "1\n" },
    .{ "sys/block/sda/sda1/partition", "1\n" },
    .{ "sys/class/block/sda/dev", "8:0\n" },
    .{ "sys/class/block/sda1/dev", "8:1\n" },
    .{ "sys/class/block/sda1/size", "62498000\n" },
    .{ "run/udev/data/b8:0", "E:ID_BUS=usb\nE:ID_MODEL_ENC=Ultra\\x20USB\\x203.0\nE:ID_SERIAL_SHORT=MADEUP-3\n" },
    .{ "run/udev/data/b8:1", "E:ID_FS_TYPE=exfat\nE:ID_FS_LABEL_ENC=My\\x20stick\n" },
    .{ "sys/block/loop0/size", "1000\n" },
    .{ "sys/block/sdb/size", "0\n" },
    // Sound.
    .{ "proc/asound/cards", " 0 [PCH            ]: HDA-Intel - HDA Intel PCH\n                      HDA Intel PCH at 0x0 irq 1\n 1 [Solo           ]: USB-Audio - Scarlett Solo USB\n                      Focusrite at usb-1, high speed\n" },
    .{ "proc/asound/card0/pcm0p/info", "" },
    .{ "proc/asound/card0/pcm0c/info", "" },
    .{ "sys/class/sound/hwC0D0/vendor_name", "Realtek\n" },
    .{ "sys/class/sound/hwC0D0/chip_name", "ALC897\n" },
    .{ "proc/asound/card1/pcm0p/info", "" },
    .{ "proc/asound/card1/pcm0c/info", "" },
    .{ "proc/asound/card1/usbid", "1235:8211\n" },
    // Power: a laptop's, and a mouse's.
    .{ "sys/class/power_supply/AC/type", "Mains\n" },
    .{ "sys/class/power_supply/AC/online", "1\n" },
    .{ "sys/class/power_supply/BAT0/type", "Battery\n" },
    .{ "sys/class/power_supply/BAT0/capacity", "82\n" },
    .{ "sys/class/power_supply/BAT0/status", "Charging\n" },
    .{ "sys/class/power_supply/BAT0/energy_full", "46000000\n" },
    .{ "sys/class/power_supply/BAT0/energy_full_design", "50000000\n" },
    .{ "sys/class/power_supply/BAT0/cycle_count", "212\n" },
    .{ "sys/class/power_supply/BAT0/technology", "Li-ion\n" },
    .{ "sys/class/power_supply/BAT0/charge_control_end_threshold", "80\n" },
    .{ "sys/class/power_supply/hidpp_battery_0/type", "Battery\n" },
    .{ "sys/class/power_supply/hidpp_battery_0/scope", "Device\n" },
    .{ "sys/class/power_supply/hidpp_battery_0/model_name", "Logitech G305\n" },
    .{ "sys/class/power_supply/hidpp_battery_0/capacity", "55\n" },
    .{ "sys/class/power_supply/hidpp_battery_0/status", "Discharging\n" },
    // Bluetooth. What is paired only the service knows.
    .{ "sys/class/bluetooth/hci0/type", "" },
};
const links = [_]Link{
    .{ "sys/class/drm/card1/device/driver", "../../bus/pci/drivers/nvidia" },
    .{ "sys/class/net/enp5s0/device/driver", "../drivers/r8169" },
    .{ "sys/class/net/enp5s0/device/subsystem", "../../bus/pci" },
    .{ "sys/class/net/wlp3s0/device/driver", "../drivers/iwlwifi" },
    .{ "sys/class/net/wlp3s0/device/subsystem", "../../bus/pci" },
};

/// bus, maker, part, name, its maker, Mbit/s, USB version, mA, class, [interface class, protocol, driver], serial
const Usb = struct { []const u8, []const u8, []const u8, []const u8, []const u8, []const u8, []const u8, []const u8, []const u8, []const u8, []const u8, []const u8 };
const usb = [_]Usb{
    .{ "usb1", "1d6b", "0002", "xHCI Host Controller", "Linux", "480", "2.00", "0mA", "09", "09", "00", "hub" },
    .{ "1-4", "3434", "0220", "Keychron K2", "Keychron", "12", "2.00", "100mA", "00", "03", "01", "usbhid" },
    .{ "1-7", "05e3", "0610", "USB2.1 Hub", "Genesys Logic", "480", "2.10", "100mA", "09", "09", "00", "hub" },
    .{ "1-7.1", "046d", "c53f", "Logitech G305", "Logitech", "12", "2.00", "98mA", "00", "03", "02", "usbhid" },
    .{ "1-7.3", "1235", "8211", "Scarlett Solo USB", "Focusrite", "480", "2.00", "500mA", "ef", "01", "00", "snd-usb-audio" },
    .{ "1-10", "1a86", "7523", "", "", "12", "1.10", "98mA", "ff", "08", "00", "" },
    .{ "usb2", "1d6b", "0003", "xHCI Host Controller", "Linux", "10000", "3.10", "0mA", "09", "09", "00", "hub" },
    .{ "2-3", "0781", "5581", "Ultra", "SanDisk Corp.", "5000", "3.20", "224mA", "00", "08", "50", "usb-storage" },
};
/// place, class, maker, part, driver
const Pci = struct { []const u8, []const u8, []const u8, []const u8, []const u8 };
const pci = [_]Pci{
    .{ "0000:00:00.0", "0x060000", "0x8086", "0x9b53", "" },
    .{ "0000:00:14.0", "0x0c0330", "0x8086", "0x43ed", "xhci_hcd" },
    .{ "0000:01:00.0", "0x030000", "0x10de", "0x1f82", "nvidia" },
    .{ "0000:01:00.1", "0x040300", "0x10de", "0x10fa", "snd_hda_intel" },
    .{ "0000:02:00.0", "0x010802", "0x144d", "0xa809", "nvme" },
    .{ "0000:03:00.0", "0x028000", "0x8086", "0x2725", "" },
    .{ "0000:05:00.0", "0x020000", "0x10ec", "0x8125", "r8169" },
};

/// Makes its files in `dir`.
pub fn make(dir: []const u8, gpa: std.mem.Allocator) !void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const m: Maker = .{ .dir = dir, .a = arena.allocator() };
    for (text) |x| try m.file(x[0], x[1]);
    for (links) |x| try m.link(x[0], x[1]);
    for (0..12) |n| {
        const at = try m.a.print(cpu ++ "cpu{d}/", .{n});
        try m.file(try m.a.print("{s}topology/core_id", .{at}), try m.a.print("{d}\n", .{n % 6}));
        try m.file(try m.a.print("{s}topology/physical_package_id", .{at}), "0\n");
        try m.file(try m.a.print("{s}cpufreq/cpuinfo_max_freq", .{at}), "4300000\n");
        try m.file(try m.a.print("{s}cpufreq/base_frequency", .{at}), "2900000\n");
        for ([_][3][]const u8{ .{ "index2", "2", "256K\n" }, .{ "index3", "3", "12288K\n" } }) |c| {
            try m.file(try m.a.print("{s}cache/{s}/level", .{ at, c[0] }), c[1]);
            try m.file(try m.a.print("{s}cache/{s}/size", .{ at, c[0] }), c[2]);
            try m.file(try m.a.print("{s}cache/{s}/shared_cpu_list", .{ at, c[0] }), if (c[1][0] == '3') "0-11\n" else try m.a.print("{d}\n", .{n % 6}));
        }
    }
    for ([_][7][]const u8{ .{ "enp5s0", "up", "2500", "1", "0x10ec", "0x8125", "" }, .{ "wlp3s0", "down", "-1", "1", "0x8086", "0x2725", "wireless/x" }, .{ "docker0", "down", "-1", "1", "", "", "bridge/x" }, .{ "lo", "unknown", "-1", "772", "", "", "" } }) |n| {
        const at = try m.a.print("sys/class/net/{s}/", .{n[0]});
        for ([_]File{ .{ "operstate", n[1] }, .{ "speed", n[2] }, .{ "type", n[3] }, .{ "address", "02:00:00:00:00:01" } }) |x| try m.file(try m.a.print("{s}{s}", .{ at, x[0] }), x[1]);
        if (n[4].len > 0) try m.file(try m.a.print("{s}device/vendor", .{at}), n[4]);
        if (n[4].len > 0) try m.file(try m.a.print("{s}device/device", .{at}), n[5]);
        if (n[6].len > 0) try m.file(try m.a.print("{s}{s}", .{ at, n[6] }), "");
    }
    for (usb) |u| {
        const at = try m.a.print("sys/bus/usb/devices/{s}/", .{u[0]});
        for ([_]File{ .{ "idVendor", u[1] }, .{ "idProduct", u[2] }, .{ "product", u[3] }, .{ "manufacturer", u[4] }, .{ "speed", u[5] }, .{ "version", u[6] }, .{ "bMaxPower", u[7] }, .{ "bDeviceClass", u[8] }, .{ "maxchild", if (u[8][0] == '0' and u[8][1] == '9') "4" else "0" }, .{ "serial", "MADEUP-4" } }) |x| if (x[1].len > 0) try m.file(try m.a.print("{s}{s}", .{ at, x[0] }), x[1]);
        const part = try m.a.print("{s}{s}:1.0/", .{ at, if (std.mem.cutPrefix(u8, u[0], "usb")) |b| try m.a.print("{s}-0", .{b}) else u[0] });
        try m.file(try m.a.print("{s}bInterfaceClass", .{part}), u[9]);
        try m.file(try m.a.print("{s}bInterfaceProtocol", .{part}), u[10]);
        if (u[11].len > 0) try m.link(try m.a.print("{s}driver", .{part}), try m.a.print("../../drivers/{s}", .{u[11]}));
    }
    for (pci) |p| {
        const at = try m.a.print("sys/bus/pci/devices/{s}/", .{p[0]});
        for ([_]File{ .{ "class", p[1] }, .{ "vendor", p[2] }, .{ "device", p[3] } }) |x| try m.file(try m.a.print("{s}{s}", .{ at, x[0] }), x[1]);
        if (p[4].len > 0) try m.link(try m.a.print("{s}driver", .{at}), try m.a.print("../../drivers/{s}", .{p[4]}));
    }
    var b: [128]u8 = @splat(0);
    @memcpy(b[0..8], "\x00\xff\xff\xff\xff\xff\xff\x00");
    std.mem.writeInt(u16, b[8..10], 7 << 10 | 19 << 5 | 13, .big);
    b[17] = 33;
    b[20] = 0xa5;
    @memcpy(b[54..][0..18], &[18]u8{ 1, 1, 0x00, 0, 0xa0, 0xa0, 0, 0x50, 0, 0, 0, 0, 0x55, 0x50, 0x21, 0, 0, 0 });
    @memcpy(b[72..][0..18], "\x00\x00\x00\xfc\x00LG 27 inch\n  ");
    @memcpy(b[90..][0..18], "\x00\x00\x00\xff\x00MADEUP-5\n    ");
    @memcpy(b[108..][0..18], "\x00\x00\x00\xfd\x0048\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00");
    b[108 + 5] = 48;
    b[108 + 6] = 144;
    try m.file("sys/class/drm/card1-DP-1/edid", &b);
}
const Maker = struct {
    dir: []const u8,
    a: std.mem.Allocator,

    fn path(m: Maker, at: []const u8) !sys.Path {
        const p = try sys.Path.join(&.{ m.dir, at });
        try sys.makePath(std.fs.path.dirname(p.slice()).?, 0o700);
        return p;
    }
    fn file(m: Maker, at: []const u8, words: []const u8) !void {
        const p = try m.path(at);
        const fd = try sys.open(p.z(), .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true, .CLOEXEC = true }, 0o600);
        defer sys.close(fd);
        try sys.writeAll(fd, words);
    }
    fn link(m: Maker, at: []const u8, to: []const u8) !void {
        const p = try m.path(at);
        _ = try sys.check(linux.symlink((try m.a.dupeSentinel(u8, to, 0)).ptr, p.z()));
    }
};
