# ghost-kitty

The terminal RyOS is to get. **What is here is a first experiment**, made to see whether it can be
done at all with what we have. For every day, use [Ghostty](https://ghostty.org), as RyOS does.

- The window, the letters and the tabs are drawn by [zui](https://github.com/fakelozic/zui), without
  the graphics card. The tabs are those of Folio.
- What a program prints is understood by Ghostty's own library (libghostty-vt).

## What it does

- The window comes with its prompt already in it. The shell is started before anything else, and the
  window waits for the moment it begins to read keys (at most 0.3 s).
- Where the desktop can blur, what is behind shines through a little. Every colour but the grey stays
  readable even over a white window. Elsewhere it is solid.
- Tabs: `+` or Ctrl+Shift+T opens one in the folder of the tab in front, × or a middle click or
  Ctrl+Shift+W closes it, Ctrl+Tab goes to the next.
- Selecting with the mouse: a drag, two clicks for a word, three for a line.
- A right click opens a menu with Copy and Paste. Ctrl+Shift+C and Ctrl+Shift+V do the same.
- The wheel scrolls back, and Shift+Page Up. Programs that ask for the mouse get it; with Shift held
  it stays the terminal's.
- `ghost-kitty -e PROGRAM ARG...` runs one program instead of the shell.

## What is missing

- Letters the monospace font doesn't have (Japanese, Arabic): an empty box.
- Accents typed with two keys (´ and e), and input methods for other languages.
- Pasting with the middle button. Links to click. A search. Settings. Pictures. A warning before a
  tab is closed in which something still runs, or before lines are pasted that would run at once.

## Building

    zig build -Doptimize=safe

With Zig 0.17.1. The first time it fetches zui and Ghostty's source; nothing of C++ is built.

ghost-kitty is a project of its own. It has no connection with the makers of Ghostty or
[kitty](https://sw.kovidgoyal.net/kitty/), which taught us much.
