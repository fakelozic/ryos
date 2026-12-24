# ryo-cage

ryo-cage is an experimental Wayland compositor for RyOS, written in Zig. It combines
application windows into a frame and routes keyboard and pointer input to them.
It can present frames on a physical display or render them to an image in memory.

**Step 6 of 7.** Panels, launchers and pop-ups of other programs lie above the windows, with real glass: what is behind
them shows through, blurred. RyOS's own panel is a program of its own (`--panel`), and is started again if it ends. Windows lie freely, as in KDE. Drag one to the left or right edge for half of the screen, to the top
for all of it, to a corner for a quarter. They have title bars, shadows and round corners, and move smoothly. There are
six workspaces (the panel can make it one to ten), and Alt+Tab shows the windows to choose from. Click a window to bring it forward and give it keyboard focus.
Menus, clipboard transfers and pointer capture for games work. On supported hardware,
the compositor can import GPU buffers from Firefox and games without copying the
pixels through the CPU. A software renderer is available when GPU rendering is
unavailable. Older apps, which speak X11, open like all others ([more](#older-apps-x11)). The screen can be locked
([more](#lock)). See the [remaining limitations](#not-there-yet) before trying a session.

## Try it

    zig build -Doptimize=safe
    scripts/sandbox.sh out/try --size 2560x1440 --scale 1.25 --after 3 --picture /out/p.png -- tally -- lull

The picture is then in `out/try/p.png`. The sandbox has its own runtime folder and HOME, and no network or sound. The
graphics card is only in it with `CARD=1` in front, and then `--draw card` uses it. `--draw processor` never does.
`NAMES=1` shows it this account's apps and icons, `NET=1` lets it use the network, `--panel PROGRAM` starts a panel,
and `--hands FILE` moves the mouse, turns the wheel, types and takes pictures ([`src/act.zig`](src/act.zig) has the words).

On the real screen: press Ctrl+Alt+F3, log in, and start `scripts/try.sh`. It ends by itself
after four minutes. The panel, Firefox, tape, Folio and Ghostty open in it, with data of their own; the other apps and a game are in the launcher.
It runs the copies in `out/real` (`ryo-cage`, `ryo-panel`, `ryo-settings` with its `.desktop` file and icon): `scripts/ready.sh` builds the new ones and puts them there. (`scripts/try-as-root.sh`
starts it from the desktop. It practises out of sight first, and only takes the screen if every window opens.) **Ctrl+Alt+Backspace always ends it.** Ctrl+Alt+F-keys show the other text screens and desktops.

The virtual machines in `scripts/vm` have a screen nobody sees, a network that isn't there and no sound. `vm.py choices` changes
the settings of a running one: another size, scale and brightness, a try that ends by itself, a file with a mistake.

## Keys

| Keys | What they do |
| --- | --- |
| Meta + an arrow | half of the screen; two arrows make a quarter |
| Meta+Page Up, Meta+Page Down | fill the screen and back; put away |
| Meta+Shift+F | the whole screen, without a title bar |
| Alt+Tab, Alt+` | the next window; the next one of the same app |
| Alt+F4 | close |
| Meta+L | lock, if there is a lock screen (`--lock`) |
| Meta+1 to 9 and 0, Ctrl+F1 to F4 | go to a workspace; with Meta+Shift the window goes there |
| Meta+Ctrl + left or right | the workspace beside this one; with Shift the window comes along |
| Meta+D | show the desktop, and back |
| Meta alone, Meta+Space | the launcher; the search, if there is a panel |
| Meta+I | Settings, if there is a panel |
| Meta+Shift+S, or Print | freezes the screen to take a picture of an area, a window or all of it ([more](#pictures-of-the-screen)) |
| Shift+Print; Meta+Print or Alt+Print | the whole screen at once; the window in use at once |
| the volume keys | louder, quieter, silent, microphone off; the panel does it |
| Meta + dragging | move a window from anywhere in it; with the right button, change its size |
| Meta+Ctrl+Escape | click an app that hangs to end it |

The keys for the search, the desktop, Settings, the clipboard history and pictures of the screen can be others: a person chooses them in Settings. An app that asks for all keys
gets ours too while it is in use, except Ctrl+Alt+Backspace and those of the text screens.

## The look

The look is data, not code: `~/.config/ryo/style.zon`, or the file after `--style`. Without one the built-in look is used.
A change shows as soon as the file is saved; a file with a mistake is refused, with a message, and the old look stays.
[`src/style.zon`](src/style.zon) holds every setting with its built-in value.

## What a person chooses

That is in `~/.config/ryo/settings.zon`, or the file after `--settings`. Settings and the panel write it, ryo-cage only reads it.
It counts at once, without a restart, and a file with a mistake changes nothing. [`src/choices.zig`](src/choices.zig) has the names:
dark or light (or by the hour: light from 7 to 19), colours, motion, wallpaper, where windows open, what gives them the keys, snapping, mouse,
touchpad, keyboard, our own keys, and each display's size, beat, scale and brightness.

- What the file leaves out is as the design or this computer says.
- **A display that is only tried out (`trial`) goes back by itself after 17 seconds,** whether Settings is still there or not.
- Brightness makes the colours darker in the graphics card. The monitor's own light stays as it is.
- **The wallpaper** is painted beside all else and then fades in, so nothing stops for it. The person's own pictures are PNG files in `~/.local/share/ryo/walls`.
- **Windows open where the last one of their app and size was.** That is in `~/.local/state/ryo/places.zon`, written only when a window closes
  somewhere else than before. Empty the file or delete it, and all is forgotten.
- A smaller screen pushes windows into sight. With room again they go back, unless somebody moved them.

## How it works

One thread, one loop. A turn is: read what the apps ask, do it, draw what changed, send the answers.

| File | What it does |
| --- | --- |
| `main.zig`, `options.zig`, `socket.zig` | the loop, the command line, the socket apps connect to |
| `wire.zig` | one app's connection; checks the form of every message |
| `client.zig` | what each request does; checks its meaning |
| `surface.zig`, `window.zig` | what an app shows: pictures, parts, windows, and where a window goes |
| `pair.zig` | a window and its page count together when the size changes; Firefox draws the page as a part of its own |
| `objects.zig` | an app's memory, and our copy of its picture |
| `paint.zig`, `region.zig` | finds what changed and draws only that |
| `screen.zig`, `pace.zig` | the screen, and when it draws: as late as is safe |
| `card.zig`, `gl.zig` | drawing with the graphics card (OpenGL ES), and the kinds of pictures it takes from apps |
| `sync.zig` | waiting for the card without stopping: which picture is finished when |
| `real.zig` | the real screen: ties the next five together |
| `monitor.zig`, `drm.zig` | the monitor and its mode; hands pictures to the graphics card. The kernel's side of it |
| `rest.zig` | nobody is there: the picture gets dark, the monitor goes off, the computer sleeps; apps that keep it awake or ask for it |
| `seat.zig` | asks the login service (logind) for the screen, keyboard and mouse |
| `input.zig` | keyboards, mice and touchpads, through libinput; the keys that always work |
| `keyboard.zig` | the keyboard's layout, Shift and the like, through libxkbcommon |
| `focus.zig` | who gets the mouse and the keys; open menus; dragging windows and their edges; Alt+Tab |
| `shortcuts.zig`, `arrange.zig` | which keys are ours; halves, quarters, edges that hold |
| `scene.zig` | everything on the screen in its order, and how it moves |
| `trim.zig` | draws title bars, shadows and the Alt+Tab panel |
| `wallpaper.zig` | the desktop behind it all: our paintings (`parts/walls`, the same as in Settings), or a person's own picture (`parts/pictures`) |
| `style.zig` | reads the look from its file |
| `choices.zig`, `wishes.zig`, `file.zig`, `clock.zig` | what a person chose, over the look; both files read again when they change; dark and light by the hour |
| `places.zig` | where the windows of each app were |
| `act.zig` | `--hands FILE`: pretend hands and a camera, to try real apps unseen |
| `hold.zig` | a game holds the mouse, or keeps it inside a part of its window |
| `popup.zig` | where a menu goes |
| `layer.zig` | panels, launchers and what opens from them: where they go and what room they keep free (wlr-layer-shell) |
| `frost.zig` | the glass: what is behind a panel, or behind any app that asks for a blur (`ext-background-effect-v1`), blurred |
| `panel.zig` | starts the panel and [the parts](parts/README.md), and again when they end |
| `shell.zig` | the panel program: tells it of windows, workspaces and keys, and its dock whether a window lies there or the mouse is at the edge (`protocols/ryo-desk-v1.xml`), does what it asks |
| `x11_host.zig` | starts Xwayland when the first older app comes, and notices its end |
| `x11.zig`, `x11_wm.zig` | our line to it, in X11's own language; what older windows are and want, joined with ours |
| `x11_share.zig` | copy and paste between older apps and all others |
| `share.zig` | copy and paste, and the panel's line to the clipboard |
| `capture.zig` | pictures of the screen: freezing it, choosing, and handing the picture to the panel |
| `cursor.zig` | the arrow, the hand and the other pictures of the mouse |
| `timing.zig` | how long each picture took and when it was seen |
| `server.zig` | holds it all together; never waits, never asks for the time |

Rules it keeps:

- **An app can't stop the others.** Each gets a limited share of a turn, of memory and of waiting messages. One that
  breaks a rule is told why and cut off.
- **An app's memory is never mapped, only read.** An app that makes its file shorter can't crash us.
- **Drawing a part gives the same pixels as drawing all.** A test holds it to that.
- **What is typed or copied stays between the person and the app in use.** Other apps can't read it, and we keep none of it. The panel alone
  is told what is copied, for the clipboard history, and a test holds us to that; what is only marked stays between the apps.
  Older apps are the exception, but only among themselves (see [below](#older-apps-x11)).
- **The card and the processor draw the same picture.** At most three steps of a colour apart; tests compare them.
- **Without the card everything works, but windows jump to their new place** instead of moving there.
- **An app that is slow in the card holds up nobody.** Its old picture stays until the new one is finished.
- **A new size is seen only when it is drawn.** A page that is still drawn for the old size isn't stretched and leaves
  no black strip: the window waits for it, but at most 0.15 seconds.
- **A window in the hand is one piece.** It is as large as what its app has really painted, so nothing at its edge is made up,
  stretched or left empty (`window.zig`, `leads`). It is asked for one size in each picture, just before apps begin with
  their next one: so a browser with a film follows about as closely as it can.
- **Every free window has the same four round corners and the same shadow,** and both are ours. What an app draws around itself
  isn't seen: while it is pulled, that is often for another size than its page.
- **An app's word that it is solid is not believed.** Browsers say it of a new size before they have drawn it, and that
  gave black strips. Only the kind of the picture counts: has it room for see-through pixels or not. The one use of it: in the
  hand it tells how much of a page is painted.
- **A window that gets another place shows the live app from the first moment.** What it was before lies over it and melts
  away, the sooner the more it would be stretched.
- **Full screen is one soft change.** Sites rebuild themselves for it in several steps, and a film jumps with each. So what was
  there stays as it is until the page is quiet (0.07 seconds, at most 0.3), and then the new one fades in (`scene.zig`, `Swap`).
- **A crash of the graphics card is survived.** It is started again; if that fails too, ryo-cage ends and the text screen is back.
- **Nothing to do means no work at all.**
- **The real screen is never kept dead.** A card that refuses gets a simpler request, one that keeps quiet is given up
  after three seconds, and a hang ends by itself after five. The login service then puts the text screen back.

## Pictures of the screen

The key freezes everything as it is, a playing video too, and nothing is lost by it: the apps go on behind the frozen picture. Then:

| | |
| --- | --- |
| drag | choose an area; pull its edges, move it from the inside; the arrows move it by a step, with Shift by one dot, with Alt they change its size |
| `A`, `W`, `S` | an area, a window, the whole screen; the bar at the bottom does the same |
| hold Shift | shows closely what the mouse is on |
| `P` | the mouse pointer is in the picture, or not |
| Enter, Space, Ctrl+C, a double click inside the area | take it |
| a click on a window, or Tab and Enter | that window alone, whole, also where another one covers it |
| the right button, Escape | begin again; away |

ryo-cage freezes and cuts; the bar, the file, the clipboard and the message are the panel's work. Without a panel that knows how, the keys do nothing.
Only the panel gets a picture. No other app can take one, and none can put anything over the frozen screen.

## Older apps (X11)

Many apps speak X11 and not Wayland: Steam and its games, some Electron apps, older GTK and Qt programs. Xwayland, which
is part of every Linux desktop, translates for them, and ryo-cage is its window manager. Nothing needs to be set up:
`DISPLAY` is there for every app. As long as none uses it there is only a socket. With the first app Xwayland starts, and it ends
60 seconds after the last one has left. If it crashes, its windows are gone, and the next app starts it again.

- **They look and behave like all others:** title bar (unless they draw their own), corners, shadow, halves, workspaces, Alt+Tab, places.
- **Size and picture come together.** The app is told a new size and says when it has drawn it (`_NET_WM_SYNC_REQUEST`); until then
  Xwayland passes on nothing. One that doesn't answer within a second isn't waited for any more.
- **They are always sharp.** They count in the screen's pixels and are told how large to draw (`Xft.dpi`, XSETTINGS), as in KDE. An app too
  old to listen is small on a screen with 150 %, but never blurred.
- **What they can see:** older apps can watch each other: keys, windows, copies. That is how X11 is made. Of the other apps
  they see nothing: no window, no key typed there, and what was copied there only while an older app is in use.

Which one an app uses: `XDG_SESSION_TYPE=wayland` is set, so those that can do both choose Wayland.

## Tests

    scripts/x11-check.sh                            # real older apps with a real Xwayland, unseen: 25 lines, all must say "ok"
    scripts/x11-mutate.sh                           # breaks what is there for them on purpose; every line must say "caught"
    zig build test                                  # all; Mesa's driver draws, with the processor
    zig build test -Doptimize=safe -Dfuzz-rounds=8000 -Dseed=1   # many more random apps
    scripts/mutate.sh                               # breaks the code on purpose; every line must say "caught"
    scripts/mutate-parts.sh                         # the same for the parts
    scripts/reach.sh                                # which requests the random test reaches
    zig build test -Dcard=/dev/dri/renderD128       # the same with the real card and its own driver; run both, they are strict about different things
    CARD=/dev/dri/renderD128 scripts/mutate.sh =    # the broken lines that only a real card notices

With the card, on the RTX 3060 (2026-12-23): a 3D game and Firefox with a moving 3D picture at 2560x1440 and 144 Hz, in
memory: 0.1 to 0.2 ms of the processor and 0.5 to 0.7 ms of the card per picture, 0 of 1380 and 1 of 1809 late.
On the real screen (1920x1080, 60 Hz, 8 minutes of Firefox with YouTube, the game, tape, lull and Tally): 28 of 27437 pictures
one beat late, 0.4 ms of the processor and 1.3 ms of the card for most pictures, 5 ms from the start of drawing to the
screen, 123 MB. In the late ones the card was busy with the apps' own drawing and took longer than expected.

Before that, with the processor:

On an RTX 3060 at 1920x1080 and 60 Hz (2026-12-23, 45 seconds, the calculator and a moving box): 2 of 2689 pictures came
one beat late, 0.4 ms to draw one, 1.8 ms from the start of drawing to the screen, 11 MB.
With Tally, lull and tape in real use for three minutes: 18 of 5905 came late; 0.7 ms to draw one (5 ms when
much of the screen changes), 7 ms from the start of drawing to the screen, 19 MB. Why those 18 were late isn't known yet.

Next to KWin, 2560x1440 at 144 Hz, no real screen, look switched off (2026-12-23, 3 runs, middle one): of 720 beats, 2 had no new
picture with 20 windows and 2 while windows open and resize (KWin 0 and 0); 14 with a full-size window drawn without the card (KWin 0),
which also costs 4.0 ms a picture against KWin's 2.8. One run in three was much worse in two of these scenes (61 and 75).

The screen part is tested in a virtual machine with a screen nobody sees. It borrows this computer's kernel and /usr,
and writes pictures and logs to `out/vm`:

    zig build && zig build spin
    scripts/vm/vm.py direct                         # picture, cursor, timing, the key that quits
    scripts/vm/vm.py apps                           # Tally, lull, Folio, KWrite and a GTK window: clicks, typing, menus, copying
    scripts/vm/vm.py card                           # the card's picture against the processor's (a pretend card)
    scripts/vm/vm.py firefox                        # Firefox: held mouse, typing, copying, menus
    scripts/vm/vm.py game                           # Neverball from out/game: held mouse
    scripts/vm/vm.py tape                           # tape with a made-up list and a test video (needs ../tape); thin black lines over the video come from there: old builds have them too, a real card doesn't
    scripts/vm/vm.py login                          # the login service, other text screens and back, a hard kill, and the try-out script
    scripts/vm/vm.py sleep                          # real sleep from a small disk of its own: the power button, `systemctl suspend`, the key for sleep
    PART=clock scripts/vm/vm.py sleep               # nobody is there: the monitor goes off after a minute, the computer sleeps after two
    scripts/vm/faults.sh                            # broken copies and both cursors; every line must say "ok"
    scripts/check-headers.sh                        # our numbers against the system's headers

## Lock

`--lock PROGRAM` names the lock screen: a program that speaks `ext-session-lock-v1`, the standard one. Ryo-cage starts it when the
screen is to be locked: on Meta+L, when the login service asks (`loginctl lock-session`), before the computer sleeps, and some
minutes after the screen went dark (the `lock` choices). Without `--lock` other programs can lock too, such as swaylock.

Ryo-cage does the hiding itself, so a fault never opens the screen. From the first moment nothing of the desktop is shown, not
even in a screenshot or a shared screen, and no key or click reaches an app. If the lock screen is slow, the screen is plain; if
it ends, or hasn't locked after five seconds, the screen stays locked and the program is started again. Only the program that holds the lock can open it, by
saying so.

Once it is open, the desktop is there at once, and the lock's last picture fades over it. A lock screen may lay pictures over
each other and change how much of each is seen (`wp_alpha_modifier_v1`, for every app): a light can breathe without being
painted again.

## Not there yet

- One monitor, chosen at the start. Plugging and unplugging isn't followed yet.
- A lock screen, and a login screen. After sleep the desktop is simply there again.
- Sleep that is written to the disk (hibernation).
- If the panel starts anew, it no longer knows which apps wanted the screen to stay on.
- Recording the screen or sharing it in a call, and screenshots by other apps: only RyOS's own way works.
- A message that is still on the screen, also that of the last screenshot, is in the next one.
- All windows at a glance (Meta+W in KDE) and the menu of a title bar (Alt+F3).
- Dragging a file or a text from one app to another is called off at once. So is pasting with the middle button.
- Touch screens, drawing tablets with a pen, and keyboards for Chinese or Japanese.
- Of older apps (X11): dragging something between one of them and an app that isn't; windows with a shape of their own are
  shown whole; one that wants attention isn't marked in the panel; its icon comes from its `.desktop` file only.
- A window that fills the screen is still drawn once by us; it isn't handed to the monitor directly yet.
- An app that piles up thousands of see-through windows over the whole screen can still make drawing slow.
