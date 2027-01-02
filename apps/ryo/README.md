# Our small apps

Programs that come with RyOS and do one thing each. Every folder is one of them, and its program is called `ryo-` and the
folder's name:

| Folder | App | What it does |
|---|---|---|
| `calendar` | Calendar | What is on, by week, month and year. Takes an invitation (`.ics`) after a question |
| `crashes` | Crashes | Shows which apps broke in the last month, and why |
| `info` | System Information | What this computer is made of, and how each part is doing. `ryo-info --report` writes it as text |
| `disks` | Disks | How each disk is doing and what is on it; opens, checks, repairs, tests, erases it, and writes an image onto a stick. All of it through udisks, so it never acts as root itself |
| `reminders` | Reminders | What is to be done and when, in lists |
| `tips` | Tips | What RyOS can do that isn’t seen at once, and every shortcut with the keys a person has for it now (asked from `ryo-settings --shortcuts`) |

Calendar and Reminders show the same files: one folder for each calendar or list in `~/.local/share/calendars`, one `.ics`
file for each entry (this layout is called vdir, and khal, todoman and vdirsyncer use it too). `agenda` reads and writes
them, knows what comes again and when, and draws nothing. `planner` is what both windows draw the same way: the small month,
a row, the sheet to change one. The program `ryo-agenda` has no window: it tells what is due (`--today`), and rings. It isn't
running in between: a timer of systemd starts it at the next time something is due.

`frame` is what they have in common: the window with its bar and the list at the left, buttons, fields, questions and menus. An
app gives it a `view`, and reads what it shows somewhere else. None of them draws anything in the code that reads.

    zig build                                     all of them, into zig-out/bin
    zig build test                                every test; test-crashes: one app's
    zig build shots-crashes -- FOLDER [SCENE…]    pictures of its scenes, with made-up facts and without a window

A new one: a folder with `app.zig` (what it knows and its `view`), `main.zig`, `scenes.zig`, `ryo-NAME.desktop` and
`ryo-NAME.svg`; its name in `build.zig`; then `icons.sh`.
