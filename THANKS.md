# Thanks

RyOS puts together what many people have made, and its own parts learned from others. This page says from whom, what, and
where it is.

**The rule:** whoever takes an idea from another project adds a line here, in the same change. We read other people's code
to learn from it and never copy it. Pieces that are theirs stand in a list of their own, with their licence.

The desktop has [its own page](https://github.com/fakelozic/ryokenstein/blob/main/THANKS.md), with KDE, GNOME, niri,
Hyprland, River and others, and so has [zui](https://github.com/fakelozic/zui/blob/main/THIRD_PARTY.md), which draws it all.

## Whose ideas are in here

| From | What we learned | Where it is |
|---|---|---|
| **[Vim](https://www.vim.org)** and **[Neovim](https://neovim.io)** (Vim licence; Apache-2.0) | Folio's keys. Words, brackets and text objects go step by step as in Neovim's `textobject.c`, and Folio is tested against a real Neovim | [folio/src/core](apps/folio/src/core) |
| **Chromium** (BSD-3-Clause) | Where a line of text sits in its box | [lettering.zig](apps/folio/src/view/lettering.zig) |
| | The steps when a whole window is made larger or smaller | [zoom.zig](apps/buzz/src/zoom.zig) |
| **[KDE](https://kde.org)** (GPL, LGPL and others) | The star in the title of a window with unsaved words | [App.zig](apps/folio/src/App.zig) |
| **[GTK](https://www.gtk.org)** (LGPL-2.1) | The order of the files used lately | [recent.zig](apps/buzz/src/recent.zig) |
| | How far one turn of the wheel goes in a list | [Tally's main.zig](apps/tally/src/main.zig) |
| **Nautilus**, GNOME's Files (GPL-3.0) | Not to count what is in a folder over the network | [counts.zig](apps/buzz/src/counts.zig) |
| **[Ghostty](https://ghostty.org)** (MIT) | A right click in the terminal gives Copy and Paste | [ghost-kitty](apps/ghost-kitty/README.md) |
| | Settings as lines of `name = value` | [config.zig](apps/ghost-kitty/src/config.zig) |
| **[kitty](https://sw.kovidgoyal.net/kitty/)** (GPL-3.0) | To ask before a tab is closed in which something runs, by asking the system what is in front, and before a paste that would run; not to tell programs of every step while a window is pulled | [main.zig](apps/ghost-kitty/src/main.zig) |
| **[Alacritty](https://alacritty.org)** (Apache-2.0 or MIT) | Settings that show as soon as they are saved, through links too, with what is wrong told in the window; a selection that goes on past the edge; to wait for a program's whole picture | [ghost-kitty](apps/ghost-kitty/README.md) |
| **openSUSE**'s [sdbootutil](https://github.com/openSUSE/sdbootutil) (MIT) and [limine-snapper-sync](https://gitlab.com/Zesko/limine-snapper-sync) (GPL-3.0) | Snapshots with the same kernel need it only once | [BACK.md](os/BACK.md) |

## What was made by others

| What | Licence | Where it is |
|---|---|---|
| What programs print is understood by [Ghostty](https://ghostty.org)'s library, libghostty-vt | MIT | [ghost-kitty](apps/ghost-kitty/README.md) |
| ghost-kitty's colour schemes: [Gruvbox](https://github.com/morhetz/gruvbox), [Tokyo Night](https://github.com/folke/tokyonight.nvim), [Nord](https://www.nordtheme.com), [Everforest](https://github.com/sainnhe/everforest), [Catppuccin](https://catppuccin.com) and [Rosé Pine](https://rosepinetheme.com). Their colours only, a few of them changed so that they can be read better | MIT; Tokyo Night Apache-2.0 | [theme.zig](apps/ghost-kitty/src/theme.zig) |
| The names and places of the cities, from [GeoNames](https://www.geonames.org) | CC BY 4.0. Made shorter by [cities.py](apps/noon/tools/cities.py) | [Noon](apps/noon/README.md) |
| The fonts Inter, Geist and JetBrains Mono | SIL Open Font License 1.1 | [Folio's fonts](apps/folio/assets/fonts/README.md) |
| The font Ubuntu | Ubuntu Font Licence | [Folio's fonts](apps/folio/assets/fonts/README.md) |
| The font Barlow Condensed | SIL Open Font License 1.1 | [Lull's font](apps/lull/assets/LICENSES.txt) |

Ember, our icon theme, holds only drawings of our own. For symbols it doesn't have it points to
[Papirus](https://github.com/PapirusDevelopmentTeam/papirus-icon-theme) or
[Breeze](https://invent.kde.org/plasma/breeze-icons), whichever is installed.

## What it stands on

[Arch Linux](https://archlinux.org) and everything in [os/packages](os/packages), among them the Linux kernel, systemd,
btrfs, NetworkManager, BlueZ, Firefox, Flatpak and Ghostty; also Snapper and greetd. The apps open pictures and sounds with
cairo, librsvg, libjpeg-turbo, libpng, libwebp, opusfile and PulseAudio's library.

## Read, but nothing taken yet

| What | What for |
|---|---|
| [Omarchy](https://github.com/omacom/omarchy) (MIT) | Installing, and repairing computers that are installed already |
| [T3OS](https://github.com/pingdotgg/t3os) (MIT) | A system that AI agents find their way in |
| [KolibriOS](https://kolibrios.org) | How small a system can be |

When something of theirs gets into the code, it moves up.
