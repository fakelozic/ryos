# Noon, the clock

The world's times, alarms, a timer and a stopwatch. In the menu it is called Clock.

- **World**: your day as the sun makes it, with every city where its clocks stand in it. The slider
  looks at another time.
- **Alarms**: once or on some days of the week. Snooze is ten minutes.
- **Timer** and **Stopwatch**: they go on with the window closed.

Build and test: `zig build -Doptimize=safe`, `zig build test`. `zig build shots -- DIR` writes a
picture of every page without opening a window. `zig build zones` compares the time zones with
Python's.

## How it rings with nothing running

With the window closed, no part of it stays in memory. It writes `noon.timer` and `noon.service`
into `~/.config/systemd/user`, and systemd, which runs anyway, starts `noon --ring` when something is
due. That plays the sound and shows the card, and ends once it is answered. With nothing to ring the
files are gone too.

- It rings while you are logged in, also with the screen locked (then you hear it; "Stop" needs the
  screen unlocked).
- It can wake a PC that sleeps, where the PC allows it. It can't turn one on.
- What was due more than half an hour ago doesn't ring; it is shown as missed.
- Without systemd it rings only while the window is open, and says so.
- When the PC's clock is set, a timer still has as long to go, and nothing that was stopped by the
  wrong clock stays silent.

Everything it keeps is in `~/.local/share/noon/clock`, a small text file. If that can't be read, it is
kept as `clock.unread` and never written over.

## Where things come from

- Cities: [GeoNames](https://www.geonames.org/), [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/).
  `tools/cities.py` makes `src/cities.txt` from their lists: the bigger cities only, with shorter fields.
- Time zones: the system's own (`/usr/share/zoneinfo`).
- The sound is made note by note in `src/sound.zig`.
