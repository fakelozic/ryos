# ghost-kitty

The terminal RyOS is to get. **What is here is a first experiment**, made to see whether it can be
done at all with what we have. For every day, use [Ghostty](https://ghostty.org), as RyOS does.

- The window, the letters and the tabs are drawn by [zui](https://github.com/fakelozic/zui), without
  the graphics card. The tabs are those of Folio.
- What a program prints is understood by Ghostty's own library (libghostty-vt).

## What it does

- The window comes with its prompt already in it. The shell is started before anything else, and the
  window waits for the moment it begins to read keys (at most 0.3 s).
- Where the desktop can blur, what is behind shines through a little. Elsewhere it is solid.
- Tabs: `+` or Ctrl+Shift+T opens one in the folder of the tab in front, × or a middle click or
  Ctrl+Shift+W closes it, Ctrl+Tab goes to the next. A tab says which folder its shell is in, or which
  program runs in it, and is always equally wide.
- Selecting with the mouse: a drag, two clicks for a word, three for a line. Past the upper or lower
  edge it goes on by itself.
- A right click opens a menu with Copy and Paste. Ctrl+Shift+C and Ctrl+Shift+V do the same.
- Ctrl+= makes the letters larger, Ctrl+- smaller, Ctrl+0 as they were.
- It asks before a tab or the window is closed in which something still runs, and before words are
  pasted that would run at once.
- A letter the font doesn't have comes from another one that is installed. Accents typed with two keys
  (´ and e) work.
- The wheel scrolls back, and Shift+Page Up. Programs that ask for the mouse get it; with Shift held
  it stays the terminal's.
- `ghost-kitty -e PROGRAM ARG...` runs one program instead of the shell.

## Settings

Ctrl+, opens them: a small file, `~/.config/ghost-kitty/config`, which explains itself. What is saved
there shows at once in every window. A line that is wrong is told in the window, and the others count.

    font = JetBrains Mono
    font-size = 14
    theme = gruvbox
    blur = yes
    opacity = 85

The themes: `glow` (RyOS's own), `glow-light`, `gruvbox`, `tokyo-night`, `nord`, `everforest`,
`catppuccin`, `rose-pine-dawn`. Each colour can be changed by itself. Also there: the cursor's shape, how
much is remembered to scroll back to, and whether the two questions are asked.

## What is missing

See the [to-do list](TODO.md).

## Building

    zig build -Doptimize=safe

With Zig 0.17.1. The first time it fetches zui and Ghostty's source; nothing of C++ is built.

ghost-kitty is a project of its own. It has no connection with the makers of Ghostty or
[kitty](https://sw.kovidgoyal.net/kitty/), which taught us much, as did [Alacritty](https://alacritty.org).
