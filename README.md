# RyOS

RyOS is a personal Linux system in the making. It will be based on Arch Linux and have its own
window program, written in Zig. That part isn't published yet.

This repository holds the [desktop apps](#desktop-apps). They build separately and can run in an
existing Wayland session.

The first attempt, a shell on Fedora and Hyprland, is no longer developed. Its code is still here,
under [the old shell](#the-old-shell).

## Desktop apps

| App | Desktop name | What you can do |
|---|---|---|
| [Buzz](apps/buzz/README.md) | Files | Browse folders, preview files and inspect metadata and permissions with Alt+Enter. |
| [Glance](apps/glance/README.md) | glance | Browse pictures in a folder, zoom in and rotate the view. |
| [Tally](apps/tally/README.md) | Calculator | Switch between basic and scientific keys and reuse previous results. |
| [Noon](apps/noon/README.md) | Clock | Compare time zones, set alarms, start a timer and track elapsed time. |
| [Scout](apps/scout/README.md) | Search | Find apps, files and folders by name. On KDE, use Meta+Space with the desktop entry installed. |
| [Folio](apps/folio/README.md) | Folio | Write Markdown and plain-text notes with or without Vim keys, search a folder of notes and read them without the markup. |

### Build one app

Use Zig 0.17.1. Each app pins [zui](https://github.com/fakelozic/zui) in its own
`build.zig.zon`. From the repository root, try Buzz first.

```sh
cd apps/buzz
zig build -Doptimize=safe
zig build test
./zig-out/bin/buzz .
```

For another app, change the directory and executable name. Keep the repository layout
intact because Buzz imports Glance's image decoder. Scout also needs a
[separately built search engine](apps/scout/engine/README.md).

Buzz, Glance, Tally, Noon and Scout use the desktop's fonts, preferring KDE settings
and falling back to fontconfig. Folio brings its own. Every app has a desktop entry
and icons in its `packaging/` directory. Building an app leaves it in `zig-out/bin/`.

## The old shell

This is the first attempt at RyOS: a panel, launcher, notifications, lock screen and Settings for
Hyprland on Fedora. It is no longer developed, and its [design](design/prototype.src.html),
[plan](PLAN.md) and [integration notes](docs/DE_CONTRACTS.md) don't describe the new RyOS.

### Build it

From the repository root, install the development packages for libxkbcommon, PAM,
libpng, libjpeg-turbo, librsvg2 and Cairo. Then run the shell build and tests.

```sh
zig build
zig build test
```

The shell uses the icon theme selected in Settings. The default is Papirus-Dark
(`papirus-icon-theme-dark` on Fedora), with hicolor as a fallback. Install an emoji
font such as `google-noto-color-emoji-fonts` if emoji appear as boxes.

### Shell commands

The shell binary is `zig-out/bin/ryos`. Running it without arguments starts the shell.
The following examples assume `ryos` is on your PATH.

| Command | Action |
|---|---|
| `ryos settings` | Open Settings. Add `--new` to open another window. |
| `ryos theme list` | List theme IDs. An asterisk marks the active theme. |
| `ryos theme next` | Switch to the next theme. |
| `ryos icon NAME 48` | Check how the current icon theme resolves a 48-pixel icon. |
| `ryos launcher` | Toggle the launcher in a running shell. |
| `ryos show-desktop` | Hide or restore windows on the current desktop. |

### Try a nested desktop

Build Hyprland with [scripts/hypr/build.sh](scripts/hypr/build.sh) first. From an
existing Wayland session, run `scripts/nested.sh` to open RyOS in a window. Stop it
with `systemctl --user stop ryos-nested.scope`.

The nested session uses a separate home directory and session bus. The script clears
its working directories on each launch. If you override `RYOS_NESTED` or
`RYOS_NESTED_RUN`, use dedicated directories with nothing you need to keep.

## Licence

The code is [GPL-3.0](LICENSE). Inter and JetBrains Mono Nerd Font use the SIL Open
Font License 1.1. See [assets](assets/) for the font licences.
