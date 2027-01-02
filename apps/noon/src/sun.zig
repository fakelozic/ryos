//! How high the sun is, for the picture of a day and the dots beside the cities. To about half a
//! degree, which is more than a picture needs.

const std = @import("std");
const civil = @import("shared").civil;

const rad = std.math.pi / 180.0;

/// The sine of the sun's height at `t` (seconds since 1970) seen from there: 1 is straight up, 0 the
/// horizon. After the Astronomical Almanac's formula of low precision.
pub fn height(lat: f32, lon: f32, t: i64) f32 {
    // Days since noon of 2000-01-01, UTC.
    const n = @as(f64, @floatFromInt(t - 946_728_000)) / 86400;
    const mean = 280.460 + 0.9856474 * n;
    const g = (357.528 + 0.9856003 * n) * rad;
    const long = (mean + 1.915 * @sin(g) + 0.020 * @sin(2 * g)) * rad;
    const tilt = (23.439 - 0.0000004 * n) * rad;
    const declination = std.math.asin(@sin(tilt) * @sin(long));
    const ascension = std.math.atan2(@cos(tilt) * @sin(long), @cos(long));
    // Greenwich's sidereal time, in degrees.
    const sidereal = 280.46062 + 360.98564737 * n;
    const hour = (sidereal + lon) * rad - ascension;
    const la = @as(f64, lat) * rad;
    return @floatCast(@sin(la) * @sin(declination) + @cos(la) * @cos(declination) * @cos(hour));
}

/// Whether it is day there: the sun's upper edge is over the horizon, as the air bends it.
pub fn up(lat: f32, lon: f32, t: i64) bool {
    return height(lat, lon, t) > -0.01454; // sin(-0.833°)
}

test "noon, midnight, solstice and the poles" {
    const at = struct {
        fn f(y: i32, m: u8, d: u8, h: i64, min: i64) i64 {
            return @as(i64, civil.toDays(.{ .year = y, .month = m, .day = d })) * civil.day_s + h * 3600 + min * 60;
        }
    }.f;
    const eq = std.testing.expectApproxEqAbs;
    // London at noon: 90 - 51.5 ± 23.44 degrees high.
    try eq(@sin(61.94 * rad), height(51.5, -0.1, at(2026, 6, 21, 12, 2)), 0.004);
    try eq(@sin(15.06 * rad), height(51.5, -0.1, at(2026, 12, 21, 11, 58)), 0.004);
    try eq(@sin(-15.06 * rad), height(51.5, -0.1, at(2026, 6, 21, 0, 2)), 0.004);
    // Over the equator at the equinox, straight up; and Tokyo's noon is London's night.
    try std.testing.expect(height(0, 0, at(2026, 3, 20, 12, 7)) > 0.999);
    try std.testing.expect(up(35.7, 139.7, at(2026, 12, 23, 3, 0)) and !up(51.5, -0.1, at(2026, 12, 23, 3, 0)));
    // London, 2026-12-23: up from 8:05 to 15:55.
    try std.testing.expect(!up(51.5, -0.1, at(2026, 12, 23, 7, 58)) and up(51.5, -0.1, at(2026, 12, 23, 8, 12)));
    try std.testing.expect(up(51.5, -0.1, at(2026, 12, 23, 15, 48)) and !up(51.5, -0.1, at(2026, 12, 23, 16, 2)));
    for (0..24) |h| {
        try std.testing.expect(up(85, 10, at(2026, 6, 21, @intCast(h), 0)));
        try std.testing.expect(!up(85, 10, at(2026, 12, 21, @intCast(h), 0)));
    }
}
