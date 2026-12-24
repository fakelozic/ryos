# The design system of RyOS

What every design (ryo-style), app and drawing of RyOS has in common. A new one starts here. The colours and sizes of Glow are in
[`glow/src/look.zig`](glow/src/look.zig).

## Corners

**One curve everywhere: Apple's.** It runs into the straight side without a step (G2) and begins to bend early.

| | |
|---|---|
| Shape | a superellipse with the exponent `3.3` (`look.exponent`), within a hundredth of the radius of Apple's own |
| In a drawing (HTML) | `corner-shape: superellipse(1.7225)` together with `border-radius` |
| Windows | 13 |
| Menus, messages, open folders | 11 |
| Cards and wallpapers in Settings | 9 |
| Buttons, fields, rows in them | 5 |
| Dock | 19 |

- Never a plain circle's corner (`border-radius` alone, exponent 2): there the bend starts all at once, and it is seen.
- The curve needs a longer way than a circle's: the radius is one and a half times that of the circle that cuts off as much.
- zui's default is 5. So the exponent is always given: a box that leaves it out gets zui's.
- When a corner looks too round, the radius gets smaller. The curve stays.
- Only what is truly round is a circle: dots, round buttons, the ends of a switch or a slider (`circle_exponent`).
- Something round that lies in the corner of something round follows it: the inner radius is the outer one less the space between them.

## Edges and light

- Crisp and precise. No haze, blur or darkening around what is open; a thin line and a small, close shadow set it apart.
- What lies on top is lighter than what is under it, by day and by night.
- On coloured glass a surface takes a tint of the glass's colour. Plain grey or black on it looks dirty.

## Choosing

- What is selected has a thin line in the accent colour in front of it, never a tick.
- A row under the mouse and a selected one never touch, and the one under the mouse is the softer of the two.
- Nothing moves, grows or gets bolder because something is chosen.
- The accent colour means "look here" and nothing else.

## Words

- Usual words, short sentences, and those of Linux: "log in", "root", "Open with sudo".
