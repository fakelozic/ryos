# Glow, the first ryo-style

A ryo-style is a complete design for RyOS: the panel, what opens from it, and its colours. ryo-cage does the windows and says what
happens; a ryo-style shows it. This one is called Glow. `ryo-panel` and `ryo-settings` are its programs, made with zui.

    zig build -Doptimize=safe       # zig-out/bin/ryo-panel, for `ryo-cage --panel`, and zig-out/bin/ryo-settings [page]
    zig build test                  # every window of it is used by a script and compared with what it must do
    zig build test-settings         # only Settings
    zig build settings-shots -- DIR # a picture of every page of Settings, in four looks

| File | What it does |
| --- | --- |
| `main.zig`, `app.zig`, `view.zig`, `sheet.zig` | the loop, what is open, which surfaces there are and what each shows |
| `look.zig`, `kit.zig`, `signs.zig` | the colours and sizes; buttons, sliders and lists; the small signs |
| `bar.zig`, `launcher.zig`, `menu.zig`, `hold.zig`, `hands.zig` | the panel; the apps; right-click menus; dragging; the mouse |
| `question.zig`, `end.zig` | every question, also those of Settings; restart, shut down and log out |
| `memory.zig`, `stats.zig`, `gpu.zig` | memory, processor and graphics card |
| `clock.zig` | the clock and the calendar |
| `sound.zig` | sound and microphone; asks the part [`sound`](../../ryo-cage/parts/README.md) |
| `tray.zig` | apps in the background, on the panel or behind its arrow, and their menus; asks the part [`tray`](../../ryo-cage/parts/README.md) |
| `net.zig`, `internet.zig`, `job.zig` | the connection, its speed, DNS and Wi-Fi (through NetworkManager's `nmcli`); running other programs |
| `admin.zig`, `scopes.zig` | opening an app with sudo; one group per app for systemd |
| `clip.zig`, `clip_view.zig` | the clipboard history: its list and what may be in it; drawing it |
| `clip_line.zig`, `clip_work.zig` | what ryo-cage says is copied; a thread that reads it from the apps, keeps it and hands it out again |
| `clip_file.zig`, `clip_picture.zig` | the files in `~/.local/state/ryo/clipboard`, for this account only; the small picture of a large one |
| `notify.zig`, `notify_view.zig` | messages from apps: which are shown, which are kept; drawing them |
| `shot.zig`, `shot_view.zig` | pictures of the screen: onto the clipboard, into `Pictures/Screenshots`, and the message; the bar on the frozen screen |
| `fonts.zig`, `outside.zig` | the chosen fonts for our own words; the same choice for programs that aren't ours |
| `desk.zig`, `prefs.zig` | talks to ryo-cage; the settings in `~/.config/ryo/settings.zon` |

Which apps are installed, how they are started, finding their icons, and writing a picture as a PNG are
[parts of ryo-cage](../../ryo-cage/parts/README.md): `apps` and `pictures`.

Settings is `settings.zig` (its window and all it hears) and the folder `settings/`:

| File | What it does |
| --- | --- |
| `state.zig` | what is open, chosen, typed and asked; every change goes through `set` |
| `pages.zig`, `search.zig` | the rows of each page; finding them |
| `view.zig`, `parts.zig`, `pal.zig`, `fonts.zig` | drawing it: the pages, the controls, the colours, the fonts |
| `hands.zig` | keys and the wheel |
| `book.zig` | the window with all wallpapers: `ryo-settings walls`, a second one of the same program |
| `pictures.zig` | the wallpapers: painted ones (the part `walls`), the photos that come with RyOS, and the person's own |
| `families.zig` | the fonts there are to choose from |
| `files.zig` | default apps, what starts at login, time zones, keyboards, what the panel and ryo-cage wrote down |
| `awake.zig` | apps that keep the screen on or the computer awake and say so over D-Bus (browsers, games, Flatpaks) |
| `bus.zig`, `talk.zig` | Bluetooth and the power mode; the test message and choosing a picture |
| `screens.zig`, `pc.zig`, `one.zig` | what the displays can do; this PC; only one Settings at a time |
| `scenes.zig`, `tests.zig` | a pretend Settings to draw and to play with |

What it asks others: while the internet window is open, your DNS server or 1.1.1.1 gets one ping a second. The speed test
downloads from and uploads to speed.cloudflare.com, only after a click.

## What the RyOS image has to bring

- `share/ryo/wallpapers` as `/usr/share/ryo/wallpapers`: both programs and ryo-cage look in `$XDG_DATA_DIRS`. A file is called
  `NN-kind-Title.png`, with a `.small.png` beside it (`scripts/wallpapers.sh` makes them). Nobody knows yet whether these photos may be given away.
- The fonts Inter and JetBrains Mono as fontconfig's `sans-serif`, `system-ui` and `monospace`, and as GTK's defaults.
- Ghostty's settings with `font-family = monospace`, so that it follows the choice.
- `ryokenstein-portals.conf` (`XDG_CURRENT_DESKTOP=Ryokenstein`), so that apps ask our portal for the look.
