# Watchtower

What your PC is doing, in plain words and one picture. Alpha.

- **One line at the top** says it: all calm, an app is working hard, memory is nearly full, or it is too hot.
- **The glow** is the last minute. Blue is everything together, pink is the app you look at. Point at it to
  read any second; it holds still while you do.
- **Five tabs:** processor, memory, graphics, disk, internet.
- **The list:** apps with their own icon and all their processes inside, or every process by itself, with what
  each does, its process ID and when it started.
- **Close** asks an app to close, **Force stop** ends it at once. Both ask you first. The desktop and the
  background work can't be closed from here.

## Keys

| Key | Does |
|---|---|
| 1 to 5 | The tabs |
| Up, Down | Pick an app or a process |
| Right, Left | Show or hide an app's processes |
| A | Apps or all processes |
| Delete | Close the picked one (asks first) |
| Enter, Escape | Yes, no |
| L | Light or dark, until you close the window |
| Ctrl+Q, Ctrl+W | Close Watchtower |

## What it can't do yet

- Internet for each app: Linux only gives the total.
- The names of the websites in a browser: Linux doesn't know them.
- Each app's part of the graphics card on AMD, and anything of it on Intel. NVIDIA works.

## Build

Zig 0.17.1, Linux with systemd and Wayland. Drawn with [zui](https://github.com/fakelozic/zui).

```sh
scripts/check.sh     # every test, then the app
scripts/install.sh   # for you only: the app, its menu entry and its icon (--uninstall takes them away)
```

`zig build shots -- DIR [NAMES]` draws the window with made-up apps. How it reads things is at the top of
`src/read.zig`.
