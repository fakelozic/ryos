# The design system of RyOS

What every design (ryo-style), app and drawing of RyOS has in common. A new one starts here. The colours and sizes of Glow are in
[`glow/src/look.zig`](glow/src/look.zig).

## Corners

**One curve everywhere: it runs into the straight side without a step (G2), as on Apple's devices, but tighter.**

| | |
|---|---|
| Shape | a superellipse with the exponent 2<sup>1.25</sup> = `2.3784142` (`look.exponent`) |
| In a drawing (HTML) | `corner-shape: superellipse(1.25)` together with `border-radius` |
| Windows | 10 |
| Menus, messages, open folders | 8 to 10 |
| Buttons, fields, rows in them | 4 |

- Never a plain circle's corner (`border-radius` alone, exponent 2): there the bend starts all at once, and it is seen.
- Never softer than this either. Apple's own corner is about 3.3 and starts bending a third earlier, zui's default is 5. So the exponent is
  always given: a box that leaves it out gets zui's.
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
