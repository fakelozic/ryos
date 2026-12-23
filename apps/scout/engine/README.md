# scout-engine

Scout starts this program to index file names and rank search results. The
[window](../README.md) is a separate Zig executable. Keep both binaries together.

## Build and test

Run these commands from `apps/scout/engine` with
[Blood](https://github.com/anomalyco/blood) 0.0.19. Later versions may require changes.

```sh
blood check
blood test
blood build scout.main --release --opt s -o scout-engine
```

Blood invokes `ld.lld` to link the executable. If you have Zig but no standalone
linker, an executable wrapper named `ld.lld` on your PATH can run `exec zig ld.lld "$@"`.

## Engine commands

| Command | Behaviour |
|---|---|
| `scout-engine refresh HOME NAMES` | Bring the index NAMES of the directory at HOME up to date and exit. |
| `scout-engine serve NAMES PICKS` | Read queries from standard input and return ranked results until the input closes. |

The [protocol](serve.blood) connects Scout to the engine. [refresh.blood](refresh.blood)
scans directories in parallel and skips those that have not changed. [disk.blood](disk.blood)
holds the system calls. [names.blood](names.blood) defines and validates the
index format. [search.blood](search.blood) and [match.blood](match.blood) rank matches.
[apps.blood](apps.blood) reads desktop entries and [picks.blood](picks.blood) records
which results you opened.
