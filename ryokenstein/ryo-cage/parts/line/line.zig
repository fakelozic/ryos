//! The line between the parts of the desktop and whoever asks them: `words` is how a message is written,
//! `Server` the part's side, `Client` the other. See ../README.md.

const words = @import("words.zig");
const wire = @import("wire.zig");
const server = @import("server.zig");
const client = @import("client.zig");

pub const place = @import("place.zig");
pub const Short = words.Short;
pub const Name = words.Name;
pub const write = words.write;
pub const read = words.read;
pub const Wire = wire.Wire;
pub const Server = server.Server;
pub const Client = client.Client;
pub const Ping = server.Ping;
pub const Pong = server.Pong;

test {
    _ = words;
    _ = wire;
    _ = place;
    _ = server;
    _ = client;
    _ = @import("tests.zig");
}
