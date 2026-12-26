"""Folio's window checks on a real compositor, as a person would use it: keys and the pointer
through the compositor, pictures of the screen, the file on disk. Run by scripts/window-e2e.sh,
inside scripts/window-sandbox.sh only (desk.py refuses elsewhere). The binary is /out/folio.

  typing   type a paragraph, :w, :q: the file has exactly the new bytes, Folio exits by itself,
           and every build of the view became a frame (review A9)
  click    scroll with the wheel, click a row, type: the text lands on the row clicked and is
           saved on the line that row showed (review A10)
  wheel    the wheel over the top bar or the status bar moves nothing; over the text it scrolls
           (review A12)
  title    the title the desktop shows says "*" while unsaved (review A13; KWin only: the private
           Mutter has no way to read it)
  killed   write a long line anew, shorter, SIGKILL after the recovery delay, open again: the text is there without a
           question, the file as it was, and :wq saves it
  stopped  type, SIGTERM at once: the same, and stderr says it is kept
  unnamed  Alt+N and type, no name is asked for: back after SIGKILL and after SIGTERM, and more is typed into it
  closed   the same, and the desktop closes the window at once, twice: nothing is asked, no file is made, and the
           text is back each time
  bar      the top bar: two quick clicks make the window as big as the screen, two more as it was, and a
           drag moves it
  select   drag over a word, Ctrl+C, "+p after the last line
  folder   open a folder, click two files in the tree, type in both, save; `folio` alone brings the
           tabs back with the last one in front, and Ctrl+Tab goes to the other
  find     Ctrl+P, a word of a file nobody opened, Enter, type there, save
  reading  Alt+R, Tab and Enter follow a link to a second note; its web address is given to the desktop
           only after a question; back in the first note nothing has changed
  outside  another program changes the open file: it is loaded again by itself, and shown
  theme    Alt+T changes the colours at once, and the next start keeps them
  keys     every key the menu and the tips name for opening something opens it, and it goes away again
  idle     with a folder open and nothing happening: no wakeups and no CPU for 5 s

Prints PASS or FAIL per check and exits 1 if any failed. Pictures and logs go to /out."""
import os
import re
import subprocess
import sys
import time

sys.path.insert(0, "/folio/tests/window")
import numpy as np  # noqa: E402
from desk import Desk, save_png  # noqa: E402

which = os.environ.get("FOLIO_COMPOSITOR", "mutter")
work = "/sandbox/work"
os.makedirs(work, exist_ok=True)
log = open(f"/out/report-{which}.txt", "w")
failed = []

# Linux key codes, US layout.
CODES = {c: n for c, n in zip("qwertyuiop", range(16, 26))}
CODES.update({c: n for c, n in zip("asdfghjkl", range(30, 39))})
CODES.update({c: n for c, n in zip("zxcvbnm", range(44, 51))})
CODES[" "] = 57
ESC, ENTER, SHIFT, SEMICOLON = 1, 28, 42, 39


def say(line):
    print(line, flush=True)
    print(line, file=log, flush=True)


def check(name, ok, detail):
    say(f"{'PASS' if ok else 'FAIL'}  {which} {name}: {detail}")
    if not ok:
        failed.append(name)


desk = Desk()
kwin = None
if which == "kwin":
    from kwin_desk import Kwin
    kwin = Kwin("folio")


def write_lines(path, n):
    with open(path, "w") as f:
        for i in range(n):
            f.write(f"L{i:03d}\n")


def place():
    """The window's box on the screen."""
    if kwin:
        g = kwin.window()
        return g["x"], g["y"], g["w"], g["h"]
    # Mutter's desktop is a blue gradient; Folio's window is the grey pixels.
    s = desk.shot().astype(int)
    grey = (np.abs(s[:, :, 0] - s[:, :, 2]) < 10) & (s.max(axis=2) < 90)
    ys, xs = np.nonzero(grey)
    return int(xs.min()), int(ys.min()), int(xs.max() - xs.min() + 1), int(ys.max() - ys.min() + 1)


