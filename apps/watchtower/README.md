# Watchtower

Watchtower is a Linux system monitor for Wayland. Track CPU, memory, GPU, disk
and network activity, then select a point on the graph to find out which app was
busy at that moment. It opens on an overview of the whole PC. This guide covers the
native app, version 0.0.1.

## Investigate a spike

1. Open **Activity**. Choose a resource and a time range of 1, 5, 15 or 60 minutes.
   The deeper colour shows total usage. The pale or warm one shows the selected app, or the busiest app
   if you haven't selected one.
2. Click the spike. The list shows the recorded sample for that second, including
   processes that have since exited. Use the arrow keys to step through time with
   no row selected. Press Space to return to live data.
3. Switch between **Apps**, **Processes** and **Tree**. Press **Hide graph** to give the
   list the whole window. An open app stays at the top of the list while you scroll
   through its processes, so you can fold it from there. Choose from 22 columns.
   Search by name, command or user, or combine terms such as `mem>1 firefox`.
   Try `cpu>5` or `user:root` to narrow the list.
4. Double-click a row or press **Enter** to inspect its command line, processes,
   threads, open files and connections. Click a path, address or command line to copy it.
5. To keep a snapshot, choose **Export activity as CSV** from the ⋯ menu. Watchtower
   saves all processes from the selected sample to your downloads folder. For a second
   that was [recorded while the window was closed](#keep-recording-when-closed), it saves
   the apps.

## Keep recording when closed

Watchtower normally records only while its window is open. To find the graphs already
filled when you open it, choose **Keep recording when closed** from the ⋯ menu. It is off
until you turn it on.

- It starts at once and whenever you log in. Turning it off stops it at once and removes
  what turning it on had set up.
- It keeps the last hour, in memory only. It never writes what it records to the disk, so
  the hour starts again when you log out or restart, and after an update.
- Once a second it records the PC's CPU and each of its threads, memory, disk, network, temperature and AMD
  graphics, and each app's CPU and memory. It doesn't record single processes, an app's
  disk or network use, or NVIDIA graphics. Where something wasn't recorded, the window
  shows a dash or a gap. The same goes for the time the PC slept.
- It is the same program, [started without a window](src/recorder.zig) by your own systemd.
  **Services** lists it as `watchtower-recorder`. It takes a few MB of memory.
- `scripts/install.sh` never turns it on. If it runs, installing moves it to the new
  version. `scripts/install.sh --uninstall` stops and removes it.

## Manage the system

- **Overview** shows the processor, memory, graphics card, busiest apps, network and
  disks at a glance, with the PC's name, desktop and mainboard. Press a tile to open
  the page about it.
- **Control** in the inspector lets you suspend or resume a process and adjust its priority.
  **End task** requests a normal shutdown. **Force stop** in the context menu stops
  the task immediately and can lose unsaved work. Both actions ask for confirmation.
- In the memory list, open **Compressed memory** or **Linux and drivers** to see what is
  in them, such as files in `/tmp`, which stay in memory until the PC restarts.
- **Hardware** has a page for each device: how busy every CPU thread was in each of the
  last 60 seconds, what fills the memory, what the graphics card is doing and who holds
  its memory, every disk's speed, health and free space, and the open network
  connections. Point at a colour in the memory picture to see whose it is.
  **Resource pressure** shows how often work had to wait for CPU time, memory or disk
  access.
- **Services** lists system and user services. You can start or stop supported
  services. System changes may require authentication.
- **Startup** controls which apps launch when you log in. Changes are limited to
  your own `~/.config/autostart` directory.

## Keys

| Key | Action |
|---|---|
| / or Ctrl+F | Search |
| Ctrl+V, Ctrl+C, Ctrl+X | Paste into the search; copy or cut what is selected there |
| Ctrl+Z, Ctrl+Shift+Z | Undo or redo typing in the search |
| 1 to 5 | Select CPU, memory, GPU, disk or network; on Overview, open its page |
| Space | Pause, or go live |
| G | Hide or show the graph |
| Left, Right | Step through time; with a row picked, fold or unfold it |
| Up, Down, Page Up, Page Down, Home, End | Move through the list |
| Enter | Inspect the selected row. Use Left and Right to change tabs. |
| Delete | Request confirmation to end the selected task |
| L | Light or dark |
| ? | Show keyboard shortcuts |
| Escape | Dismiss the current panel, clear search, return to live data or clear the selection |
| Ctrl+Q, Ctrl+W | Close Watchtower |

## Why some values show a dash

Linux may restrict access to CPU power readings and details of processes owned by
other users, including root. This can affect open files, connections, disk activity
and some memory readings.

Choose **Some numbers are locked** in the footer or **Show with password** in the
inspector. Your desktop handles authentication through `pkexec`. Watchtower starts
a [read-only helper](src/keeper.zig) that drops root privileges and retains the two
capabilities it needs to read the restricted data. It exits with the window.
Unlocking readings doesn't grant permission to control other users' processes.

## Measurement and control limits

- Increasing priority may require additional privileges. Lowering a process's
  priority can last until it restarts. Scheduling groups also affect how CPU time
  is shared between apps.
- Per-app [network counters](src/net.zig) cover TCP. Watchtower attributes remaining
  traffic to a single candidate when possible and otherwise groups it under
  **System services**.
- GPU reporting depends on the driver. NVIDIA supports per-app readings. AMD
  lacks per-app breakdowns here, and Intel GPU reporting is unavailable.

## Build

Zig 0.17.1, Linux with systemd and Wayland. Drawn with [zui](https://github.com/fakelozic/zui).

```sh
scripts/check.sh     # every test, then the app
scripts/install.sh   # for you only: the app, its menu entry and its icon (--uninstall takes them away)
```

`zig build shots -- DIR [NAMES]` renders sample data without a live session. See
[how Watchtower collects a sample](src/read.zig).
