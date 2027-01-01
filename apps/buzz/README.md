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
find them in the windows for opening and saving of other apps. Or drag a folder between two places in the sidebar: a line
shows where it will stand. Dragging a pinned folder changes the order. Right-click **Music** or another place you don't
use and choose **Hide**; right-click an empty part of the sidebar to bring hidden places back.

## Tabs, and two folders side by side

**Ctrl+T** opens a tab, and a click with the middle button opens a folder in one. **Ctrl+Shift+T** brings back the tab
closed last, or in a new window the tabs of the last one. **F3** shows a second folder beside the first; **Tab** goes from
one to the other, and files can be dragged across or sent there from their menu.

## Search

**Ctrl+F**, or typing a name, looks in this folder and in all the folders below it, and says where each file lies. Type an
ending such as `.iso` to find files that end so, or choose **Pictures**, **Documents** and so on in the search field.

## Copy several things at once

Jobs for different disks run at the same time; those for one disk wait for each other, which is quicker. Click the dots at
the bottom to see how fast they go, and to pause, stop or start one.

## USB sticks, memory cards and other disks

Drives appear at the bottom of the sidebar as soon as they are plugged in. Click one to open it; a locked one asks for its
password first. Click the eject button in its row, or right-click it and choose **Eject**, before you take it out. Files
writes what is still waiting, waits for a copy that is going there, and says when the drive can be taken out. If another
program still uses the drive, Files names it.

This needs `udisks2`, which most Linux systems have. Without it, Files lists only the drives that are already open.

## Phones

A phone appears there too once it is plugged in, unlocked, and **File transfer** is chosen on it. Click it to see its
files, and copy, move, rename and delete as anywhere else. A few things differ, because a phone isn't a disk:

- It has no trash. Files asks before it deletes, and what is done on a phone can't be undone.
- A file that is on its way to a phone can be stopped, but not paused.
- Its pictures show as icons. Copy them to the computer to see them.
- Other apps can open files from a phone, but can't save there.

This needs `gvfs` and `gvfs-mtp`. Cameras and iPhones may work with `gvfs-gphoto2` and `gvfs-afc`; nobody has tried yet.

## Zip files and other archives

Open a zip file and it shows like a folder: go into what is in it, search, and drag or copy out only what you need, or
press **Extract** for what is selected, or for everything. It lands beside the archive. Many loose things get a folder of
their own, nothing that is there is written over, and **Ctrl+Z** takes it back. **Extract here** in the right-click menu
does the same without going in, and **Compress** makes a zip file of what is selected.

- Zip, 7z, RAR, tar with any of its endings, and single `.gz`, `.xz`, `.bz2` and `.zst` files can be read.
- A zip file with a password asks for it. 7z and RAR files with one can't be read.
- A file opened inside an archive is a copy that can't be changed, and goes away after a day. Extract it to work on it.
- An archive can't be changed. Other apps can't take files straight out of one: extract them first.
- From a damaged one comes what is still whole, and Files says what was missing.

Archives come from anywhere, so they are read as pictures are: by `libarchive` in a process of its own that can open
nothing, write nothing and reach no network. What it says is only a wish: no name in an archive leads out of the folder
it is unpacked to, also not by a link that came with it.

## Rename many files

Select several files and press **F2**. What you type becomes the name of each, with a number behind it where they would be
the same. **Number**, **Date taken** and **Old name** put those into the names, **Replace** changes a part of them. The new
names stand beside the old ones before anything happens, a name that is taken is never used, and **Ctrl+Z** undoes it all.

## Open and save in other apps

On RyOS, Files is also the window in which other apps open and save: it belongs to the app that asked, stays in front of
it, and starts where a file was chosen last unless the app names a folder. Behind it is `buzz --portal`, which D-Bus starts
when an app asks ([the service files](packaging)) and which leaves half a minute later. It speaks the interface that every
desktop has for this, `org.freedesktop.impl.portal.FileChooser`, and shows a file in its folder for apps that ask for that
(`org.freedesktop.FileManager1`). Apps made with Qt still bring a window of their own.

## Files used lately

A file you open, here or in the window in which other apps open files, goes on the list all Linux desktops share,
`~/.local/share/recently-used.xbel`, with the app that got it. So the dock can offer it in that app's menu.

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
| Rename the selection, one or many | F2 |
| Open, close or bring back a tab | Ctrl+T, Ctrl+W, Ctrl+Shift+T |
| Go to the next tab, or to the first, second… | Ctrl+Tab, Alt+1, Alt+2… |
| Show two folders, and go to the other one | F3, Tab |
| Copy the selected path | Ctrl+Shift+C |
| Undo or redo a supported operation | Ctrl+Z, Ctrl+Shift+Z |
| Refresh the folder | F5 |

While you type a search, the arrows, Home, End, Delete, Ctrl+A, Ctrl+Z and the like edit its
words. Click a file or press Down to choose one, and the keys work on files again. A search
finds names in any word order and without their accents: `ecole` finds `École.txt`.

To review the Details window without launching the desktop, run
`zig build shots -- zig-out/shots details-`. The [scene generator](src/shots.zig)
renders sample selections in both themes at two display scales.

`zig build speed -Doptimize=safe` says how long a scroll, a move of the pointer and a click take at
full HD and 4K, and how much of the window they draw. The window draws only what is new:
[scene.zig](src/scene.zig) writes down what it shows, in parts, and zui compares them with the last ones.
