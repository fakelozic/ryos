# Noon

Open **Clock** in the app menu to compare time zones, set alarms, run a countdown
or start a stopwatch.

- **World** shows local time and daylight for your cities. Move the slider to see
  what time a meeting would be in each city.
- **Alarms** can ring once or on selected days of the week. Snooze adds ten minutes.
- **Timer** and **Stopwatch** keep track of elapsed time even if you close the window.
  In RyOS a running timer also stands in the bar, where you can pause it, add a minute or stop it.

## When the window is closed

Noon schedules alarms and timers with your systemd user session. It writes
`noon.timer` and `noon.service` to `~/.config/systemd/user/`. When a reminder is due,
systemd starts `noon --ring` to play the sound and show the alert. That process
exits when you dismiss or snooze the alert. Noon removes the units when there is
nothing left to schedule.

- Stay signed in to hear alarms. You can hear them with the screen locked, but
  you need to unlock it to press **Stop**.
- Waking from sleep depends on system support. A powered-off PC cannot ring.
- Alarms more than 30 minutes overdue appear as missed.
- Without systemd, leave the window open. Noon warns you when it cannot schedule reminders.
- Changing the system clock preserves the time left on a countdown. Noon also
  corrects alarm records if the clock was set too far ahead.

Noon saves its state in `$XDG_DATA_HOME/noon/clock` (usually
`~/.local/share/noon/clock`). If the file is unreadable, Noon tries to keep a
copy in the same folder before saving new changes. Look for `clock.unread`
or a numbered copy such as `clock.unread-2` if an older backup exists.

## Build and test

From this directory, use Zig 0.17.1 on Linux with Wayland.

```sh
zig build -Doptimize=safe
zig build test
./zig-out/bin/noon
```

Run `zig build shots -- zig-out/shots` to render sample screens without a window.
Run `zig build zones` to compare Noon's time zone calculations with Python's.

## Where things come from

- Cities: [GeoNames](https://www.geonames.org/), [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/).
  `tools/cities.py` makes `src/cities.txt` from their lists: the bigger cities only, with shorter fields.
- Time zones: the system's own (`/usr/share/zoneinfo`).
- An alarm rings with the sound of RyOS ([sounds](../../sounds/README.md)). Where that isn't installed, and for a timer,
  the sound is made note by note in `src/sound.zig`. How loud both get is chosen in RyOS's Settings > Sound.
