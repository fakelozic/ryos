# Scout

Scout appears as **Search** in the app menu. On KDE, install the desktop entry to
use **Meta+Space**. On other desktops, assign a shortcut to `scout`.

Type part of an app, file or folder name. For example, `zui readme` can find a README
inside a zui folder. Scout also recognises app initials such as `vsc` and allows
small spelling mistakes such as `fierfox`.

| Keys | Action |
|---|---|
| Up or Down | Select a result |
| Enter | Launch the app or open the item |
| Ctrl+Enter | Show the selected item in its folder |
| Esc or the launcher shortcut | Close Search |

Clicking outside the search panel also closes it. On GNOME, Scout opens in a small
window. It uses [Buzz](../buzz/README.md) to open files and folders when available,
with `xdg-open` as a fallback.

## What gets searched

Scout matches names and parent paths. It does not read file contents for search.
The file index covers your home directory and skips most hidden folders, caches
and `node_modules`. It searches a limited number of levels inside `~/.config`.

On launch, Scout searches the last saved index while a second process scans for
changes. Results refresh when that scan finishes. Recently opened items appear
before you type and influence future rankings. Scout needs no persistent background
service.

It also finds what a program puts into a `things` list (`share/scout/things/*.things`): in RyOS those are the rows of Settings, and
Enter opens the page with that row marked. And it finds what you copied, if the desktop keeps a clipboard history and answers
for it (RyOS does): Enter pastes it into the window you came from. Scout asks for that each time and keeps none of it.

| Local file | What it stores |
|---|---|
| `~/.cache/scout/names` | The file and folder index |
| `~/.local/share/scout/picks` | Results you opened through Scout |

Close Scout before deleting either file. Removing the index forces a rebuild.
Removing the picks clears your launch history.

## Build

Scout needs Zig 0.17.1 and Linux. It is made of two programs, the window (`scout`) and the
[search engine](engine/README.md) (`scout-engine`). One build makes both, and both must
stay in the same directory.

```sh
zig build -Doptimize=safe
zig build test
./zig-out/bin/scout
```

If the window opens without results, check for `scout-engine` beside `scout`.
Run `zig build shots -- zig-out/shots` to render the interface with sample results.
