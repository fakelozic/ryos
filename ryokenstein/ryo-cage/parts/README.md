# The parts

ryo-cage is the machinery of Ryokenstein: the compositor ([`../src`](../src)), and the parts here. A part is a small program
that does one job and knows nothing of how the desktop looks. The shell ([ryo-style](../../ryo-style/glow/README.md)) draws,
and asks the parts. Another shell can take its place and ask the same parts.

    ryo-cage ── starts ──> ryo-start ── starts, when asked for ──> ryo-sound, ryo-tray, …
                                                                      ▲
    ryo-panel, ryo-settings, ryo-ask ── lines of text over a socket ──┘

| Folder | Its one job | Program |
| --- | --- | --- |
| [`line`](line) | How a part and whoever asks it talk. | none: the others are built with it |
| [`start`](start) | Starts the parts when they are asked for, and again when they break. | `ryo-start` |
| [`ask`](ask) | Talks with a part by hand, to look into it. | `ryo-ask` |
| [`part`](part) | Which program does which job, and changing that. | `ryo-part` |
| [`apps`](apps) | Which apps are installed, how one is started, and which one a process is. | none |
| [`pictures`](pictures) | Finding, reading and writing pictures, without showing them. | none |
| [`walls`](walls) | The wallpapers that are ours, painted. | none |
| [`markup`](markup) | The words apps send: read with their marks, or made plain. | none |
| [`bus`](bus) | A line to the session bus that comes back when it broke, and says who asks too much. | none |
| [`sound`](sound) | How loud everything is, through which device, and what is playing. | `ryo-sound` (PipeWire, PulseAudio), `ryo-sound.alsa` (no sound server) |
| [`tray`](tray) | Which apps go on in the background, their icons and their menus. | `ryo-tray` |

## How they fit together

- Every part has a socket with its name in `$XDG_RUNTIME_DIR/ryo/`, a folder only this person can open.
- A message is one line of text: a word, then `name=value`. What a part says and what it can be asked is one union each, in
  its `words.zig`. That file is all a shell needs to know of it.
- A part says how things are in whole, then `done`, and again whenever something changed. Whoever is slow gets the newest and
  never what was in between. So nobody has to be told what they missed, and a part can begin anew at any time.
- `line.Client` connects by itself, again too. It never waits. A part that is broken costs its own news and nothing else.
- Words and names one side doesn't know are left out, so an older shell and a newer part understand each other. A value it
  doesn't know (a new kind of thing) leaves out that whole message: better not said than misunderstood.
- Any program can ask: `echo ping | socat - UNIX-CONNECT:$XDG_RUNTIME_DIR/ryo/sound`. No message is longer than 64 KB.

## Putting another program in a part's place

A job is a name and its words (`words.zig`). Any program that speaks them on the socket it is given (its number is in
`RYO_LISTEN`) can do the job, in any language. `ryo-start` takes the first one there is:

1. one on trial: `ryo-part try sound ./my-sound`, until the next login;
2. the person's choice: `ryo-part use sound ./my-sound`. It is a link in `~/.local/lib/ryo/parts/`, and nothing else;
3. the one that came with the desktop.

The change takes a moment, nobody has to log out, and whoever asks meanwhile waits in line. A new program has to answer a
ping before it counts. One that breaks three times has to go, and the next one takes its place. `ryo-part back sound` takes
it out by hand; `ryo-part` lists who does what. A program called `ryo-NAME.WORD` beside the others is known by its word:
`ryo-part use sound alsa` is all it takes to do without a sound server.

## Rules for a part

1. One job. If its first sentence needs an "and", it is two parts.
2. It imports `zui` (`os`, `dbus`), `line` and what the build file says it uses. Never anything that draws, never the shell.
3. It keeps its words (`words.zig`: no waiting, no system calls), its work, and its `main.zig` (a few lines) apart.
4. It rests when nothing happens: no timers without a reason, no asking again and again.
5. What others can send it is bounded, and tested with nonsense. It never trusts an app.
6. It has tests (`zig build test-NAME`), and `bench.zig` says how fast it is and how much memory it takes (`zig build bench-NAME`).

## Look into one

    zig build -Doptimize=safe        # all of them, into zig-out/bin
    zig build test                   # every test; test-NAME: of one part
    zig build bench-NAME -Doptimize=safe

In a running session:

    ryo-ask                          # every part: whether it runs, its memory, its processor time, how it ended last
    ryo-ask sound                    # what it says, as it happens; what you type is sent to it
    ryo-ask sound 'volume to=40'     # one line sent, and the answer
    ryo-ask --time sound             # how fast it answers
    ryo-ask start 'restart name=sound'

Every part runs by hand too (`zig-out/bin/ryo-sound`) and then makes its socket itself.
