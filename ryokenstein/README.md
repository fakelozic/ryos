# Ryokenstein

Ryokenstein is the desktop of RyOS, as Plasma, GNOME and Cinnamon are desktops of other systems. It is one desktop made
of our own parts, written in Zig:

| Part | What it is |
| --- | --- |
| [ryo-cage](ryo-cage/README.md) | The Wayland compositor: windows, snapping, workspaces, motion, the mouse and the keys, screenshots, older X11 apps. What KWin and Mutter are elsewhere. |
| [ryo-style](ryo-style/glow/README.md) | The shell: panel, dock, app launcher, notifications, clipboard history, questions and Settings. The first design is called Glow. |

Apps see only the protocols and services every Linux desktop has. What works in KDE or GNOME is meant to work here.

It is being built and changes every day. Daily use isn't advised yet: there is no lock screen and only one monitor
([what is missing](ryo-cage/README.md#not-there-yet)).

## Build and look at it

Zig 0.17.1. This builds both parts and puts them into `ryo-cage/out/real`:

```sh
cd ryo-cage
scripts/ready.sh
```

[`ryo-cage/README.md`](ryo-cage/README.md) shows how to run it unseen, in memory, or on a text screen.
[`os`](../os/PROGRESS.md) installs all of RyOS on Arch Linux in a virtual machine.
