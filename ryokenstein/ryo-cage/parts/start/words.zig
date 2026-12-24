//! What `ryo-start` says, and what it can be asked.

const line = @import("line");

/// Whose program does a part's job: one on trial, the one this person chose, or the one that came with the desktop.
pub const By = enum { trial, own, ours };

pub const Said = union(enum) {
    part: struct {
        name: line.Name,
        /// `rests`: started when somebody asks for it. `waits`: it broke, and isn't started yet.
        state: enum { rests, runs, waits },
        pid: u32 = 0,
        starts: u32 = 0,
        /// How it ended last: "signal SEGV", "exit code 1". Null if it never did.
        last: ?line.Name,
        by: By = .ours,
        /// The path of the program that does it.
        program: line.Name = .{},
        /// This one broke too often, and the next one does its job.
        gave_up: ?By = null,
    },
    done,
};

pub const Asked = union(enum) {
    /// Ends it if it runs, and starts it at once.
    restart: struct { name: line.Name },
    /// Lets another program do the job, from now on until `back`, or until the desktop starts anew. If it breaks
    /// too often, or can't be started, the one before is there again.
    @"try": struct { name: line.Name, program: line.Name },
    /// Ends the trial.
    back: struct { name: line.Name },
};
