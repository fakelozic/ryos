# Snip

**Screenshots** in RyOS. Press **Print**: the screen stands still, and you choose what you want of it. Draw on it if you
like, and press Enter. The picture is copied and saved in `Pictures/Screenshots`, and a message tells you so.

- **What you can take:** an area, one window, the whole screen, or the colour of one pixel.
- **Tools beside the area:** arrow, box, pen, marker, text, numbers, and **Hide**, which covers what nobody should read.
  Hide paints over with colours from the edge of the place. What was there isn't in the picture any more, so nobody can
  bring it back.
- **Nothing is final.** Click anything you drew to move it, bend it, or give it another colour or thickness. Ctrl+Z goes back.
- **Later too:** press **Draw** in the message, or run `snip picture.png`. That saves a new picture, and the first one stays
  as it is.

## Keys

| Key | What it does |
|---|---|
| A, B, P, M, T, N, H | arrow, box, pen, marker, text, number, hide |
| W, S, C | a window, the whole screen, a colour. Before anything is chosen, A is the area and P shows the mouse pointer or leaves it out. |
| Shift while pulling | a straight line, steps of 45 degrees, a square |
| Shift while choosing | shows closely what the mouse is on |
| Tab | the next window |
| Mouse wheel | thicker and thinner |
| Right click | the ring of colours |
| Ctrl+Z, Ctrl+Shift+Z | back, and forward again |
| Delete | removes what is picked |
| Arrow keys | move the area, or what is picked. Shift: one pixel at a time. Alt: the size of the area |
| Enter, Space, Ctrl+C | takes it |
| Escape | one step back: first what you draw, then the tool, then the area |

## How it gets the screen

Snip doesn't read the screen by itself. RyOS's window program keeps the picture at the moment of the key press and hands it to
this program alone, which it starts for that (`protocols/ryo-still-v1.xml`). So on other desktops Snip can draw on a picture,
and not take one.

While you choose, the window program shows the picture itself, out of the graphics card. Snip only draws what lies over it: the
dark, the lines and the bar. It asks for the pixels once those are on the screen, so you don't wait for them.

An app that asks for a screenshot or a colour over the desktop's portal gets it the same way: you choose, and only that app
gets it.

A program that hangs over a frozen screen would be bad. The window program ends Snip when it no longer answers, and the
desktop is there again.

## Build and test

Use Zig 0.17.1 on Linux with Wayland.

```sh
zig build -Doptimize=safe
zig build test
./zig-out/bin/snip picture.png
```

`RYOKENSTEIN=~/ryokenstein scripts/mouse.sh DIR` presses the buttons with a pretend mouse, in RyOS's window program in a
sandbox: nothing opens on your desktop.

`zig build shots -- DIR` draws what you see, over a made-up screen, into a folder.

`src/still.zig` talks with the window program, `choose.zig` is choosing, `sketch.zig` and `ink.zig` are drawing, `cut.zig`
makes the finished picture, `keep.zig` saves it, and `after.zig` copies it and sends the message.
