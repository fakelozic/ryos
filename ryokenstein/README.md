# Ryokenstein

Ryokenstein is the desktop of RyOS, as Plasma, GNOME and Cinnamon are desktops of other systems. It is written in Zig,
and has two sides: the machinery, and how it looks.

| Side | What it is |
| --- | --- |
| [ryo-cage](ryo-cage/README.md) | The machinery. The Wayland compositor: windows, snapping, workspaces, motion, the mouse and the keys, screenshots, older X11 apps. What KWin and Mutter are elsewhere. And beside it [the parts](ryo-cage/parts/README.md): small programs with one job each, such as sound. |
| [ryo-style](ryo-style/glow/README.md) | The shell, what Plasma is elsewhere: panel, dock, app launcher, notifications, clipboard history, questions and Settings. It draws, and asks the machinery. The first design is called Glow; another can take its place. |

The split is new. Sound and the apps in the background are parts already; messages, the clipboard, the network and the rest are
still inside Glow and move out one by one.

Apps see only the protocols and services every Linux desktop has. What works in KDE or GNOME is meant to work here.

It is being built and changes every day. Daily use isn't advised yet: there is no lock screen and only one monitor
([what is missing](ryo-cage/README.md#not-there-yet)).

## Build and look at it

Zig 0.17.1. This builds all of it and puts it into `ryo-cage/out/real`:

```sh
cd ryo-cage
scripts/ready.sh
```

[`ryo-cage/README.md`](ryo-cage/README.md) shows how to run it unseen, in memory, or on a text screen.
[`os`](../os/PROGRESS.md) installs all of RyOS on Arch Linux in a virtual machine.
