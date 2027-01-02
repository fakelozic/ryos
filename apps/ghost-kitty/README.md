# ghost-kitty

RyOS's terminal, version 0.1. It is young: what it can't do yet is in the [to-do list](TODO.md).

- The window, the letters and the tabs are drawn by [zui](https://github.com/fakelozic/zui), without
  the graphics card. The tabs are those of Folio.
- What a program prints is understood by Ghostty's own library (libghostty-vt).

## What it does

- The window comes with its prompt already in it. The shell is started before anything else, and the
  window waits for the moment it begins to read keys (at most 0.3 s). A new tab's prompt comes softly
  out of the letters of the tab before it.
- Where the desktop can blur, what is behind shines through a little. Elsewhere it is solid. On RyOS that is the wallpaper,
  or the windows behind: Settings, Appearance, “Behind see-through apps”.
- Tabs: `+` or Ctrl+Shift+T opens one in the folder of the tab in front, × or a middle click or
  Ctrl+Shift+W closes it, Ctrl+Tab goes to the next, Alt+1 to Alt+8 to that one and Alt+9 to the last. A tab says which folder its shell is in, or which
  program runs in it, and is always equally wide.
- Selecting with the mouse: a drag, two clicks for a word, three for a line. Past the upper or lower
  edge it goes on by itself.
- A right click opens a menu with Copy, Paste and Find. Ctrl+Shift+C, Ctrl+Shift+V and Ctrl+Shift+F do
  the same.
- Finding: every hit in all that was printed is marked while one types. Enter or ↑ goes to an older one,
  Shift+Enter or ↓ to a newer one, Esc puts the box away and leaves the hit selected. Large and small
  letters are the same. In a program that fills the window (less, vi) it finds what is on the screen.
- Ctrl+= makes the letters larger, Ctrl+- smaller, Ctrl+0 as they were.
- It asks before a tab or the window is closed in which something still runs, and before words are
  pasted that would run at once. The question shows the first line and says how many there are.
- A paste goes to the tab it was asked for in. Whoever goes to another tab before it is there ends it. It is
  pasted whole or not at all (up to 16 MB), and if not, the window says why.
- Files dragged from the file manager are written as their paths, ready for a command; words are pasted. A
  file on another computer stays the address it is.
- A letter the font doesn't have comes from another one that is installed. Accents typed with two keys
  (´ and e) work.
- The wheel scrolls back, and Shift+Page Up. Programs that ask for the mouse get it; with Shift held
  it stays the terminal's.
- `ghost-kitty -e PROGRAM ARG...` runs one program instead of the shell.

## Settings

They are in a small file, `~/.config/ghost-kitty/config`. It is there from the first start with every setting in it, explains
itself, and Ctrl+, opens it. What is saved there shows at once in every window. A line that is wrong is told in the window, and
the others count; so is a changed line that starts with `#` and doesn't count.

    font = JetBrains Mono
    font-size = 14
    font-style = medium
    theme = gruvbox
    opacity = 70
    blur = no
    behind = windows

With `theme = desktop` the window is as light or dark as the desktop, and changes with it while it is open; on RyOS
it takes the desktop's colours too. Programs that ask are told, so an editor can change with it.

`behind` says what shines through, blurred or not: the wallpaper, or the windows behind it. With `settings` it is as Settings has
it for all apps, and without blur it is the windows. Only RyOS can show the wallpaper alone.

The themes: `glow` (RyOS's own), `glow-light`, `gruvbox`, `tokyo-night`, `nord`, `everforest`,
`catppuccin-mocha`, `rose-pine-dawn`. The moon or sun at the top of the window opens the list of them. Its first row, Config,
is what the file says. A theme picked there counts in every window, also tomorrow, and the file stays as it was; it is over when
Config is picked, or when the file's own theme changes. The colours are in [`apps/shared/themes`](../shared/themes), one file for
each theme, for all our apps. Each colour can be changed by itself. Also there: the cursor's shape, how
much is remembered to scroll back to, and whether the two questions are asked.

## How it is fast and small

- It is one thread. A second one comes only while a program prints a lot, and reads the next piece
  while the last one is worked out. A second after that it is gone.
- Letters that look alike are painted in one go, and only what changed is painted.
- While a program prints without end, pictures take a quarter of the time at most.
- All tabs together get 4 ms before keys and the picture have their turn. With three tabs printing without
  end behind it, a key is in the picture after 5 ms (without them after 1).
- A font for a letter ours hasn't is looked for beside the window: nothing waits for it.
- When it is quiet, the lines out of sight are pressed together, a page at a time. Finding reads them
  without unpacking them for good, a few thousandths of a second at a time: 10 MB of lines take 9 ms.
- At rest it does nothing at all: no timer, no blinking.

`zig build bench -Doptimize=safe -- FILE...` says how long each step takes, without a window. What else it can
measure is at the top of `src/bench.zig`.

## Testing

`zig build test -Doptimize=safe` runs the unit tests. `scripts/window-test.sh zig-out/bin/ghost-kitty` opens the window on an
invisible desktop, and clicks and types in it.

## Building

    zig build -Doptimize=safe

With Zig 0.17.1. Ghostty's library is built for speed, the rest with all its checks. The first time it fetches zui and Ghostty's source; nothing of C++ is built.

ghost-kitty is a project of its own. It has no connection with the makers of Ghostty or
[kitty](https://sw.kovidgoyal.net/kitty/), which taught us much, as did [Alacritty](https://alacritty.org).
