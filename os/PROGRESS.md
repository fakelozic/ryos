# RyOS on Arch in a virtual machine: where it stands (2026-12-24)

`os/vm/machine.py install` puts Arch and RyOS on an empty disk in about a minute; `start [gl]`, `do`, `sh`, `me`, `put`
and `off` do the rest. It uses the Arch ISO that is already there and keeps the packages. It starts in 4.8 s and uses
about 470 MB.

Tried and good: panel, dock and launcher in both layouts, light and dark, every page of Settings, Ghostty, Firefox, X11
apps, the screenshot bar, notifications, the open-file window, a password for root (right, wrong, cancelled), the time
zone, log out, restart, shut down, light sleep, an app that eats all memory, the graphics card (`start gl`).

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
| One app that ate all memory took the terminal with it | apps go first (`oom_score_adj`), `DefaultOOMPolicy=continue`, zram |
| With Mesa's driver (Intel, AMD, virtual machines) glass wasn't soft, and a small picture could get lost | a copy within one picture, which only NVIDIA allows: `frost.zig`; the tests run with Mesa too now |

## Not checked here

- Deep sleep: this virtual machine hangs on waking, also without RyOS. Light sleep works.
- A real screen, a real graphics card with this installation, sound that is heard, Wi-Fi, Bluetooth.

## Noted

- Files shows "Desktop" with a file's icon. Settings counts the disk in GB, Watchtower in GiB.
- With `start gl` Ghostty does not open: the virtual card has OpenGL 4.2, Ghostty needs 4.3. Without `gl` it does.
- Left out of the test installation: `linux-firmware`, fonts for Chinese, Japanese and Korean.
