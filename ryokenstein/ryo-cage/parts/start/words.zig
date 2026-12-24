//! What `ryo-start` says, and what it can be asked.

const line = @import("line");

pub const Said = union(enum) {
    part: struct {
        name: line.Name,
        /// `rests`: started when somebody asks for it. `waits`: it broke, and isn't started yet.
        state: enum { rests, runs, waits },
        pid: u32 = 0,
        starts: u32 = 0,
        /// How it ended last: "signal SEGV", "exit code 1". Null if it never did.
        last: ?line.Name,
    },
    done,
};

pub const Asked = union(enum) {
    /// Ends it if it runs, and starts it at once.
    restart: struct { name: line.Name },
};
