# RyOS on Arch in a virtual machine: where it stands (2026-12-24)

`os/vm/machine.py install` puts Arch and RyOS on an empty disk in about a minute; `start [gl]`, `do`, `sh`, `me`, `put`
and `off` do the rest. It uses the Arch ISO that is already there and keeps the packages. It starts in 4.8 s and uses
about 470 MB.

Tried and good: panel, dock and launcher in both layouts, light and dark, every page of Settings, Ghostty, Firefox, X11
apps, the screenshot bar, notifications, the open-file window, a password for root (right, wrong, cancelled), the time
zone, log out, restart, shut down, light sleep, an app that eats all memory, the graphics card (`start gl`).

## Going back after a bad update (2026-12-26)

A snapshot before each update, a second kernel, a version number, and RyOS that goes back by itself when nothing starts any
more: [BACK.md](BACK.md). `os/vm/back.sh` tries all of it on a machine that was just installed.

## On a drive (2026-12-27)

`install.sh` brings what a real PC needs: firmware, the processor's updates, NVIDIA's open driver for both kernels, and a start
image that knows every usual disk. Tried on a file as large as the drive. With NVIDIA's driver the start images take 220 MB for
each version that is kept, so the start partition is 4 GiB on disks of 100 GB and more. Sleep needs nothing of its own: the open
driver keeps the card's memory by itself.

| What | Why |
| --- | --- |
| On a nearly full start partition every way back was lost | the new copy counted as good before its kernels were saved, and the older ones made room for it: `oldest` in `ryo-back` |
| System Monitor, Clock and Search offered "New window" | their entries came from the computer it was packed on, and were old: `pack.sh` takes them from `apps/*/packaging` |

## On a stick

`os/live/` makes an image that starts RyOS from a USB stick on any PC with UEFI and Secure Boot off, NVIDIA's driver
included. `os/setup.sh` and `os/packages` are the same for the stick and for a disk.

    ryo-cage/scripts/ready.sh; os/apps.sh             # the desktop (in its own repository) and the apps, for any PC
    os/pack.sh ryo                                    # our packages, on this computer
    ZONE=Asia/Tokyo os/live/build.sh ryo FOLDER       # as root, on Arch with `archiso` (the test machine)
    os/live/write.sh IMAGE /dev/STICK                 # as root; ERASES the stick
    os/vm/machine.py stick FILE                       # starts a file that write.sh wrote on, without any disk

It lives in memory and opens no drive of the PC by itself. Whoever starts it is logged in as "ryo", password "ryo".
"RyOS without the graphics driver" is for a card whose driver doesn't start. The stick keeps a log of every start in a
part of its own, `RYOS_LOGS`: the journal, every crash, which PC it was, and each minute what the programs use. A hard cut
loses at most the last five seconds of it (measured).

## For somebody else, in VirtualBox (2026-12-26)

`os/box/` makes a folder to give away: `RyOS.ova`, which VirtualBox opens with a double click, a letter, and a prompt for the
assistant that sets it up on the other computer.

    RYO_VM=FOLDER os/vm/machine.py install os/box/install.sh    # FOLDER needs arch.iso, as for the test machine
    os/box/make.py FOLDER/ryos.qcow2 GIFT                       # the disk must never have been started

It has no way in for us, no photos, UTC as its time zone and a name of its own at the first start. Tried in VirtualBox 7.2.24
under Arch, by following the prompt: import, start, the time zone from outside, every app, the internet, copying into it, and
the size of the window at login. Not tried: a computer with Windows, sound, and copying out of it.

- The first one stayed black on a Ryzen 3700X: Zig builds for the processor it runs on, ours has instructions that one lacks
  (GFNI), and the login screen ended with "illegal instruction". What is packed was then built for x86-64-v2, and
  since 1 January 2027 for x86-64-v3, unless `CPU=x86_64_v2` is said (the folder for a friend needs that); `pack.sh` refuses
  anything that can do more. A virtual machine on the same computer never shows this; an imitated
  processor does: `qemu-system-x86_64 -accel tcg -cpu EPYC-Rome`.
- VirtualBox's own start of its helpers takes RyOS for X11, because X11 apps can run in it. Then nothing that is copied outside
  arrives. The person's own autostart file says `--session-type wayland`.
- Asleep, no key wakes it, only the power button. So it can't sleep, and that button turns it off.
- The start image holds only the drivers of the machine it is made in: `box.conf` adds the disks of other virtual machines.

## What broke, and is fixed

| What | Why |
| --- | --- |
| Programs that need root got no answer | there was no polkit agent: `polkit.zig` |
| Apps in `/etc/xdg/autostart` never started | only the person's own folder was read |
| Ghostty and Firefox had only a close button | GNOME's default; `90_ryo.gschema.override` |
| The open-file window was white in dark mode | GTK 3's dark theme is a package of its own: `gnome-themes-extra` |
| It had an empty tile in the dock | it hangs on its app's window over `xdg-foreign`, which was missing |
| The portal had no `Inhibit.CreateMonitor` | written |
| Photos said "Firefox" in Settings | `*-mimeapps.list` of the desktop wasn't read |
| The panel's clock kept the old time zone for up to a minute | it follows `/etc/localtime` now |
| What the desktop and the apps said was lost | it went to the text screen behind the desktop; now into the journal: `journalctl -t ryokenstein` |
| One app that ate all memory took the terminal with it | apps go first (`oom_score_adj`), `DefaultOOMPolicy=continue`, zram |
| With Mesa's driver (Intel, AMD, virtual machines) glass wasn't soft, and a small picture could get lost | a copy within one picture, which only NVIDIA allows: `frost.zig`; the tests run with Mesa too now |
| After an update of Arch's `filesystem` the system was called Arch again | that package owns the link `/etc/os-release`; `00-ryo-os.conf` puts it back, and is read before `etc.conf` |
| Now and then a folder with a subvolume stayed behind when going back | systemd-tmpfiles made an empty one in its place at the same moment; `ryo-back-early` runs before it |
| Qt and KDE apps looked like those of twenty years ago | without a desktop they know they draw with Qt's own old style: Breeze, dressed by the panel (`qt.zig`), and KDE's own switch for it in `session` |
| Their menu bars kept the old colours when light and dark changed | KDE's library reads its files once; the panel tells it to read them again (HACKS.md) |
| GTK's window opened and saved files, not Files | nothing said that Files can: `buzz.portal`, its D-Bus services, and a line in `ryokenstein-portals.conf` |

## Not checked here

- Deep sleep: this virtual machine hangs on waking, also without RyOS. Light sleep works.
- A real screen, a real graphics card with this installation, sound that is heard, Wi-Fi, Bluetooth.

## Noted

- Qt apps of Arch open and save in Qt's own window, dressed in our colours. Qt has a part that asks the desktop instead
  (`QT_QPA_PLATFORMTHEME=xdgdesktopportal`), but it takes the place of the one that knows our colours, unless `DESKTOP_SESSION`
  says "kde". Chromium reads that too, and would look for its passwords in KDE's wallet. Firefox, Chromium, GTK apps and
  whatever runs in a sandbox show ours.
- Files shows "Desktop" with a file's icon. Settings counts the disk in GB, Watchtower in GiB.
- Glass is only there with `start gl`. QEMU can take no picture then: Shift + Print does, in RyOS itself.
- The test installation has no firmware and no NVIDIA driver, unless `WITH` says so.
