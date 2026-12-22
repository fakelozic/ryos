# Watchtower

What your PC is doing, in one picture and one list. Version 0.0.1: young, but it works.

- **The graph** shows the last minute, 5 or 15 minutes, or hour. Blue is everything together, orange (or pink) is
  one app: the one you picked, or the one that uses most. Click it to see everything as it was at that second,
  even apps that have closed since. The arrow keys step through time, Space goes back to live.
- **Five numbers:** processor, memory, graphics, disk, network. Pick one for its graph and to sort the list by it.
- **The list:** apps with all their processes inside, every process by itself, or as a tree. Choose from 22 columns.
- **Search** finds names, commands and users, and numbers too: `cpu>5`, `mem>1 firefox`, `user:root`.
- **Inspect** (double click, or Enter) shows one app or process from close by: its command line, processes and
  threads, open files, connections, and what Linux counts of it. Its **Control** tab suspends it, resumes it, or gives it
  another priority. A click on a path, an address or the command line copies it.
- **End task** asks an app to close, **Force stop** (right click) ends it at once. Both ask you first. The desktop
  can't be ended from here.
- **Hardware** goes into each of the five: every thread of the processor, what fills the memory, the graphics card's
  engines, the disks' health and space, and which app is connected to where.
- **Services** lists what runs in the background, for the whole PC and for you, and stops or starts it. For the PC's
  own services your desktop asks for your password. What the PC can't do without has no button.
- **Startup** lists the apps that open when you sign in, with a switch for each. Only your own
  `~/.config/autostart` is changed.
- **Export activity as CSV** (in the ⋯ menu) saves every process with all its numbers to your downloads, for a
  spreadsheet: as it is now, or as it was at the second you picked.
- **Resource pressure** shows how often work had to wait for the processor, the memory or a disk.

## Keys

| Key | Does |
|---|---|
| / or Ctrl+F | Search |
| Ctrl+V, Ctrl+C, Ctrl+X | Paste into the search; copy or cut what is selected there |
| 1 to 5 | The five numbers |
| Space | Pause, or go live |
| Left, Right | Step through time; with a row picked, fold or unfold it |
| Up, Down, Page Up, Page Down, Home, End | Move through the list |
| Enter | Inspect the picked row; there, Left and Right go to another tab |
| Delete | End the picked task (asks first) |
| L | Light or dark |
| ? | All of this, in the app |
| Escape | Close what is open, clear the search, go live, let go of the picked row |
| Ctrl+Q, Ctrl+W | Close Watchtower |

## What needs your password

Linux keeps some numbers of other users' processes (root's too) from you: what they do with the disk and the network,
their open files and connections, and some of their memory. It also hides how much power the processor uses. Until you
unlock them they show a dash.

Press **Some numbers are locked** at the bottom, or **Show with password** while inspecting. Your desktop asks for the
password (with `pkexec`); Watchtower never sees it. It then starts itself a second time as a helper without a window.
The helper gives up being root before it reads anything, and keeps only the two rights it needs to look into other
processes. It only reads: nothing is changed or ended through it. It stops when you close Watchtower, and you are asked
again next time.

## What it can't do

- Give an app a higher priority than it has: Linux allows only admins to. A lower one stays until the app is started
  again.
- Slow an app down against other apps with its priority: Linux compares priorities only inside one app.
- Count network use that isn't TCP for each app. What is left over goes to the one app it can belong to, or to
  "System services".
- Each app's part of the graphics card on AMD, and anything of it on Intel. NVIDIA works.

## Build

Zig 0.17.1, Linux with systemd and Wayland. Drawn with [zui](https://github.com/fakelozic/zui).

```sh
scripts/check.sh     # every test, then the app
scripts/install.sh   # for you only: the app, its menu entry and its icon (--uninstall takes them away)
```

`zig build shots -- DIR [NAMES]` draws the window with made-up apps. How it reads things is at the top of
`src/read.zig`.
