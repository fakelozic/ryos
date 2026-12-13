# glance

A small picture viewer for Wayland, in Zig on [zui](https://github.com/fakelozic/zui). The window is the picture.

PNG, JPEG, WebP and GIF (moving ones too). The first three go through the system's libpng, libjpeg-turbo
and libwebp, loaded only when a file needs them. On Fedora those are the packages `libpng`, `turbojpeg` and
`libwebp`: `libjpeg-turbo` alone lacks the TurboJPEG library glance uses. libxkbcommon, loaded at start if it
is there, tells which keys type + and −; without it they are where US keyboards have them.

| | |
|---|---|
| → ← Space Backspace, side buttons, the window's left and right edge | next, previous picture in the folder |
| Home End | first, last |
| wheel, + − (the keys that type them on your layout, and the keypad), with or without Ctrl | zoom |
| double-click, 1 / 0 (Ctrl+0 too) | 100 % / fit |
| drag | pan when zoomed in, else move the window |
| R, Shift+R | turn (the file stays as it is) |
| F, F11, Enter | fullscreen |
| I | keep the caption |
| Esc, Q | close |

    zig build -Doptimize=safe    # zig-out/bin/glance
    zig build test
