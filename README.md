# ryos

A personal desktop: Fedora Minimal + Hyprland (built from source) + a shell written in Zig:
panel, launcher, notifications, lock screen and a Settings app, drawn to match
`design/prototype.src.html`.

Work in progress. See [PLAN.md](PLAN.md) and [docs/DE_CONTRACTS.md](docs/DE_CONTRACTS.md).

- Build: `zig build` (Zig 0.17), tests: `zig build test`. Needs the -devel packages of
  libxkbcommon, pam, libpng, libjpeg-turbo, librsvg2 and cairo; app icons come from the icon
  theme chosen in Settings (default Papirus-Dark: Fedora package papirus-icon-theme-dark;
  else hicolor).
- Fonts at run time: an emoji font (Fedora: google-noto-color-emoji-fonts), or Hyprland's own
  dialogs and apps show boxes for emoji. Fedora Minimal and Cloud don't install one.
- Try it nested: `scripts/nested.sh`

## Apps

Five apps for the desktop, each its own Zig package on [zui](https://github.com/fakelozic/zui)
(each pins a zui commit in its `build.zig.zon`), built and tested apart from the shell: in the
app's folder, `zig build -Doptimize=ReleaseSafe` and `zig build test`. They draw their own window
corners, all the same shape, without a title bar.

- [`apps/buzz`](apps/buzz): files. Everyday folders at the side, or the folder above and a preview;
  dark or light with the desktop. Thumbnails are made in a separate, locked-down process.
  Details (Alt+Enter) has a window of its own: sizes, dates, metadata, permissions and more.
  In a terminal, `buzz FOLDER` shows it and `buzz FILE` opens the file with its usual program;
  `buzz --pick FILE` shows it in its folder.
- [`apps/glance`](apps/glance): pictures ([README](apps/glance/README.md)).
- [`apps/tally`](apps/tally): a calculator.
- [`apps/noon`](apps/noon): the clock: world times, alarms, a timer and a stopwatch
  ([README](apps/noon/README.md)). Alarms ring with the window closed, and nothing stays in memory.
- [`apps/scout`](apps/scout): search: Meta+Space, a few letters, and the apps, files and folders
  called that ([README](apps/scout/README.md)). The part that looks is written in Blood.
- [`apps/folio`](apps/folio): a Vim-key editor for Markdown and plain-text notes, in progress
  ([plan](apps/folio/PLAN.md)). It opens the file it's given: `folio FILE`.

buzz, glance, tally, noon and scout use the desktop's fonts (KDE's choice, else fontconfig's defaults), and
each has a `.desktop` file and icons in `packaging/`.

Fonts: Inter (SIL OFL 1.1) and JetBrains Mono Nerd Font (SIL OFL 1.1), licences in `assets/`.
Code: GPL-3.0, see [LICENSE](LICENSE).
