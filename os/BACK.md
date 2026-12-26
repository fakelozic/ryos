# The way back after a bad update

Before pacman changes anything, RyOS remembers how it is. If the update was bad, the person picks a row in Settings, or a
line in the start menu, and has the old system again. Their files stay as they are. If RyOS doesn't start any more, nobody
has to do anything: the older kernel is tried by itself, and if that doesn't help, RyOS goes back by itself.

It is one package, `ryo-os`, and one program in it: [`ryo-back`](back/usr/bin/ryo-back). What does the work is proven:
btrfs makes the snapshots, Snapper keeps the list of them, systemd-boot counts the tries.

    ryo-back take [WORDS]   remember RyOS as it is now
    ryo-back list           what can be gone back to
    ryo-back go NUMBER      go back to that; it is there after the next start
    ryo-back stay           no, don't: as long as RyOS wasn't started since
    ryo-back drop NUMBER    forget that one

## The one difficulty

Kernels lie on the start partition. It is FAT, so no snapshot has it. An old system with the new kernel has no modules
for it: no network, no graphics. So each snapshot brings its kernels along, in `/boot/ryos`, under the sum of what is in
them; ten snapshots with the same kernel need it once. openSUSE does the same (`sdbootutil`), and so does
`limine-snapper-sync`. We read both. Neither fits here: the first is ten thousand lines for openSUSE's own layout, the
second needs another boot loader and Java to build.

## Where things lie

| Place | What |
|---|---|
| `@` or `@20261226-101500` | the system. Its name is in the start entry and nowhere else |
| `@snapshots` | the snapshots, Snapper's own order: `/.snapshots/12/snapshot` |
| `@home`, `@log`, `@pkg` | in no snapshot: files, the journal, downloaded packages |
| `/var/lib/flatpak`, `docker`, `containers`, `libvirt` | subvolumes inside the system: in no snapshot either, and they move along |
| `/boot/loader/entries/ryos.conf`, `ryos-lts.conf` | what starts, and the older kernel |
| `/boot/loader/entries/ryos-back-12.conf` | "Go back to 26 December, 14:02" |
| `/boot/ryos/12.kernels` | which kernels belong to snapshot 12 |
| `/var/log/ryo/history` | a line for each update and each time somebody went back |
| `/run/ryo/back` | the list again, for programs without rights |

## An update

1. `00-ryo-back.hook`, before pacman begins: a snapshot, its kernels, its line in the start menu.
2. `95-ryo-back.hook`, after the kernels are written: each line of the start menu gets a number of tries in its name. RyOS
   has two (`ryos+2.conf`), the older kernel one, each snapshot one. The boot loader takes one off at each start.
3. The next start. `ryo-back-early` gives the start menu ten seconds, for the start after this one.
4. The login screen or the desktop is on the screen. `ryo-cage` leaves a file, `ryo-back-good` sees it, systemd gives the
   line its plain name back, and `ryo-back-proven` does so with the others and hides the start menu again.

If something is broken, step 4 never comes, and the boot loader takes the first line that has tries left:

| Start | What is tried |
|---|---|
| 1, 2 | RyOS as it is after the update |
| 3 | the same with the older kernel. If that works, the new one is left alone until there is a newer one |
| 4 | RyOS as it was before the update, then the one before that, and so on |

What happened is said once on the desktop. A kernel that can't go on starts again after ten seconds (`panic=10`). If the
screen only stays black, the person turns the computer off and on, as they would anyway: an own restart could hit somebody
who is working over the network. A computer without a screen counts as started. At any other time a key held down while the
computer starts shows the menu, if its firmware lets the keyboard in that early.

## Going back

The snapshot becomes a new subvolume beside the one in use. Then one file gets a new name, `ryos.conf`, and that is the
moment: before it the old way starts, after it the new one, never something in between. All that is left to do comes
after the first good start and may be broken off and done again: the kernels take their usual names, and the subvolume
that was left is deleted. What was before is a snapshot too, so going back can be taken back.

The system we go back to has two tries as well. If it doesn't start, the older kernel starts what was there before, and
everything is as if nobody had gone back. An update that comes before the restart does the same.

A line of the start menu starts the old system only for reading, does the same, and starts again. That way it needs
nothing from the system that is broken.

## Rules

- Eight snapshots that RyOS took by itself are kept, and the last four that a person took.
- When the disk or the start partition gets full, the oldest ones of updates go first; the last one stays.
- Without a snapshot an update still goes on, and says so: on a full disk pacman is what makes room.
- What goes back is all of the system: also passwords, known Wi-Fi networks and the settings in `/etc`.

## Trying it

    os/vm/machine.py install
    os/vm/machine.py start
    os/vm/back.sh os/vm/machine.py

goes back and forward, from the system and from the menu, breaks the new kernel, then both, goes back to something broken,
fills the start partition and cuts the work off in the middle.
