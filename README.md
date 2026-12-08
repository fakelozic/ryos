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

Fonts: Inter (SIL OFL 1.1) and JetBrains Mono Nerd Font (SIL OFL 1.1), licences in `assets/`.
Code: GPL-3.0, see [LICENSE](LICENSE).
