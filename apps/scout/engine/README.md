# scout-engine

Scout starts this program to index file names and rank search results. The
[window](../README.md) is a separate executable. Both are built together with
`zig build` in the folder above, and `zig build test` runs the tests of both.

The engine uses the part of zui that talks to Linux and no C library, so it starts
quickly and needs less than 1 MB of memory of its own.

## Engine commands

| Command | Behaviour |
|---|---|
| `scout-engine refresh HOME NAMES` | Bring the index NAMES of the directory at HOME up to date and exit. |
| `scout-engine serve NAMES PICKS` | Read queries from standard input and return ranked results until the input closes. |

The [protocol](serve.zig) connects Scout to the engine. [refresh.zig](refresh.zig)
scans directories in parallel and skips those that have not changed.
[names.zig](names.zig) defines and validates the index format.
[search.zig](search.zig) and [match.zig](match.zig) rank matches.
[apps.zig](apps.zig) reads desktop entries and [picks.zig](picks.zig) records
which results you opened.
