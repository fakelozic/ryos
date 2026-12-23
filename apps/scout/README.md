# Scout, the search

Press Meta+Space, type a few letters, and the apps, files and folders called that are there. In the
menu it is called Search.

- **Enter** opens what is picked, **Ctrl+Enter** shows it in its folder, **Esc** closes. So does
  Meta+Space again, or a click somewhere else.
- Several words may be anywhere in the name or in the folders above it: `zui readme`.
- The first letters of an app's words do too (`vsc`), and a small slip is forgiven (`fierfox`).
- What you open here comes first the next time, and is what you see before you type.

It looks for names only, not for words inside files, and only in your home folder. Hidden folders are
left out (but not `~/.config`), and so is what programs make for themselves: `node_modules`, caches.

## How it is fast with nothing running

With the card closed, no part of it stays in memory. It is two programs:

- `scout` (Zig, with zui) is the card.
- `scout-engine` (`engine/`) is written in [Blood](https://github.com/anomalyco/blood), a new language
  this app tries out. The card starts it twice: once to answer what is typed, from the list of names
  it wrote down the last time, and once to read the folders again for a new list, which ends by
  itself. The card then shows what is new.

The list is `~/.cache/scout/names`, what you opened is in `~/.local/share/scout/picks`. Only you can
read them, nothing is sent anywhere, and both can be deleted.

If the engine stops, the card starts it again.

## Build

`zig build -Doptimize=safe` and `zig build test` for the card, `zig build shots -- DIR` for a picture of
every state without opening a window. The engine: see [engine/README.md](engine/README.md). Both programs
have to be in the same folder.

Files are opened with [Buzz](../buzz) where it is there, else with `xdg-open`. Meta+Space comes from
`packaging/scout.desktop`, which KDE reads. Elsewhere, have the desktop start `scout` on a key.
On GNOME, which can't show a card over everything, it is a small window.
