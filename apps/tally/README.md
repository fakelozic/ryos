# Tally

Tally appears as **Calculator** in the RyOS app menu. Type an expression or click
the keys to see a running result. Press **Enter** to add it to the history.

The sums since you opened the window stay over the one you type, and the mouse wheel
goes back through them. The history on the left keeps them all.

## Build and run

From this directory, use Zig 0.17.1 on Linux. Launch the window in a Wayland session.

```sh
zig build -Doptimize=safe
zig build test
./zig-out/bin/tally
```

## Try a calculation

- Type `200 + 10%` to add ten percent of 200. The result is 220. On its own, `10%` is 0.1.
- Type `2(3 + 4)` for 14. Tally understands multiplication next to parentheses.
- Switch to **Science** for powers, roots, logarithms and trigonometry. Check **Deg**
  or **Rad** before using the trigonometric functions. In degrees, `sin(30)` is 0.5.

| Keys | Action |
|---|---|
| Ctrl+1, Ctrl+2 | Switch to Basic or Science |
| Backspace | Remove the last input |
| Delete or Ctrl+Backspace | Clear the current expression |
| Ctrl+C | Copy the current result |
| Ctrl+V | Paste from the clipboard |
| Ctrl+=, Ctrl+−, Ctrl+0 | Zoom in, zoom out or reset zoom |
| Ctrl+W or Ctrl+Q | Close the window |

Tally saves the history, an unfinished expression, angle mode, appearance, keypad and zoom
in `$XDG_DATA_HOME/tally/tally.txt` (usually `~/.local/share/tally/tally.txt`).
See the [calculation rules](src/engine.zig) and [history format](src/history.zig).
