# Buzz

Buzz is the RyOS file manager. Look for **Files** in the app menu. Open a folder,
type part of a name to narrow the list, then press **Space** to preview a match or
**Enter** to open it.

## Build and run

Use Zig 0.17.1 on Linux with Wayland. Build from this directory in a full RyOS
checkout. Buzz imports [Glance's image decoder](../glance/src/decode.zig) for
thumbnails and runs it in a separate, restricted process. Moving, copying and the
Trash are in [apps/shared](../shared/root.zig), which Folio uses too.

```sh
zig build -Doptimize=safe
zig build test
./zig-out/bin/buzz .
```

If `buzz` is on your PATH, you can also start it from a terminal.

| Command | Result |
|---|---|
| `buzz` | Open your home folder. |
| `buzz ~/Pictures ~/Downloads` | Open each folder in its own window. |
| `buzz report.pdf` | Open the file with its associated application. |
| `buzz --pick report.pdf` | Select the file in its parent folder without opening it. This works for folders too. |

If you pass an executable program on the command line, Buzz shows it in its folder
instead of running it.

Click a file or folder once to select it, and twice to open it. In the sidebar and the path, one click is enough.

Right-click a folder and choose **Pin** to keep it in the sidebar, or **Unpin** to take it out again. RyOS shows the
pinned folders in its app menu too. They are the bookmarks of GTK apps (`~/.config/gtk-3.0/bookmarks`), so you also
find them in the windows for opening and saving of other apps.

## Open and save in other apps

On RyOS, Files is also the window in which other apps open and save: it belongs to the app that asked, stays in front of
it, and starts where a file was chosen last unless the app names a folder. Behind it is `buzz --portal`, which D-Bus starts
when an app asks ([the service files](packaging)) and which leaves half a minute later. It speaks the interface that every
desktop has for this, `org.freedesktop.impl.portal.FileChooser`, and shows a file in its folder for apps that ask for that
(`org.freedesktop.FileManager1`). Apps made with Qt still bring a window of their own.

## Inspect files and folders

Select one or more items and press **Alt+Enter**. With nothing selected in a regular
folder, Details shows the folder itself. The window stays open while you browse.

- **General** shows the location, dates, size and space used on disk. For a folder,
  wait for the scan to finish to see a breakdown by file type. For a photo, expand
  **Metadata** to see the available camera information. For a symbolic link, use
  **Show target details** to inspect the item it points to.
- **Permissions** shows access for the owner, group and everyone else. Changes take
  effect immediately. Use **Undo** to reverse the last change. Changing a folder's
  permissions leaves its contents alone until you choose **Apply to everything inside**.
- **Linux** shows the MIME type, inode, mount, access list and other file system
  information. Hover over a row for an explanation. For a regular file, choose
  **Calculate** beside **SHA-256**, then **Copy** to copy the checksum.

Some fields depend on local tools. Buzz uses `ffprobe` for audio and video details
and checks `rpm`, `pacman` or `dpkg` for the package that supplied a file.

## Keyboard shortcuts

| Task | Keys |
|---|---|
| Go back, forward or up one folder | Alt+Left, Alt+Right, Alt+Up |
| Enter a path or search the current folder | Ctrl+L, Ctrl+F |
| Show or hide hidden files | Ctrl+H |
| Show or hide the sidebar or side panes | F9 |
| Use a list or grid when columns are hidden | Ctrl+1, Ctrl+2 |
| Toggle the preview pane in Places | F11 |
| Open a new window or create a folder | Ctrl+N, Ctrl+Shift+N |
| Rename the selection | F2 |
| Copy the selected path | Ctrl+Shift+C |
| Undo or redo a supported operation | Ctrl+Z, Ctrl+Shift+Z |
| Refresh the folder | F5 |

While you type a search, the arrows, Home, End, Delete, Ctrl+A, Ctrl+Z and the like edit its
words. Click a file or press Down to choose one, and the keys work on files again. A search
finds names in any word order and without their accents: `ecole` finds `École.txt`.

To review the Details window without launching the desktop, run
`zig build shots -- zig-out/shots details-`. The [scene generator](src/shots.zig)
renders sample selections in both themes at two display scales.