def start(path, name):
    """Opens `path` in Folio; gives the process and the window's box."""
    app = subprocess.Popen(["/out/folio", path], stderr=open(f"/out/{name}-{which}.err", "w"),
                           env=dict(os.environ, FOLIO_TRACE="1"))
    time.sleep(2)
    box = place()
    # Keyboard focus, by a click on the status bar (it does nothing there).
    x0, y0, w, h = box
    desk.click(x0 + w // 2, y0 + h - 10)
    return app, box


def type_text(text):
    for c in text:
        desk.key(CODES[c])


def command(text):
    """`:` then `text` then Enter."""
    desk.key(SHIFT, True)
    desk.key(SEMICOLON)
    desk.key(SHIFT, False)
    type_text(text)
    desk.key(ENTER)


def finish(app):
    """Waits up to 4 s for Folio to exit; ends it if it hasn't. Gives its exit status."""
    for _ in range(20):
        if app.poll() is not None:
            return app.returncode
        time.sleep(0.2)
    app.terminate()
    app.wait()
    return None


def typing():
    path = f"{work}/note.md"
    with open(path, "w") as f:
        f.write("note\n")
    app, _ = start(path, "typing")
    words = "the quick brown fox " * 5
    desk.key(CODES["i"])
    type_text(words)
    desk.key(ESC)
    command("w")
    time.sleep(0.3)
    command("q")
    status = finish(app)
    got = open(path).read()
    right = got == words + "note\n"
    check("typing", right and status == 0, f"exit {status}, file {'has exactly the new bytes' if right else repr(got[:60])}")
    trace = open(f"/out/typing-{which}.err").read()
    m = re.search(r"(\d+) frames, (\d+) builds", trace)
    if m:
        frames, builds = int(m.group(1)), int(m.group(2))
        check("typing-builds", frames > 0 and builds <= frames + 2, f"{frames} frames, {builds} builds")
    else:
        check("typing-builds", False, "no trace line")


def click():
    path = f"{work}/click.md"
    write_lines(path, 300)
    app, (x0, y0, w, h) = start(path, "click")
    desk.move(x0 + w // 3, y0 + h // 2)
    time.sleep(0.2)
    for _ in range(5):
        desk.wheel(1)
        time.sleep(0.05)
    time.sleep(0.8)
    before = desk.shot()
    cy = y0 + h // 5
    desk.click(x0 + int(0.3 * w), cy)
    desk.key(CODES["i"])
    desk.key(SHIFT, True)
    for _ in range(8):
        desk.key(CODES["z"])
    desk.key(SHIFT, False)
    desk.key(ESC)
    time.sleep(0.8)
    after = desk.shot()
    save_png(after, f"/out/click-{which}.png")
    # Rows that changed in the text (not the tab, which shows a dot now, nor the status bar).
    left = x0 + int(0.23 * w)
    diff = np.any(np.abs(after[y0 + 45:y0 + h - 60, left:x0 + w].astype(int) - before[y0 + 45:y0 + h - 60, left:x0 + w].astype(int)) > 30, axis=2)
    rows = np.nonzero(diff.any(axis=1))[0] + 45
    on_row = len(rows) > 0 and rows.min() <= cy - y0 <= rows.max() and rows.max() - rows.min() < 60
    command("wq")
    finish(app)
    lines = open(path).read().split("\n")
    hit = [i for i, line in enumerate(lines) if "ZZZZZZZZ" in line]
    check("click", on_row and len(hit) == 1 and 10 <= hit[0] <= 40,
          f"changed rows {rows.min() if len(rows) else None}..{rows.max() if len(rows) else None} around y {cy - y0}; "
          f"Z on line {hit}")


def wheel():
    path = f"{work}/wheel.md"
    write_lines(path, 300)
    app, (x0, y0, w, h) = start(path, "wheel")

    def text(img):
        return img[y0 + 60:y0 + h - 80, x0 + 10:x0 + w - 10].astype(int)

    def turn(y):
        desk.move(x0 + w // 2, y)
        time.sleep(0.2)
        for _ in range(3):
            desk.wheel(1)
            time.sleep(0.05)
        time.sleep(0.6)
        return desk.shot()

    base = desk.shot()
    over_bars = [not np.any(np.abs(text(turn(y)) - text(base)) > 30) for y in (y0 + 14, y0 + h - 10)]
    over_text = bool(np.any(np.abs(text(turn(y0 + h // 2)) - text(base)) > 30))
    check("wheel", all(over_bars) and over_text,
          f"top bar {'still' if over_bars[0] else 'MOVED'}, status bar {'still' if over_bars[1] else 'MOVED'}, "
          f"text {'scrolled' if over_text else 'DID NOT SCROLL'}")
    app.terminate()
    app.wait()


def title():
    if not kwin:
        say(f"SKIP  {which} title: only KWin lets a test read a window's title")
        return
    path = f"{work}/binsar.md"
    with open(path, "w") as f:
        f.write("abc\n")
    app, _ = start(path, "title")
    seen = []

    def caption():
        time.sleep(0.6)
        seen.append(kwin.ask("out = w.caption;"))

    caption()
    desk.key(CODES["i"])
    desk.key(CODES["x"])
    caption()
    desk.key(ESC)
    command("w")
    caption()
    desk.key(CODES["u"])
    caption()
    want = ["binsar.md \u2014 folio", "binsar.md * \u2014 folio", "binsar.md \u2014 folio", "binsar.md * \u2014 folio"]
    check("title", seen == want, f"opened, typed, saved, undone: {seen}")
    command("w")  # Nothing unsaved for the next check to be asked about.
    command("q")
    finish(app)


def back(name, path, was, want):
    """Opens `path` again: is the unsaved text there, and nothing asked?"""
    app, _ = start(path, f"{name}2")
    save_png(desk.shot(), f"/out/{name}-{which}.png")
    disk = open(path).read()
    command("wq")
    status = finish(app)
    got = open(path).read()
    check(name, disk == was and got == want and status == 0, f"exit {status}, the file was {disk!r}, is {got!r}")


def killed():
    path = f"{work}/killed.md"
    was = "a first line that is much longer than what comes in its place\nnote\n"
    with open(path, "w") as f:
        f.write(was)
    app, _ = start(path, "killed")
    for c in ("d", "d", "i"):
        desk.key(CODES[c])
    type_text("short ")
    time.sleep(1.5)
    app.kill()
    app.wait()
    back("killed", path, was, "short note\n")


def stopped():
    path = f"{work}/stopped.md"
    with open(path, "w") as f:
        f.write("note\n")
    app, _ = start(path, "stopped")
    desk.key(CODES["i"])
    type_text("not saved yet ")
    app.terminate()
    status = app.wait()
    err = open(f"/out/stopped-{which}.err").read()
    check("stopped-says", status == 143 and "Unsaved changes are kept" in err, f"exit {status}, {err.strip().splitlines()[-1:]}")
    back("stopped", path, "note\n", "not saved yet note\n")


def again(name, box):
    """Folio without a name: the folder of the last time."""
    x0, y0, w, h = box
    app = subprocess.Popen(["/out/folio"], stderr=open(f"/out/{name}-{which}.err", "w"), env=dict(os.environ, FOLIO_TRACE="1"))
    time.sleep(2)
    desk.click(x0 + w // 2, y0 + h - 10)
    save_png(desk.shot(), f"/out/{name}-{which}.png")
    return app


def unnamed():
    """Text without a name comes back, twice, and a stop signal waits for the loop in every thread."""
    base = f"{work}/unnamed"
    os.makedirs(base, exist_ok=True)
    app, box = start(base, "unnamed")
    held(ALT, CODES["n"])
    type_text("one ")
    time.sleep(1.5)
    app.kill()
    first = app.wait()
    app = again("unnamed2", box)
    desk.key(CODES["a"])
    type_text("two ")
    # The copy is written, so its thread is there. SIGTERM, SIGINT and SIGHUP wait for the loop in every thread, or
    # one of them ends folio by itself.
    time.sleep(1.5)
    stops = 1 << 14 | 1 << 1 | 1 << 0
    masks = []
    for t in os.listdir(f"/proc/{app.pid}/task"):
        line = next(x for x in open(f"/proc/{app.pid}/task/{t}/status") if x.startswith("SigBlk"))
        masks.append(int(line.split()[1], 16) & stops == stops)
    type_text("three ")
    app.terminate()
    second = app.wait()
    early = os.listdir(base)
    app = again("unnamed3", box)
    command("w kept")
    command("qa")
    status = finish(app)
    found = {n: open(f"{base}/{n}").read() for n in os.listdir(base)}
    right = not early and found == {"kept.md": "one two three "} and len(masks) > 1 and all(masks) and [first, second, status] == [-9, 143, 0]
    check("unnamed", right, f"exits {first} {second} {status}, threads that wait {masks}, files {early} then {found}")


def close_window():
    """As the desktop's own button or key does it."""
    if kwin:
        kwin.run("w.closeWindow();")
    else:
        held(ALT, F4)


def closed():
    base = f"{work}/closed"
    os.makedirs(base, exist_ok=True)
    app, box = start(base, "closed")
    held(ALT, CODES["n"])
    type_text("bread ")
    close_window()
    statuses = [finish(app)]
    app = again("closed2", box)
    desk.key(CODES["a"])
    type_text("milk ")
    close_window()
    statuses.append(finish(app))
    early = os.listdir(base)
    app = again("closed3", box)
    command("w list")
    command("qa")
    statuses.append(finish(app))
    found = {n: open(f"{base}/{n}").read() for n in os.listdir(base)}
    check("closed", statuses == [0, 0, 0] and not early and found == {"list.md": "bread milk "}, f"exits {statuses}, files {early} then {found}")


def bar():
    path = f"{work}/bar.md"
    write_lines(path, 20)
    app, first = start(path, "bar")

    def twice():
        x, y, w, _ = place()
        desk.move(x + w // 2, y + 18)
        time.sleep(0.6)
        for pressed in (True, False, True, False):
            desk.button(pressed)
            time.sleep(0.06)
        time.sleep(0.8)
        return place()

    big = twice()
    save_png(desk.shot(), f"/out/bar-{which}.png")
    back = twice()
    # On from there, by the same place in the bar.
    x, y, w, _ = back
    desk.drag(x + w // 2, y + 18, x + w // 2 - 40, y + 18 + 30)
    time.sleep(0.5)
    moved = place()
    app.terminate()
    app.wait()
    near = all(abs(a - b) <= 2 for a, b in zip(first, back))
    went = moved != back and all(abs(a - b) <= 2 for a, b in zip(moved[2:], back[2:]))
    check("bar", big[2] > first[2] and big[3] > first[3] and near and went, f"{first} -> {big} -> {back}, dragged to {moved}")


def select():
    path = f"{work}/select.md"
    with open(path, "w") as f:
        f.write("alpha beta gamma\n" * 12)
    app, (x0, y0, w, h) = start(path, "select")
    # From the middle of the sixth row or so, over some letters.
    y = y0 + h // 4
    desk.drag(x0 + int(0.25 * w), y, x0 + int(0.32 * w), y)
    time.sleep(0.3)
    save_png(desk.shot(), f"/out/select-{which}.png")
    desk.key(29, True)
    desk.key(CODES["c"])
    desk.key(29, False)
    desk.key(SHIFT, True)
    desk.key(CODES["g"])
    desk.key(40)
    desk.key(13)
    desk.key(SHIFT, False)
    desk.key(CODES["p"])
    time.sleep(0.3)
    command("wq")
    finish(app)
    last = open(path).read().split("\n")[-1]
    check("select", len(last) > 2 and last in "alpha beta gamma", f"pasted {last!r}")


def held(*codes):
    """The keys down in that order, up in the other."""
    for c in codes:
        desk.key(c, True)
    for c in reversed(codes):
        desk.key(c, False)


CTRL, ALT, TAB, F4 = 29, 56, 15, 62


def folder():
    base = f"{work}/ws"
    os.makedirs(base, exist_ok=True)
    for name in ("a.md", "b.md", "c.md"):
        with open(f"{base}/{name}", "w") as f:
            f.write(name + "\n")
    app, (x0, y0, w, h) = start(base, "folder")
    # The rows of the tree, from the top: 42 px of bar, then 26 px each, scaled with the window's width.
    row = [y0 + 42 + 20 + 26 * i for i in range(3)]
    for i, word in ((0, "one"), (2, "three")):
        desk.click(x0 + int(0.05 * w), row[i])
        time.sleep(0.3)
        desk.key(CODES["i"])
        type_text(word)
        desk.key(ESC)
        command("w")
        time.sleep(0.2)
    save_png(desk.shot(), f"/out/folder-{which}.png")
    command("qa")
    status = finish(app)
    got = [open(f"{base}/{n}").read() for n in ("a.md", "b.md", "c.md")]
    check("folder", got == ["onea.md\n", "b.md\n", "threec.md\n"] and status == 0, f"exit {status}, files {got}")
    # Again, with no name: the same folder, c.md in front, a.md beside it.
    app = subprocess.Popen(["/out/folio"], stderr=open(f"/out/folder2-{which}.err", "w"), env=dict(os.environ, FOLIO_TRACE="1"))
    time.sleep(2)
    desk.click(x0 + w // 2, y0 + h - 10)
    desk.key(CODES["i"])
    type_text("again")
    desk.key(ESC)
    held(CTRL, TAB)
    desk.key(CODES["i"])
    type_text("too")
    desk.key(ESC)
    command("wqa")
    status = finish(app)
    got = [open(f"{base}/{n}").read() for n in ("a.md", "b.md", "c.md")]
    right = "again" in got[2] and "too" in got[0] and got[1] == "b.md\n"
    check("folder-again", right and status == 0, f"exit {status}, files {got}")


def trash():
    """A right click on a file in the list, "Move to Trash", yes; and Ctrl+Z brings it back."""
    base = f"{work}/bin"
    os.makedirs(base, exist_ok=True)
    for name in ("a.md", "b.md"):
        with open(f"{base}/{name}", "w") as f:
            f.write(name + "\n")
    app, (x0, y0, w, h) = start(base, "trash")
    x, y = x0 + int(0.05 * w), y0 + 42 + 20 + 26
    desk.move(x, y)
    time.sleep(0.05)
    desk.button(True, 0x111)
    time.sleep(0.05)
    desk.button(False, 0x111)
    time.sleep(0.3)
    save_png(desk.shot(), f"/out/trash-menu-{which}.png")
    desk.click(x + 60, y + 50)
    time.sleep(0.3)
    desk.key(ENTER)
    time.sleep(0.5)
    gone = sorted(os.listdir(base))
    save_png(desk.shot(), f"/out/trash-{which}.png")
    held(CTRL, CODES["z"])
    time.sleep(0.5)
    back = sorted(os.listdir(base))
    command("qa")
    status = finish(app)
    check("trash", "b.md" not in gone and "a.md" in gone and back[-1] == "b.md" and status == 0, f"exit {status}, then {gone}, back {back}")


def find():
    """Ctrl+P, words that are in a file nobody opened, Enter: the cursor is there."""
    base = f"{work}/find"
    os.makedirs(f"{base}/deep/er", exist_ok=True)
    for i in range(300):
        with open(f"{base}/deep/n{i}.md", "w") as f:
            f.write("some words\n" * 200)
    with open(f"{base}/deep/er/far.md", "w") as f:
        f.write("one\ntwo\nthe needle here\n")
    app, (x0, y0, w, h) = start(base, "find")
    held(CTRL, CODES["p"])
    time.sleep(0.2)
    type_text("needle")
    # At once: Enter waits for what is found.
    desk.key(ENTER)
    time.sleep(0.6)
    save_png(desk.shot(), f"/out/find-{which}.png")
    desk.key(CODES["i"])
    type_text("small ")
    desk.key(ESC)
    command("wq")
    command("qa")
    status = finish(app)
    got = open(f"{base}/deep/er/far.md").read()
    check("find", got == "one\ntwo\nthe small needle here\n" and status == 0, f"exit {status}, the file is {got!r}")


def reading():
    base = f"{work}/read"
    os.makedirs(f"{base}/days", exist_ok=True)
    first = "# One\n\nSee [the other](days/two.md).\n\n- [ ] task\n"
    second = "# Two\n\nA [page](https://example.org/a?b=1&c=$HOME;x).\n"
    for name, words in (("one.md", first), ("days/two.md", second)):
        with open(f"{base}/{name}", "w") as f:
            f.write(words)
    # What a desktop opens addresses with, here: a file that notes them.
    os.makedirs("/sandbox/bin", exist_ok=True)
    noted = f"{work}/opened"
    with open("/sandbox/bin/xdg-open", "w") as f:
        f.write(f'#!/bin/sh\nprintf "%s\\n" "$#" "$1" >> {noted}\n')
    os.chmod("/sandbox/bin/xdg-open", 0o755)
    os.environ["PATH"] = "/sandbox/bin:/usr/bin"
    app, _ = start(f"{base}/one.md", "reading")
    held(ALT, CODES["r"])
    time.sleep(0.3)
    save_png(desk.shot(), f"/out/reading-{which}.png")
    desk.key(TAB)
    desk.key(ENTER)
    time.sleep(0.3)
    desk.key(TAB)
    desk.key(ENTER)
    time.sleep(0.5)
    save_png(desk.shot(), f"/out/reading-asks-{which}.png")
    early = os.path.exists(noted)
    desk.key(ENTER)
    time.sleep(1)
    got = open(noted).read() if os.path.exists(noted) else ""
    # Nothing is typed into a note that is read.
    type_text("ix")
    held(ALT, CODES["r"])
    # The other note is there to be written in.
    held(SHIFT, CODES["a"])
    type_text(" more")
    desk.key(ESC)
    command("wqa")
    status = finish(app)
    texts = [open(f"{base}/{n}").read() for n in ("one.md", "days/two.md")]
    changed = [line for line in texts[1].splitlines() if line not in second.splitlines()]
    right = not early and got == "1\nhttps://example.org/a?b=1&c=$HOME;x\n" and texts[0] == first and len(changed) == 1 and changed[0].endswith(" more")
    check("reading", right and status == 0, f"exit {status}, opened {got!r}{' before it asked' if early else ''}, notes {texts}")


def outside():
    path = f"{work}/outside.md"
    with open(path, "w") as f:
        f.write("mine\n")
    app, (x0, y0, w, h) = start(path, "outside")
    time.sleep(0.5)
    before = desk.shot()
    with open(path, "w") as f:
        f.write("theirs, and longer\n" * 20)
    time.sleep(1)
    after = desk.shot()
    shown = np.any(np.abs(after[y0 + 120:y0 + h - 80, x0 + int(0.3 * w):x0 + w].astype(int) - before[y0 + 120:y0 + h - 80, x0 + int(0.3 * w):x0 + w].astype(int)) > 30)
    save_png(after, f"/out/outside-{which}.png")
    desk.key(CODES["x"])
    command("wq")
    status = finish(app)
    got = open(path).read()
    check("outside", bool(shown) and status == 0 and got == ("theirs, and longer\n" * 20)[1:], f"exit {status}, {'shown' if shown else 'NOT SHOWN'}, file begins {got[:20]!r}")


def theme():
    path = f"{work}/theme.md"
    with open(path, "w") as f:
        f.write("colours\n")
    app, (x0, y0, w, h) = start(path, "theme")

    def ground():
        return tuple(int(v) for v in desk.shot()[y0 + h // 2, x0 + w - 40][:3])

    first = ground()
    held(ALT, CODES["t"])
    time.sleep(0.5)
    second = ground()
    command("q")
    finish(app)
    app, _ = start(path, "theme2")
    third = ground()
    # Back to the first for the checks after this one.
    held(ALT, SHIFT, CODES["t"])
    time.sleep(0.5)
    fourth = ground()
    command("q")
    status = finish(app)
    check("theme", first != second and second == third and fourth == first and status == 0, f"exit {status}, grounds {first} {second} {third} {fourth}")


def keys():
    with open(f"{work}/keys.md", "w") as f:
        f.write("# Keys\n\nfor *all* of them #tag\n")
    app, (x0, y0, w, h) = start(f"{work}/keys.md", "keys")

    def shot():
        time.sleep(0.5)
        return desk.shot()[y0 : y0 + h, x0 : x0 + w].copy()

    wrong = []
    before = shot()
    # How it opens, and how it goes away (Escape when it says nothing).
    for name, down, up in (
        ("F1", (59,), None),
        ("F1 again", (59,), (59,)),
        ("Ctrl P", (CTRL, CODES["p"]), None),
        ("Ctrl O", (CTRL, CODES["o"]), None),
        ("Ctrl B", (CTRL, CODES["b"]), (CTRL, CODES["b"])),
        ("Alt J", (ALT, CODES["j"]), None),
        ("Alt #", (ALT, SHIFT, 4), None),
        ("Alt N", (ALT, CODES["n"]), "q"),
        ("Alt R", (ALT, CODES["r"]), (ALT, CODES["r"])),
        ("Alt Z", (ALT, CODES["z"]), (ALT, CODES["z"])),
    ):
        held(*down)
        if (shot() == before).mean() > 0.999:
            wrong.append(f"{name} opens nothing")
        if up == "q":
            # A note of its own: it is closed.
            desk.key(ESC)
            command("q")
        else:
            held(*(up or (ESC,)))
        if not (shot() == before).all():
            wrong.append(f"{name} leaves something behind")
    command("q")
    status = finish(app)
    check("keys", not wrong and status == 0, f"exit {status}, {', '.join(wrong) or 'all ten'}")


def idle():
    app, _ = start(f"{work}/ws", "idle")
    # The counting of words, the session and the tip are over by now.
    time.sleep(3)

    def used():
        with open(f"/proc/{app.pid}/stat") as f:
            stat = f.read().rsplit(")", 1)[1].split()
        turns = 0
        for t in os.listdir(f"/proc/{app.pid}/task"):
            with open(f"/proc/{app.pid}/task/{t}/status") as f:
                turns += sum(int(line.split()[1]) for line in f if "ctxt_switches" in line)
        return int(stat[11]) + int(stat[12]), turns

    a = used()
    time.sleep(5)
    b = used()
    app.terminate()
    app.wait()
    check("idle", a == b, f"in 5 s {b[0] - a[0]} ticks of CPU, {b[1] - a[1]} wakeups")


for test in (typing, click, wheel, title, killed, stopped, unnamed, closed, bar, select, folder, trash, find, reading, outside, theme, keys, idle):
    try:
        test()
    except Exception as e:  # one broken check mustn't hide the others
        check(test.__name__, False, f"{type(e).__name__}: {e}")
sys.exit(1 if failed else 0)
