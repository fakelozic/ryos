# Glance

Glance is a Wayland image viewer for PNG, JPEG, WebP and GIF, including animated GIFs.
Open a picture from your file manager or pass its path to `glance`. Use the arrow keys
to browse other pictures in the same folder.

## Build and run

From this directory, use Zig 0.17.1 on Linux.

```sh
zig build -Doptimize=safe
zig build test
./zig-out/bin/glance /path/to/picture.jpg
```

Glance loads image libraries as needed. On Fedora, install `libpng`, `turbojpeg`
and `libwebp`. If PNGs open but JPEGs fail, check for `turbojpeg` specifically.
The `libjpeg-turbo` package alone lacks the TurboJPEG library Glance uses.

The picture you open goes on the list of files used lately that all Linux desktops share. Those you leaf through don't.

## Controls

| Action | Keys or pointer |
|---|---|
| Next or previous picture | Right or Left, Space or Backspace, mouse side buttons, or click a window edge |
| First or last picture | Home or End |
| Zoom | Mouse wheel or + and −, with or without Ctrl |
| Actual size or fit to window | 1 for 100%, 0 or Ctrl+0 to fit, double-click to switch |
| Pan | Drag while zoomed in. Otherwise, dragging moves the window. |
| Rotate the view without editing the file | R or Shift+R |
| Toggle fullscreen | F, F11 or Enter |
| Keep the caption visible | I |
| Leave fullscreen | Esc |
| Minimize, maximize or close | The buttons at the top right, there while the mouse moves |
| Close | Q, Ctrl+W or Esc outside fullscreen |

With libxkbcommon installed, the zoom keys follow your keyboard layout. Otherwise,
Glance uses their positions on a US keyboard. The numeric keypad also works.
