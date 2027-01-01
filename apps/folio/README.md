# folio

An editor for notes in Markdown and plain text, with Vim keys, on
[zui](https://github.com/fakelozic/zui). Open a folder, write, find a word in any note, read the note
without its signs. Wayland, one small program, no background process, nothing leaves your computer.

    folio              the folder used last, as it was left
    folio FOLDER       a folder of notes
    folio FILE...      files; one that doesn't exist yet is created when you save

## Keys

`F1` in the window shows them. The most used:

| | |
|---|---|
| `i a o`, `Esc`, `v V` | write, stop, select |
| `h j k l w b e 0 $ gg G f t % { }` | move, with counts |
| `d c y` with a motion or `iw aw i" i( ip`, `p`, `u`, `Ctrl R`, `.` | change text, undo, repeat |
| `g-` `g+` | every state the text was in, one after the other, also what was undone before you wrote something else |
| `/ ? n N *` | find in the note |
| `Ctrl P` | find notes, words and `#tags` in the folder |
| `Alt R` | read and write. Reading: `Tab` and `Enter` for links, `Esc` goes back |
| `Alt B` `Alt I` `Alt C` `Alt X` | bold, italic, code, task |
| `Alt #` | insert a tag |
| `Ctrl O`, `Ctrl B`, `Ctrl Tab` | open, the files at the side, next tab |
| `Alt 1` to `Alt 8`, `Alt 9` | that tab, the last one |
| `Alt N`, `Ctrl S`, `:q` | new note, save, close the tab. A double click on the empty part of the files makes a new note too |
| `Alt J`, `Alt T`, `Alt Z` | font of this file, theme, only the text |

Commands: `:w :q :wq :x :wa :qa :wqa :e :new :bn :bp :rename :trash :export :font :colo :tag :set nu :noh :Zen :Ex
:Files :help`, with `!` where Vim has it. Not here: macros, marks, mappings, `:s`, splits, plugins.

The first time it is dark or light as your desktop is. A theme you choose stays; "Same as system" in the list goes back.

The menu (`⋯`) turns the Vim keys off. Then it is an ordinary editor: `Ctrl C X V Z A`, Shift to select.

`d` and `y` keep text inside folio, as Neovim does. `"+y`, `"+p`, `Ctrl C` and `Ctrl V` use the clipboard
other apps have.

## Your text

- A file you open goes on the list of files used lately that all Linux desktops share (`~/.local/share/recently-used.xbel`).
- A new note (`+` or `Alt N`) opens at once. It asks for a name only when you save it.
- `:trash`, or a right click on a file in the list, moves it to the Trash, the one every other program uses. For a few
  seconds "Undo" (or `Ctrl Z`) brings it back; later, Files does. A note you never saved is saved there too.
- `.md` or `.txt`: chosen beside the name when you save a new note (a click, `Tab`, or type it), and the line below
  shows the file you will get. The next new note is saved like the last one. To have every note begin as `.md`, or
  every one as `.txt`, choose it under "New notes as…" in the menu.
- Close the window whenever you like: what isn't saved is in its tab again the next time, new notes too.
  Folio asks only when another program changed the file, or when it can't keep a copy.
- Closing the tab of a new note saves it in the open folder, named after its first line. The tab of a file with
  unsaved changes asks. `:q!` throws them away.
- A save writes a new file beside the old one and swaps them, so the old text is there until the new one is
  whole. Line ends, a byte mark and permissions stay as they were.
- What isn't saved yet is copied a second after you type it (a little later for very big files) to
  `~/.local/state/folio/recovery`. After a crash, too, it is back when you open folio again.
- When another program changes a file you have open, folio loads it. If you changed it too, folio says so, and
  a save asks which text to keep.
- Settings and open tabs are in `~/.local/state/folio`, never in your folder.
- A link to a page opens in your browser, after a question. folio itself never goes on the net: pictures in a
  note are shown as they are written.

## What it doesn't do

- Only `.md`, `.markdown` and `.txt` files, UTF-8, up to 64 MiB each.
- Arabic, Hebrew and Indic text is kept safe, but not shaped or drawn from right to left. Characters the
  fonts don't have (Chinese, for one) show as boxes and are saved as they were.
- Emoji need a colour font of the newer kind (COLRv1), as Fedora has. Without one they show as boxes.
- Input methods that compose text in a window of their own don't work yet.
- Lines of several megabytes work, but slowly.

## Build

Zig 0.17.1. libxkbcommon and a Wayland compositor at run time.

    zig build -Doptimize=safe        # zig-out/bin/folio
    zig build test
    scripts/check.sh                 # everything: tests, replays from a real Neovim, hidden windows

`packaging/` has the desktop entry and the icon, `folio.svg`: one drawing for every size.
The fonts and their licences are listed in [assets/fonts](assets/fonts/README.md); `folio --licenses`
prints them. How it is built, and why: [PLAN.md](PLAN.md). The code is GPL-3.0.
