"""What a person does with the window: the settings are there from the first start, and the list of themes. Runs only inside
Folio's window-sandbox.sh (see window-test.sh beside it)."""
import os
import subprocess
import sys
import time

sys.path.insert(0, "/folio/tests/window")
import numpy as np  # noqa: E402
from desk import Desk, save_png  # noqa: E402

CONFIG = os.path.expanduser("~/.config/ghost-kitty/config")
PICK = os.path.expanduser("~/.local/state/ghost-kitty/theme")
ESC, ENTER, DOWN = 1, 28, 108
desk = Desk()
bad = 0


def check(name, ok, detail=""):
    global bad
    bad += not ok
    print(("ok    " if ok else "WRONG ") + name, detail if not ok else "", flush=True)


def shot(name=None):
    s = desk.shot()
    if name:
        save_png(s, f"/out/{name}.png")
    return s


def start():
    before = desk.shot().astype(int)
    app = subprocess.Popen(["/out/ghost-kitty"], stderr=open("/out/err.txt", "a"), env=dict(os.environ, SHELL="/bin/sh", PS1="$ "))
    time.sleep(2)
    ys, xs = np.nonzero(np.abs(desk.shot().astype(int) - before).max(axis=2) > 40)
    return app, (int(xs.min()), int(ys.min()), int(xs.max()) + 1, int(ys.max()) + 1)


def ground():
    """The colour behind the letters, low in the window where nothing is written."""
    return tuple(int(v) for v in desk.shot()[box[3] - 60, (box[0] + box[2]) // 2])


wall = (0, 0, 0)


def near(a, b):
    """Whether `a` is the theme's `b`, with a little of the desktop shining through (look.zig, `solid`)."""
    return max(abs(x - 0.85 * y - w) for x, y, w in zip(a, b, wall)) < 6


app, box = start()
check("the settings file is there after the first start", os.path.isfile(CONFIG))
shot("1-first")
words = open(CONFIG).read()
check("and explains itself", "font-style" in words and "theme" in words)

# The theme button is left of the three window buttons: its place is asked for by looking for the list.
button = None
for x in range(box[2] - 110, box[2] - 190, -8):
    was = desk.shot().astype(int)
    desk.click(x, box[1] + 20)
    time.sleep(0.3)
    now = desk.shot().astype(int)
    if (np.abs(now - was)[box[1] + 60:box[1] + 280, box[2] - 300:box[2]].max(axis=2) > 8).mean() > 0.2:
        button = x
        break
check("a click on the theme button opens the list", button is not None)
if button is None:
    shot("2-none")
    sys.exit(1)
desk.move(box[0] + 200, box[1] + 300)
time.sleep(0.2)
shot("2-list")
glow = ground()
wall = tuple(x - 0.85 * y for x, y in zip(glow, (0x18, 0x1B, 0x1D)))
ROW, TOP = 28, box[1] + 40 + 4 + 5


def row(i):
    return button - 60, TOP + ROW * i + ROW // 2


def open_list():
    desk.click(button, box[1] + 20)
    time.sleep(0.3)


desk.click(*row(3))  # Nord: after Config, Gruvbox and Tokyo Night.
time.sleep(0.5)
check("Nord is there at once", near(ground(), (0x2E, 0x34, 0x40)), ground())
check("it is kept, and not in the settings", open(PICK).read() == "nord over none\n" and open(CONFIG).read() == words)
open_list()
shot("3-nord")
desk.key(DOWN)
desk.key(ENTER)
time.sleep(0.5)
check("the arrow keys and Enter go to the next one", near(ground(), (0x27, 0x2E, 0x33)), ground())
open_list()
desk.click(*row(6))
time.sleep(0.5)
check("a light one", near(ground(), (0xFA, 0xF4, 0xED)), ground())
open_list()
shot("4-dawn")
desk.key(ESC)
time.sleep(0.3)
open_list()
desk.click(box[0] + 200, box[1] + 300)
time.sleep(0.3)
check("Esc and a click elsewhere change nothing", near(ground(), (0xFA, 0xF4, 0xED)), ground())
other, _ = start()
shot("6-two")
time.sleep(0.5)
open_list()
desk.click(*row(0))
time.sleep(0.5)
# One window over the other shines through: only one may be there to be measured.
other.terminate()
other.wait()
time.sleep(0.5)
check("Config is what the settings say", near(ground(), (0x18, 0x1B, 0x1D)), (ground(), wall))
check("and nothing is kept then", not os.path.exists(PICK))
with open(CONFIG, "w") as f:
    f.write("theme = gruvbox\nfont-style = bold\nfont-size = 16\n")
time.sleep(0.8)
check("a saved setting shows at once", near(ground(), (0x1D, 0x20, 0x21)), ground())
open_list()
shot("5-config")
desk.click(*row(5))
time.sleep(0.5)
check("a theme over that one", near(ground(), (0x1E, 0x1E, 0x2E)), ground())
with open(CONFIG, "w") as f:
    f.write("theme = tokyo-night\n")
time.sleep(0.8)
check("and the settings win again when their theme changes", near(ground(), (0x1A, 0x1B, 0x26)), ground())
app.terminate()
app.wait()
app, box2 = start()
check("a new window has it too", near(ground(), (0x1A, 0x1B, 0x26)), ground())
app.terminate()
print("all right" if bad == 0 else f"{bad} wrong")
sys.exit(bad != 0)
