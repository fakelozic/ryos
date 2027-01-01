# RyOS

RyOS is a personal Linux system in the making: Arch Linux underneath, and a very light desktop of
its own on top.

What works out of sight stays as others made it well: the Linux kernel, the drivers, sound, the
network. What you see and touch is made here, in Zig:

| Part | State |
|---|---|
| [Ryokenstein](https://github.com/fakelozic/ryokenstein), the desktop: the compositor [ryo-cage](https://github.com/fakelozic/ryokenstein/blob/main/ryo-cage/README.md) and the shell [ryo-style](https://github.com/fakelozic/ryokenstein/blob/main/ryo-style/glow/README.md) with panel, dock, launcher, notifications, Settings, lock and login screen | Being built and tried out. It has a repository of its own. |
| [os](os/README.md), which installs all of it on Arch Linux, with a [way back](os/BACK.md) after a bad update | Works in a virtual machine. |
| The [desktop apps](#desktop-apps) in this repository | Usable today, in an existing Wayland session. |

The terminal is [Ghost Kitty](apps/ghost-kitty/README.md), made with the library of [Ghostty](https://ghostty.org), which is
written in Zig too.

## Desktop apps

| App | Desktop name | What you can do |
|---|---|---|
| [Buzz](apps/buzz/README.md) | Files | Browse folders, preview files and inspect metadata and permissions with Alt+Enter. |
| [Glance](apps/glance/README.md) | Image Viewer | Browse pictures in a folder, zoom in and rotate the view. |
| [Snip](apps/snip/README.md) | Screenshots | Take a picture of the screen and draw on it. Taking one needs RyOS; drawing on a picture works anywhere. |
| [Tally](apps/tally/README.md) | Calculator | Switch between basic and scientific keys and reuse previous results. |
| [Noon](apps/noon/README.md) | Clock | Compare time zones, set alarms, start a timer and track elapsed time. |
| [Scout](apps/scout/README.md) | Search | Find apps, files and folders by name. On KDE, use Meta+Space with the desktop entry installed. |
| [Watchtower](apps/watchtower/README.md) | System Monitor | See what uses the processor, memory, graphics card, disk and network, and look back over the last hour. |
| [Folio](apps/folio/README.md) | Text Editor | Write Markdown and plain-text notes with or without Vim keys, search a folder of notes and read them without the markup. |
| [Lull](apps/lull/README.md) | Focus Sounds | Loop a focus sound without gaps, from the window or the tray, and keep a floating focus timer above your work. |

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
intact because Buzz imports Glance's image decoder. Scout's build also makes its
[search engine](apps/scout/engine/README.md); keep the two programs together.

Buzz, Glance, Tally, Noon, Scout and Watchtower use the desktop's fonts, preferring KDE
settings and falling back to fontconfig. Folio brings its own, and Lull reads Inter. Every app
has a desktop entry and one icon in its `packaging/` directory; [icons](icons/README.md) installs
them.
[Ember](icons/theme/README.md) is the icon theme for the whole desktop, and [sounds](sounds/README.md) holds what is heard.
Building an app leaves it in `zig-out/bin/`.

## Licence

The code is [GPL-3.0](LICENSE). [Thanks](THANKS.md) says from whom we learned, what, and where it is.
