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

## On a stick

`os/live/` makes an image that starts RyOS from a USB stick on any PC with UEFI and Secure Boot off, NVIDIA's driver
included. `os/setup.sh` and `os/packages` are the same for the stick and for a disk.

    os/pack.sh ryo                                    # our packages, on this computer
    ZONE=Asia/Tokyo os/live/build.sh ryo FOLDER       # as root, on Arch with `archiso` (the test machine)
    os/live/write.sh IMAGE /dev/STICK                 # as root; ERASES the stick
    os/vm/machine.py stick FILE                       # starts a file that write.sh wrote on, without any disk

It lives in memory and opens no drive of the PC by itself. Whoever starts it is logged in as "ryo", password "ryo".
"RyOS without the graphics driver" is for a card whose driver doesn't start. The stick keeps a log of every start in a
part of its own, `RYOS_LOGS`: the journal, every crash, which PC it was, and each minute what the programs use. A hard cut
loses at most the last five seconds of it (measured).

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

## Not checked here

- Deep sleep: this virtual machine hangs on waking, also without RyOS. Light sleep works.
- A real screen, a real graphics card with this installation, sound that is heard, Wi-Fi, Bluetooth.

## Noted

- Files shows "Desktop" with a file's icon. Settings counts the disk in GB, Watchtower in GiB.
- With `start gl` Ghostty does not open: the virtual card has OpenGL 4.2, Ghostty needs 4.3. Without `gl` it does.
- Left out of the test installation: `linux-firmware`, fonts for Chinese, Japanese and Korean.
- `install.sh` puts no NVIDIA driver on the disk yet (the stick has it). When it does, the second kernel needs its own:
  `nvidia-open-lts` beside `nvidia-open`.
