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

## The principle

A change of the system is whole, or it never happened. And RyOS starts nothing by itself of which nobody knows that it is
whole. So RyOS is in one of three states:

| State | What it means | What the start menu may take by itself, in this order |
|---|---|---|
| `trusted` | it has started well, and no package changed since | RyOS |
| `changing` | pacman is at work, or was cut off | the newest good snapshot |
| `new` | all of the change is there, but it has never started | RyOS (twice), RyOS with the older kernel (once), the newest good snapshot, the one before that |

A snapshot is *good* when RyOS was `trusted` while it was taken. Snapper marks it `important` and keeps two of those,
which is as many as the start tries by itself; of the others, taken between two updates or of something broken, it keeps one. RyOS never goes back to one of the others
by itself, but a person can.

The state is in the names of the start entries, because systemd-boot reads nothing else: `ryos+2.conf` may be tried twice,
`ryos+0.conf` never by itself, `ryos.conf` is trusted. The boot loader takes one off at each start, before anything of
RyOS runs. So it works however broken RyOS is.

## A change of packages

1. pacman has downloaded and checked all it can. `00-ryo-back-update.hook` (or `-install`, `-remove`) takes a snapshot, with
   its kernels, and makes the state `changing`. Only then pacman writes. A cut at any moment from here on starts the
   snapshot, which puts itself in the place of what is half.
2. `zz-ryo-back.hook` is the last of all hooks. pacman runs those only when everything went through. The disk is written
   first, then the state is `new`.
3. The next start. `ryo-back-early` gives the start menu ten seconds, for the start after this one.
4. The login screen or the desktop is on the screen. `ryo-cage` leaves a file, `ryo-back-good` sees it, and
   `ryo-back-proven` makes the state `trusted`.

If something is broken, step 4 never comes, and the table above goes on by itself. What happened is said once on the
desktop. If the older kernel works, the new one is left alone until there is a newer one. For that a start that doesn't work
must end by itself, and each way it can fail has its own:

| What fails | Who starts the computer again |
|---|---|
| the kernel | the kernel, after ten seconds (`panic=10`) |
| systemd itself | systemd, after ten seconds (`systemd.crash_action=reboot`) |
| systemd gives up ("emergency mode"), in the first small system or on the disk | `ryo-back-next.service`, after ten seconds, as long as there is a try left |
| the login screen, or nothing is on the screen after 100 seconds | `ryo-back-good.service`, unless somebody is logged in over the network |

Whoever turns it off and on before that gets the same. A computer without a screen counts as started. At any other time a
key held down while the computer starts shows the menu, if its firmware lets the keyboard in that early.

pacman's own lock is a file. While the computer starts no pacman runs, so one that is there then comes from a cut or from
the snapshot, and systemd-tmpfiles removes it.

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

- Kept are the last two good ones that RyOS took by itself, one other, and the last four that a person took. It was eight and
  four until 2026-12-27: nobody goes back that far, and a list of nine old versions looks like something forgotten.
- When the disk or the start partition gets full, the oldest ones go first; the newest good one stays.
- What is half, or didn't start, is kept when that is possible. When it isn't, that doesn't stop the way back.
- While pacman is at work nobody takes a snapshot or goes back.
- Without a snapshot an update still goes on, and says so: on a full disk pacman is what makes room.
- One app that is broken doesn't make RyOS go back: it starts well. That is for the person, in Settings.
- What goes back is all of the system: also passwords, known Wi-Fi networks and the settings in `/etc`.

## What it doesn't do

- **A start that hangs** and neither goes on nor stops, as with a file of systemd that isn't a program any more: nobody is
  left who could end it. The person turns the computer off and on; each time counts as a try.
- **A desktop that breaks after the login screen.** The start counts as good when the login screen is there. The way back is
  the start menu, or `sudo ryo-back go` on a text screen.
- **A graphics driver that breaks** doesn't stop RyOS: the processor draws. Nobody says so yet.
- Flatpak apps and the person's files are never taken back.
- The QR code of a kernel that can't go on is on the screen for ten seconds only, too short to scan it.

## Trying it

    os/vm/machine.py install
    os/vm/machine.py start
    os/vm/back.sh os/vm/machine.py

goes back and forward, from the system and from the menu, breaks the new kernel, then both, lets a start give up, goes
back to something broken, fills the start partition and cuts the work off in the middle. Then it installs packages with a broken file in them (an
app, the desktop, the graphics driver, glibc, systemd, a kernel without its modules), packages that pacman refuses, and
turns the machine off while pacman writes.
