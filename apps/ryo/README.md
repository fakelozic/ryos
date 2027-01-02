# Our small apps

Programs that come with RyOS and do one thing each. Every folder is one of them, and its program is called `ryo-` and the
folder's name:

| Folder | App | What it does |
|---|---|---|
| `crashes` | Crashes | Shows which apps broke in the last month, and why |

`frame` is what they have in common: the window with its bar and the list at the left, buttons, fields, questions and menus. An
app gives it a `view`, and reads what it shows somewhere else. None of them draws anything in the code that reads.

    zig build                                     all of them, into zig-out/bin
    zig build test                                every test; test-crashes: one app's
    zig build shots-crashes -- FOLDER [SCENE…]    pictures of its scenes, with made-up facts and without a window

A new one: a folder with `app.zig` (what it knows and its `view`), `main.zig`, `scenes.zig`, `ryo-NAME.desktop` and
`ryo-NAME.svg`; its name in `build.zig`; then `icons.sh`.
