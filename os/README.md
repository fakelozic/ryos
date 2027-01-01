# RyOS itself

How the desktop and the apps become an operating system: Arch Linux, our packages, and what holds them together. The desktop is
in [Ryokenstein](https://github.com/fakelozic/ryokenstein), and [its notes for whoever keeps it running](https://github.com/fakelozic/ryokenstein/blob/main/MAINTAINING.md)
are the place to begin.

| Where | What |
| --- | --- |
| `packages` | what of Arch is on a RyOS computer |
| `PKGBUILD`, `pack.sh` | our four packages: `ryo-desktop`, `ryo-icons`, `ryo-apps`, `ryo-os` |
| `files` | what the desktop puts into the system: the session, the login screen, the services, the rules for sudo |
| `back` | the way back after a bad update ([BACK.md](BACK.md)) |
| `setup.sh`, `install.sh` | what is the same on a disk and on a stick; putting it on a disk |
| `live`, `box` | the stick; the folder for VirtualBox |
| `vm` | the test machine |
| [`PROGRESS.md`](PROGRESS.md) | what was tried, and what is still open |

## From a change to the test machine

```sh
RYOKENSTEIN/ryo-cage/scripts/ready.sh           # builds the desktop, for PCs since 2013 to 2015 (x86-64-v3)
os/apps.sh                                      # builds the apps
os/pack.sh FOLDER                               # makes the packages
os/vm/machine.py install                        # once: Arch and RyOS on an empty disk
os/vm/machine.py start                          # and `do`, `sh`, `put`, `off`: the top of the file says how
```

Packing needs `desktop-file-utils` and, for the icons, `python3-shapely`. The apps' entries and icons come from their folders in
this repository, never from the computer it is packed on.

## Onto a drive of this computer

`install.sh` runs in Arch's own installation system, on the PC itself or in a virtual machine that is given the whole drive:

```sh
ONTO=/dev/disk/by-id/ata-... WITH="NVIDIA=yes" os/vm/machine.py install os/vm/drive.sh      # EVERYTHING ON IT IS LOST
```

The machine sees that drive and nothing else of the computer. It can't see the graphics card, so `WITH` says which driver;
`install.sh` on the PC itself looks. Name a drive by its place in `by-id`: letters like `sda` change from one start to the next.
A file as large as the drive is good for trying it first (`truncate -s 240G FILE`), with `WITH="PC=real NVIDIA=yes"` and without
`drive.sh` also for `back.sh`. In the end: Secure Boot off, and the drive picked in the PC's start menu.

An update without starting that PC: `vm/update.sh` puts our packages, and nothing else, on a drive that has RyOS already.

```sh
ONTO=/dev/disk/by-id/ata-... os/vm/machine.py install os/vm/update.sh
```

It does what pacman does on the PC itself, so there is a way back afterwards. The files of its people are there only for
reading, and in the end it checks that nothing was written among them. Try it on a stand-in first, which reads the drive and
writes into a file: `qemu-img create -f qcow2 -F raw -b /dev/disk/by-id/ata-... FILE.qcow2`, then `ONTO=FILE.qcow2`, also with
`start` to see the result run.

For an older PC, or a virtual machine that hides what the processor can do (VirtualBox under Windows often does), all three
are run with `CPU=x86_64_v2` before them. What is packed says which it needs (`/usr/lib/ryo/processor`): `install.sh` looks
before it erases anything, and the login screen says it in words.

Whatever is given away is started once on a processor that isn't this one's
(`qemu-system-x86_64 -cpu EPYC-Rome -accel tcg`): a program built for the computer it was made on ends elsewhere at once.

## Rules

- A program with rights of its own (`files/usr/lib/ryo`, `back`) does one thing, checks everything it is told, and is only tried
  in the test machine.
- An update is whole, or it never happened. Nothing of the person's own is changed by one: what they set by hand stays.
- What is started for a session ends with it.
- A new package of Arch gets a line in `packages` or `PKGBUILD` that says what it is for.
