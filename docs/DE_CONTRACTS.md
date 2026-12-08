# Desktop-environment contracts: what apps expect, how GNOME and KDE do it, how we bridge it

Written 2026-12-08 for the `de` project (see `../PLAN.md`): Fedora Minimal + Hyprland + an all-in-one Zig core
with embedded Lua.

This is a reference, not a plan change. Where a fact here conflicts with `PLAN.md`, the conflict is called out
in **§0 Key findings** so the user can decide.

**How sure each fact is.** Most of this comes from the freedesktop/Wayland specs and the GNOME/KDE sources as
known up to mid-2026. Facts checked on this PC or online on 2026-12-08 are marked ✅. Facts that must be checked
on the target Hyprland build before code depends on them are marked ⚠. Everything else is spec-level knowledge
that has been stable for years.

---

## Contents

- [§0 Key findings](#0-key-findings)
- [Part 1. Inventory of contracts](#part-1-inventory-of-contracts)
  - [1.0 The four transport layers and session bootstrap](#10-the-four-transport-layers-and-session-bootstrap)
  - [C1 Windowing and shell surfaces](#c1-windowing-and-shell-surfaces)
  - [C2 Idle, idle-inhibit and the ScreenSaver interface](#c2-idle-idle-inhibit-and-the-screensaver-interface)
  - [C3 Session lock and PAM](#c3-session-lock-and-pam)
  - [C4 XDG Desktop Portals](#c4-xdg-desktop-portals)
  - [C5 Notifications](#c5-notifications)
  - [C6 System tray](#c6-system-tray)
  - [C7 Clipboard and primary selection](#c7-clipboard-and-primary-selection)
  - [C8 Screenshots and screen capture](#c8-screenshots-and-screen-capture)
  - [C9 Polkit authentication agent](#c9-polkit-authentication-agent)
  - [C10 Secrets and keyring](#c10-secrets-and-keyring)
  - [C11 Media controls (MPRIS)](#c11-media-controls-mpris)
  - [C12 Audio and OSD](#c12-audio-and-osd)
  - [C13 Removable drives](#c13-removable-drives)
  - [C14 Power, sleep, lid and session lifecycle](#c14-power-sleep-lid-and-session-lifecycle)
  - [C15 App discovery, MIME, launching and autostart](#c15-app-discovery-mime-launching-and-autostart)
  - [C16 Cross-toolkit theming](#c16-cross-toolkit-theming)
  - [C17 Input methods and emoji](#c17-input-methods-and-emoji)
  - [C18 Smaller contracts that are easy to forget](#c18-smaller-contracts-that-are-easy-to-forget)
- [Part 2. How GNOME and KDE Plasma implement them](#part-2-how-gnome-and-kde-plasma-implement-them)
- [Part 3. Bridge plan for Fedora Minimal + Hyprland + Zig/Lua](#part-3-bridge-plan-for-fedora-minimal--hyprland--ziglua)
- [Appendix A. Test commands](#appendix-a-test-commands)
- [Appendix B. Open questions and unverified items](#appendix-b-open-questions-and-unverified-items)
- [Appendix C. Sources](#appendix-c-sources)

---

## §0 Key findings

1. ✅ **Fedora 45 does not ship Hyprland.** The cached Fedora 45 `fedora` + `updates` metadata on this PC has
   `hyprlang`, `hyprcursor`, `hyprgraphics`, `hyprland-protocols-devel` and a stale `hyprutils` (`fc43`), but
   **no `hyprland`, no `xdg-desktop-portal-hyprland`, no `hypridle`, `hyprlock`, `hyprpolkitagent` or `uwsm`**.
   Fedora Bugzilla shows `hyprland` was orphaned in July 2025 and retired in rawhide on 2025-09-30, and the
   portal package was headed the same way. Today Hyprland on Fedora means a COPR (`sdegler/hyprland`,
   `solopasha/hyprland`, `nett00n/hyprland` and others exist) or building it ourselves.
   This conflicts with `PLAN.md` ("Hyprland (from Fedora repos)", "no stale packages, no custom package
   maintenance"). **It is the user's call**: pick a maintained COPR (check that it has a Fedora 45 chroot and
   recent builds), build Hyprland in our install script, or reconsider the compositor. Fedora 45 does ship
   `sway 1.12`, `niri 26.04`, `labwc 0.20.2` and `xdg-desktop-portal-wlr 0.9.0`.
2. ✅ **Hyprland 0.55+ is configured in Lua** (`~/.config/hypr/hyprland.lua`; `hyprland.conf` is legacy and is
   being dropped). Latest release seen: v0.57.2. That is good news for us: our Lua theme layer can write a
   `require()`-able module that Hyprland hot-reloads on save. Hyprland IPC command syntax may also have shifted,
   so the "thin, version-checked IPC wrapper" in `PLAN.md` matters even more.
3. **Frosted blur behind our panel cannot be done client-side.** A Wayland client never sees the pixels behind
   it. The blur must come from Hyprland (a layer rule that blurs our layer-shell namespaces, with an alpha
   threshold so squircle corners stay clean). Our Zig code draws the squircle shape, tint and border; Hyprland
   does the blur. The new staging protocol `ext-background-effect-v1` (✅ present in wayland-protocols 1.50 on
   this PC) is the future standard way; Hyprland support is ⚠ unknown.
4. **Six contracts have no good small daemon and must live in our shell to feel like KDE/GNOME:**
   notifications, tray host + watcher, clipboard history with persistence, frozen-screen screenshots,
   lock screen, and OSDs. Four more should be in the shell for cohesion but can start as a stock daemon:
   polkit agent, idle manager + `org.freedesktop.ScreenSaver`, MPRIS/media keys, and a small portal backend for
   `Settings` (dark mode + accent) and `Inhibit`.
5. **Everything else should be stock Fedora daemons:** PipeWire/WirePlumber, `xdg-desktop-portal` +
   `-hyprland` + `-gtk`, `gnome-keyring` (with its PAM module at login), `polkit`, `udisks2` (+ `gvfs`),
   `upower`, `tuned-ppd`, `systemd-logind`, `fcitx5` (optional). Their versions on Fedora 45 are listed in §3.1.
6. **The single most common breakage on Hyprland is session bootstrap**, not any one protocol: if
   `WAYLAND_DISPLAY`, `XDG_CURRENT_DESKTOP` and `HYPRLAND_INSTANCE_SIGNATURE` are not imported into the
   systemd user manager and D-Bus activation environment, portals start without a display, screen sharing
   hangs for ~25 s, and file pickers never appear. See §1.0.
7. **Chromium/Electron store passwords in plaintext-equivalent "basic" storage on desktops they don't
   recognise** unless told `--password-store=gnome-libsecret`. This hits Brave, VS Code and other Electron apps
   under `XDG_CURRENT_DESKTOP=Hyprland`. See C10 and §3.6.
8. **Our D-Bus names collide with Plasma's when testing nested inside KDE.** `org.freedesktop.Notifications`,
   `org.kde.StatusNotifierWatcher` and `org.freedesktop.ScreenSaver` are already owned on the host session bus.
   Nested tests need a private bus and a private `XDG_RUNTIME_DIR` (which the standing rules already require).
9. **Make the lock screen a separate process of the same binary.** If the all-in-one shell crashes while
   locked, Hyprland keeps the session locked (secure) but shows a "lock screen crashed" screen. A Lua error in a
   panel widget must never be able to take the locker down with it.
10. ✅ **polkit 127 on Fedora 45 uses a socket-activated helper** (`polkit-agent-helper.socket` +
    `polkit-agent-helper@.service`, plus the classic `polkit-agent-helper-1`). Link `libpolkit-agent-1` instead of
    re-implementing the private helper protocol, which changed in polkit 126/127.

---

# Part 1. Inventory of contracts

Each contract lists: **what apps expect**, **the exact names** (Wayland globals, D-Bus names/paths/methods,
files), and **behaviour details** that decide whether it feels right. GNOME/KDE implementations are in Part 2.
Our bridge is in Part 3.

## 1.0 The four transport layers and session bootstrap

| Layer | Who serves it | Examples |
|---|---|---|
| Wayland globals (compositor socket `$WAYLAND_DISPLAY`) | the compositor; shells are privileged clients | `xdg_wm_base`, `zwlr_layer_shell_v1`, `ext_session_lock_manager_v1`, `ext_data_control_manager_v1` |
| Session D-Bus (`$DBUS_SESSION_BUS_ADDRESS`, usually `unix:path=/run/user/$UID/bus`) | per-user daemons and the shell | Notifications, tray, portals, MPRIS, secrets, ScreenSaver |
| System D-Bus | root daemons; access controlled by polkit | `org.freedesktop.login1`, `UDisks2`, `UPower`, `NetworkManager`, `PolicyKit1` |
| Files and env vars (XDG Base Dir and friends) | specs; read by every toolkit | `.desktop` files, `mimeapps.list`, icon themes, `gtk.css`, `kdeglobals`, `user-dirs.dirs` |

### Session bootstrap contract (prerequisite for everything)

What GNOME (`gnome-session`) and KDE (`startplasma-wayland` + `plasma-workspace` systemd units) do and what we
must reproduce:

1. **Environment** that the compositor knows must reach the systemd user manager and D-Bus activation:
   `WAYLAND_DISPLAY`, `DISPLAY` (XWayland), `XDG_CURRENT_DESKTOP`, `XDG_SESSION_TYPE=wayland`,
   `XDG_SESSION_DESKTOP`, `HYPRLAND_INSTANCE_SIGNATURE`, plus anything we set for toolkits
   (`QT_QPA_PLATFORMTHEME`, `XCURSOR_THEME`, `XCURSOR_SIZE`, IME vars).
   Mechanism: `org.freedesktop.systemd1.Manager.SetEnvironment` and
   `org.freedesktop.DBus.UpdateActivationEnvironment` (what `systemctl --user import-environment` and
   `dbus-update-activation-environment --systemd` call).
2. **`graphical-session.target`** must become active so units with `PartOf=graphical-session.target`
   (portals, `gnome-keyring` user units, `xdg-desktop-portal-gtk`, `xwaylandvideobridge`, …) start and stop with
   the session. `graphical-session.target` has `RefuseManualStart=yes`, so the convention (sway-systemd, uwsm,
   KDE, GNOME) is a session-specific target, e.g. `ryos-session.target` with
   `BindsTo=graphical-session.target`, started after the env import, stopped at logout.
3. **`XDG_CURRENT_DESKTOP`** is colon-separated and is read by: portal backend selection
   (`<desktop>-portals.conf`), `OnlyShowIn=`/`NotShowIn=` in `.desktop` files, `$desktop-mimeapps.list`,
   Chromium's keyring and theme heuristics, `xdg-open`, Qt platform-theme auto-selection. Hyprland sets
   `Hyprland`. Recommendation: keep `Hyprland` first (portal configs and docs assume it). Do **not** fake `GNOME`
   or `KDE`: apps then call GNOME/KDE-private D-Bus APIs that don't exist.
4. **Session registration with logind** is done by the greeter's PAM stack (`pam_systemd`) and gives
   `XDG_SESSION_ID`, `XDG_RUNTIME_DIR`, seat/VT ownership. The compositor takes devices through
   `org.freedesktop.login1.Session.TakeControl`/`TakeDevice` (Hyprland via aquamarine/libseat).
5. **Logout tears down** the target, so per-session daemons don't leak into the next login.

---

## C1 Windowing and shell surfaces

### What apps expect (served by the compositor)

| Protocol (global interface) | Purpose | Notes |
|---|---|---|
| `xdg_wm_base` (xdg-shell) | toplevels and popups | `app_id` must equal the `.desktop` file id (minus `.desktop`) for icon/notification/portal matching |
| `zxdg_decoration_manager_v1` | server- vs client-side decorations | Hyprland answers "server side" and draws no title bar, matching the plan's "no title bars". GTK apps with header bars still draw their own |
| `xdg_activation_v1` | focus hand-off tokens | `XDG_ACTIVATION_TOKEN` env var for launched apps; needed for "click notification → app raises" |
| `wp_fractional_scale_manager_v1` + `wp_viewporter` | crisp fractional scaling | GTK4, Qt 6, Chromium/Electron use it |
| `wp_cursor_shape_manager_v1` | compositor draws named cursors | makes cursors identical across toolkits |
| `zwp_idle_inhibit_manager_v1` | "don't blank while this surface is visible" | video players, games (C2) |
| `zxdg_exporter_v2` / `zxdg_importer_v2` (xdg-foreign) | parent a portal dialog to an app window | portals pass `parent_window = "wayland:<handle>"`; ⚠ check Hyprland exposes it |
| `xdg_dialog_v1`, `xdg_toplevel_icon_manager_v1`, `xdg_toplevel_tag_manager_v1` | modal hint, per-window icon, stable window tag | newer; nice-to-have |
| `wp_linux_drm_syncobj_manager_v1` | explicit sync | ✅ in Hyprland since 0.42; removes NVIDIA flicker for XWayland/Electron |
| `wp_security_context_manager_v1` | tag sandboxed (Flatpak) connections | compositor can then hide privileged globals from sandboxed apps |
| XWayland | X11 apps | Hyprland runs it; clipboard and primary selection are bridged by the compositor |

### What a shell needs (privileged client protocols)

| Protocol | Purpose for us |
|---|---|
| `zwlr_layer_shell_v1` (v4/v5) | panel, wallpaper, launcher, notification cards, OSD, screenshot overlay. Layers: `background`, `bottom`, `top`, `overlay`. Per-surface `namespace` string is what Hyprland layer rules (blur, no animation) match on. `keyboard_interactivity`: `none` / `exclusive` / `on_demand` (v4). `exclusive_zone` reserves space (floating bottom bar: zone = bar height + margin) |
| `xdg_popup` via `zwlr_layer_surface_v1.get_popup` | tray menus and widget popups anchored to the bar |
| `hyprland_focus_grab_v1` | ⚠ Hyprland-specific: "dismiss popup when user clicks anywhere else", the KDE/GNOME popup behaviour |
| `zwlr_foreign_toplevel_manager_v1` | list windows + activate/close/minimize/fullscreen requests; works on other wlroots-style compositors too |
| `ext_foreign_toplevel_list_v1` | standard read-only window list with stable `identifier` (needed as a capture source in C8) |
| `ext_workspace_manager_v1` | standard workspace list (✅ Hyprland added it around 0.50) |
| Hyprland IPC sockets | richer than any protocol: `$XDG_RUNTIME_DIR/hypr/$HYPRLAND_INSTANCE_SIGNATURE/.socket.sock` (request/response, `j/` prefix = JSON, `[[BATCH]]` for several) and `.socket2.sock` (event stream, one `EVENT>>DATA` per line: `workspacev2`, `activewindowv2`, `openwindow`, `closewindow`, `movewindowv2`, `windowtitlev2`, `urgent`, `fullscreen`, `monitoraddedv2`, `focusedmonv2`, `activelayout`, `screencast`, `configreloaded`, …). ⚠ Event names change between releases: version-check with `j/version` at startup |
| `hyprland_toplevel_export_v1` or `ext_image_copy_capture` + toplevel source | window thumbnails (dock previews, Alt-Tab) |
| `zwlr_output_power_management_v1` | DPMS off/on (or Hyprland's `dpms` dispatcher) |
| `zwlr_output_manager_v1` | display arrangement (Settings app); Hyprland also accepts monitor config via IPC/Lua |

### Behaviour details that matter

- **Window ↔ app identity.** `app_id` (Wayland) or `WM_CLASS` (XWayland) → Hyprland `class`/`initialClass` →
  `.desktop` file. Matching order used by KDE's task manager: exact desktop id → `StartupWMClass` → lowercase
  id → `Exec` basename → `Name`. Common mismatches: Chromium/Brave PWAs (`brave-<hash>-Default`), Electron apps
  reporting `electron` or their `package.json` name, Flatpak reverse-DNS ids, AppImages with no installed
  `.desktop` file (T3 Code is one, see §3.6).
- **Minimise** does not exist in Hyprland as a state. "Click the focused dock icon to hide it" maps to moving
  the window to a special workspace and back.
- **Multi-monitor:** one layer surface per `wl_output`; handle `wl_registry.global_remove` (hot-unplug) without
  crashing. Fullscreen windows cover `top` but not `overlay`.

---

## C2 Idle, idle-inhibit and the ScreenSaver interface

Three separate inputs decide "is the user idle":

| Source | Contract |
|---|---|
| Input activity | `ext_idle_notifier_v1` (Wayland). `get_idle_notification(timeout_ms, seat)` respects inhibitors; v2 adds `get_input_idle_notification` that ignores them. Events `idled` / `resumed` |
| Surface inhibitors | `zwp_idle_inhibit_manager_v1`: compositor-side; suppresses `idled` while the inhibiting surface is visible |
| D-Bus inhibitors | **`org.freedesktop.ScreenSaver`** on the session bus, objects **`/org/freedesktop/ScreenSaver`** and **`/ScreenSaver`** (apps use both). Methods `Inhibit(s application_name, s reason) → u cookie`, `UnInhibit(u cookie)`, `Lock()`, `GetActive() → b`, `SetActive(b) → b`, `GetActiveTime() → u`, `SimulateUserActivity()`; signal `ActiveChanged(b)`. Chromium/Electron (video calls, YouTube), Firefox and mpv use it. Legacy: `org.freedesktop.PowerManagement.Inhibit` at `/org/freedesktop/PowerManagement/Inhibit` |
| Portal | `org.freedesktop.portal.Inhibit` (flags 1 logout, 2 user-switch, 4 suspend, 8 idle) → whichever backend implements `org.freedesktop.impl.portal.Inhibit` |
| logind | `Inhibit("idle", …)` locks; `ListInhibitors()` shows them |

**Behaviour details:** drop an inhibitor when its owner's unique bus name vanishes (`NameOwnerChanged`), since
some apps never call `UnInhibit`. Show active inhibitors somewhere (KDE's battery/power applet lists "Brave is
inhibiting sleep: Playing audio"). Typical ladder: dim at N s → lock at N+M → DPMS off → (laptop) suspend.

---

## C3 Session lock and PAM

### `ext-session-lock-v1` (the only correct way on Wayland)

1. Bind `ext_session_lock_manager_v1`, call `lock()` → `ext_session_lock_v1`.
2. For **every** output, `get_lock_surface(surface, output)`; reply to each `configure` with a frame.
3. Wait for the `locked` event. Only then is the screen guaranteed hidden (the compositor blanks everything
   until lock surfaces are drawn). If you get `finished` instead, another locker exists or the lock was refused.
4. On successful auth: `unlock_and_destroy()`. Destroying without unlocking, or crashing, leaves the session
   locked (by design). Hyprland then shows its "lock screen crashed" screen and needs a new locker to take over
   (`misc:allow_session_lock_restore`; 0.56 added `hl.clear_crashed_lockscreen()` in the Lua config ✅).
5. Handle outputs added while locked (new lock surface) and removed (✅ 0.57.1 fixed a protocol error here).

### PAM conversation

- Service file `/etc/pam.d/<ourlocker>`. Fedora's `swaylock` ships `auth include login`-style files; mirror an
  existing locker's file rather than inventing one.
- Call order: `pam_start(service, user, &conv)` → `pam_authenticate` → `pam_setcred(PAM_REFRESH_CRED)` (refreshes
  Kerberos tickets/keyrings) → `pam_end`. Run it on a worker thread: modules block (fingerprint can block for
  seconds; `pam_faillock` sleeps on failure).
- The conversation function receives `PAM_PROMPT_ECHO_OFF` (password), `PAM_PROMPT_ECHO_ON`, `PAM_ERROR_MSG`,
  `PAM_TEXT_INFO` ("Place your finger…", "account locked due to 3 failed logins"). Show info/error messages:
  Fedora's `system-auth` includes `pam_faillock`, and a locker that hides its message looks broken.
- Zero the password buffer after use (`std.crypto.secureZero`).

### logind integration (what makes locking reliable)

| Need | Contract |
|---|---|
| `loginctl lock-session`, other tools requesting lock | signals `Lock` / `Unlock` on `org.freedesktop.login1.Session` at the caller's session path (resolve via `org.freedesktop.login1.Manager.GetSession(XDG_SESSION_ID)`) |
| Tell others we're locked | `Session.SetLockedHint(true/false)` |
| Lock **before** suspend, so resume never flashes the desktop | take a **delay** inhibitor `Manager.Inhibit("sleep", who, why, "delay") → fd` at startup; on `PrepareForSleep(true)` lock, wait for `locked` **and** a presented frame on every output, then close the fd; on `PrepareForSleep(false)` re-take it. Default `InhibitDelayMaxSec=5` |
| Fingerprint in parallel with password | GNOME runs two PAM services (`gdm-password` and `gdm-fingerprint`) at once; KDE's kscreenlocker does the same. A single stack waits on fingerprint first |

---

## C4 XDG Desktop Portals

### Architecture

- **Frontend** `xdg-desktop-portal` (✅ 1.22.1 on Fedora 45) owns `org.freedesktop.portal.Desktop` at
  `/org/freedesktop/portal/desktop` on the session bus. Apps (Flatpak always; GTK4, Qt 6, Chromium, Electron,
  Firefox often even unsandboxed) talk only to it.
- **Backends** own `org.freedesktop.impl.portal.desktop.<name>` at `/org/freedesktop/portal/desktop` and declare
  what they implement in `/usr/share/xdg-desktop-portal/portals/<name>.portal`
  (`DBusName=`, `Interfaces=`, `UseIn=`).
- **Selection** (`man portals.conf`): `<desktop>-portals.conf` then `portals.conf`, searched in
  `$XDG_CONFIG_HOME/xdg-desktop-portal/`, `$XDG_CONFIG_DIRS/xdg-desktop-portal/`, `/etc/xdg-desktop-portal/`,
  `$XDG_DATA_HOME/xdg-desktop-portal/`, `$XDG_DATA_DIRS/xdg-desktop-portal/`, where `<desktop>` is each
  lowercase element of `XDG_CURRENT_DESKTOP`. Format:
  ```ini
  [preferred]
  default=hyprland;gtk
  org.freedesktop.impl.portal.Settings=ryos;gtk
  ```
  ✅ KDE's file on this PC uses `Settings=kde;gtk;`, `Secret=kwallet`, `Notification=plasmanotify`. **Settings is
  the one interface where several backends are merged**: the first backend that has a key wins.
- **Request/Response pattern:** most calls return a `org.freedesktop.portal.Request` object path at once and
  deliver the result later in a `Response(u code, a{sv} results)` signal (0 ok, 1 cancelled, 2 other). Backends
  must honour `handle_token` and `parent_window` (`wayland:<xdg-foreign handle>` or `x11:<xid>`).
- **App identity:** Flatpak apps are identified by their sandbox; host apps by the systemd scope / cgroup name
  (`app-<desktop-id>-<n>.scope`), which is why launching into proper scopes (C15) matters.
- **Permission store:** `org.freedesktop.impl.portal.PermissionStore` (in the frontend package) remembers grants
  such as screencast restore tokens.

### The portals named in the brief

✅ = verified present on this PC's portal set (KDE/GTK) or the Hyprland backend file fetched from GitHub.

| Portal (`org.freedesktop.portal.*`) | Typical callers | Backends that implement `impl.portal.*` |
|---|---|---|
| `FileChooser` (`OpenFile`, `SaveFile`, `SaveFiles`; returns URIs; sandboxed apps get `/run/user/$UID/doc/…` paths via the Document portal FUSE mount) | Flatpak, Chromium/Electron (default on Linux when available), Firefox if `widget.use-xdg-desktop-portal.file-picker=1`, GTK4 `GtkFileDialog` in sandbox | gtk ✅, kde ✅, gnome, **hyprland ✅ (new in xdph 1.5.0, built on hyprtoolkit)** |
| `ScreenCast` (`CreateSession`, `SelectSources` {types monitor/window/virtual, cursor_mode, `persist_mode`, `restore_token`}, `Start` → PipeWire node ids, `OpenPipeWireRemote` → fd) | browsers (WebRTC), OBS, Discord, Zoom | hyprland ✅, kde ✅, gnome, wlr |
| `Screenshot` (`Screenshot(interactive)` → file URI, `PickColor`) | Flatpak screenshot tools, color pickers | hyprland ✅, kde ✅, gnome |
| `OpenURI` (`OpenURI`, `OpenFile` fd, `OpenDirectory`) | sandboxed apps; frontend resolves via `mimeapps.list` and asks `AppChooser` | frontend + gtk/kde `AppChooser` ✅ |
| `Settings` (`ReadAll(as namespaces)`, `ReadOne(s ns, s key)`, signal `SettingChanged(s ns, s key, v value)`) | libadwaita, GTK4, Qt 6, Chromium/Electron, Firefox | gtk ✅ (from GSettings), kde ✅ (from kdeglobals), gnome, **ours (planned)** |
| `Notification` (v2 since 1.19: buttons with `purpose`, `sound`, `display-hint`, `category`) | Flatpak apps, `GNotification` in sandbox | gtk ✅ (forwards to `org.freedesktop.Notifications` outside GNOME), plasmanotify ✅ |
| `GlobalShortcuts` (`CreateSession`, `BindShortcuts`, signals `Activated`/`Deactivated`) | Discord/Electron push-to-talk, OBS | hyprland ✅ (user binds them in Hyprland config as `global` binds), kde ✅ |
| `Inhibit` (`Inhibit(flags)`, `CreateMonitor` → session `State` changes: running/query-end/ending) | Flatpak media apps, GNOME apps | gtk ✅, kde ✅, gnome |
| `Background` (`RequestBackground` {autostart, commandline, dbus-activatable}, `SetStatus`) | Flatpak chat apps that want to run hidden/autostart | kde ✅, gnome; **not gtk, not hyprland** |
| `Secret` (`RetrieveSecret` → per-app master secret) | Flatpak apps using libsecret | gnome-keyring ✅, kwallet ✅, oo7-portal |
| also: `Account`, `AppChooser`, `Camera`, `Clipboard`, `DynamicLauncher`, `Email`, `InputCapture`, `Print`, `RemoteDesktop`, `Trash`, `Usb`, `Wallpaper`, `Location`, `NetworkMonitor`, `PowerProfileMonitor`, `ProxyResolver` | | ✅ interface XMLs present in `/usr/share/dbus-1/interfaces/` |

✅ `hyprland.portal` (xdph `main`, release v1.5.0): `DBusName=org.freedesktop.impl.portal.desktop.hyprland`,
interfaces **Screenshot, ScreenCast, GlobalShortcuts, InputCapture, FileChooser**,
`UseIn=wlroots;Hyprland;sway;Wayfire;river;`. xdph 1.5.0 also added workspace sharing.

### `Settings` keys every toolkit reads

Namespace `org.freedesktop.appearance`:

| Key | Type | Meaning |
|---|---|---|
| `color-scheme` | `u` | 0 no preference, 1 prefer dark, 2 prefer light |
| `accent-color` | `(ddd)` | sRGB 0..1; out-of-range = unset. libadwaita ≥ 1.6 and recent Chromium/Qt read it |
| `contrast` | `u` | 0 normal, 1 high |
| `reduced-motion` | `u` | 0 no preference, 1 reduce (newer frontends) |

Plus pass-through namespaces: `org.gnome.desktop.interface` (gtk-theme, icon-theme, cursor-theme, cursor-size,
font-name, text-scaling-factor…), which **GTK on Wayland reads through the portal** when available, and
`org.kde.kdeglobals.*` from the KDE backend.

---

## C5 Notifications

### `org.freedesktop.Notifications` (Desktop Notifications spec 1.2+)

Session bus name **`org.freedesktop.Notifications`**, object **`/org/freedesktop/Notifications`**, interface of
the same name.

| Member | Signature |
|---|---|
| `Notify` | `(s app_name, u replaces_id, s app_icon, s summary, s body, as actions, a{sv} hints, i expire_timeout) → u id` |
| `CloseNotification` | `(u id)` |
| `GetCapabilities` | `() → as` |
| `GetServerInformation` | `() → (s name, s vendor, s version, s spec_version)`; return `"1.2"` |
| signal `NotificationClosed` | `(u id, u reason)`: 1 expired, 2 dismissed by user, 3 closed by `CloseNotification`, 4 undefined |
| signal `ActionInvoked` | `(u id, s action_key)`; key `"default"` = click on the card body |
| signal `ActivationToken` | `(u id, s xdg_activation_token)`; emit **before** `ActionInvoked` so the app can raise its window |

`actions` is a flat list `[key1, label1, key2, label2, …]`. `expire_timeout`: −1 server default, 0 never.

**Hints:** `urgency` (y: 0 low, 1 normal, 2 critical), `category` (`im.received`, `email.arrived`,
`device.added`, `transfer.complete`…), `desktop-entry` (desktop id without `.desktop`; use it for icon, grouping,
per-app settings), `image-data` / `image_data` / `icon_data` (`(iiibiiay)`: width, height, rowstride,
has_alpha, bits_per_sample, channels, data), `image-path` (file URI or icon name), `resident` (b: keep after an
action is invoked), `transient` (b: don't store in history), `sound-file`, `sound-name` (freedesktop sound theme
name), `suppress-sound`, `action-icons`, `x`, `y`.

**Capabilities to advertise** (only what we really do): `body`, `body-markup` (subset: `<b> <i> <u> <a href>
<img>`), `body-hyperlinks`, `actions`, `action-icons`, `icon-static`, `persistence`, `sound`, and KDE's
`inline-reply`.

**KDE extensions** worth supporting: hint `x-kde-reply-placeholder-text`, signal
`NotificationReplied(u id, s text)` (inline reply, used by chat apps), `x-kde-urls` (as: file previews),
`x-kde-origin-name`, `x-kde-display-appname`.

### Behaviour details that decide whether it feels right

- **`replaces_id`** must update a card in place (progress, music "now playing").
- **Critical** never auto-expires and bypasses Do Not Disturb.
- **Resident vs transient:** resident stays after action; transient skips history.
- **History** keyed by `desktop-entry`, grouped per app; KDE persists it across restarts.
- **DND**: manual toggle, scheduled, and automatic while fullscreen and **while screen sharing** (KDE does this;
  Hyprland's `screencast>>1,…` IPC event tells us when).
- **Sound:** play `sound-name` from the freedesktop sound theme (`/usr/share/sounds/freedesktop/stereo/*.oga`)
  through PipeWire unless `suppress-sound` or DND.
- **Rate-limit and size-limit** `image-data` (a bad app can send 50 MB pixmaps).

### Related contracts that live next to notifications

- **Badges/progress on dock icons:** `com.canonical.Unity.LauncherEntry` signal
  `Update(s app_uri, a{sv} props)` broadcast by apps on any path (`app_uri` = `application://<id>.desktop`);
  props `count` (x), `count-visible` (b), `progress` (d), `progress-visible` (b), `urgent` (b). Electron's
  `app.setBadgeCount`, Discord, Slack, Thunderbird use it; KDE's task manager and GNOME's Dash-to-Dock show it.
- **Job progress (KDE apps):** `org.kde.JobViewServer` (Dolphin copy progress in a notification). Optional.
- **`GNotification` / `org.gtk.Notifications`:** GIO uses it only when that name exists (GNOME Shell owns it);
  otherwise it falls back to `org.freedesktop.Notifications`, or the portal inside a sandbox.

---

## C6 System tray

### StatusNotifierWatcher (the registry)

Bus name **`org.kde.StatusNotifierWatcher`**, object **`/StatusNotifierWatcher`**, interface
`org.kde.StatusNotifierWatcher`. Some apps look for `org.freedesktop.StatusNotifierWatcher` instead, so claim
both names.

| Member | Signature |
|---|---|
| `RegisterStatusNotifierItem` | `(s service)`: may be a bus name **or an object path** (libappindicator/Ayatana sends a path; then the item's bus name is the caller's unique name) |
| `RegisterStatusNotifierHost` | `(s service)`: hosts also own `org.kde.StatusNotifierHost-<pid>` |
| props | `RegisteredStatusNotifierItems` (as, entries `busname/objectpath`), `IsStatusNotifierHostRegistered` (b), `ProtocolVersion` (i, 0) |
| signals | `StatusNotifierItemRegistered(s)`, `StatusNotifierItemUnregistered(s)`, `StatusNotifierHostRegistered()`, `StatusNotifierHostUnregistered()` |

The watcher drops items whose bus name vanishes (`NameOwnerChanged`).

### StatusNotifierItem (each app's icon)

Interface **`org.kde.StatusNotifierItem`**, usually at **`/StatusNotifierItem`** (Ayatana:
`/org/ayatana/NotificationItem/<id>`).

- **Properties:** `Category` (ApplicationStatus/Communications/SystemServices/Hardware), `Id`, `Title`, `Status`
  (Passive/Active/NeedsAttention; hide Passive), `WindowId`, `IconName`, `IconPixmap` (`a(iiay)`: ARGB32 in
  **network byte order**, several sizes: pick the closest), `OverlayIconName/Pixmap`,
  `AttentionIconName/Pixmap`, `AttentionMovieName`, `ToolTip` (`(sa(iiay)ss)`: icon name, pixmaps, title,
  description), `IconThemePath` (KDE extension: extra icon search dir), `ItemIsMenu` (b: left click opens the
  menu), `Menu` (o: dbusmenu object path).
- **Methods:** `Activate(i x, i y)` (left click), `SecondaryActivate(i x, i y)` (middle click), `ContextMenu(i x,
  i y)` (only if there is no `Menu`), `Scroll(i delta, s orientation)`, `ProvideXdgActivationToken(s token)`
  (newer KDE addition: send before `Activate` so the app may raise its window).
- **Signals:** `NewTitle`, `NewIcon`, `NewAttentionIcon`, `NewOverlayIcon`, `NewToolTip`, `NewStatus(s)`,
  `NewMenu`. Many apps emit `NewIcon` without the property changing; re-read and diff.

### `com.canonical.dbusmenu` (the menu)

| Member | Signature / meaning |
|---|---|
| `GetLayout` | `(i parentId, i recursionDepth, as propertyNames) → (u revision, (ia{sv}av) layout)`; `-1` depth = all |
| `GetGroupProperties` | `(ai ids, as propertyNames) → a(ia{sv})` |
| `Event` / `EventGroup` | `(i id, s eventId, v data, u timestamp)`; eventId `clicked`, `hovered`, `opened`, `closed` |
| `AboutToShow` / `AboutToShowGroup` | `(i id) → b needUpdate`; **call `AboutToShow(0)` before opening**: Electron/Qt build menus lazily |
| signals | `ItemsPropertiesUpdated(a(ia{sv}) updated, a(ias) removed)`, `LayoutUpdated(u revision, i parent)`, `ItemActivationRequested(i id, u ts)` |
| item props | `type` (`standard`/`separator`), `label` (`_` = mnemonic), `enabled`, `visible`, `icon-name`, `icon-data` (PNG bytes), `toggle-type` (`checkmark`/`radio`/""), `toggle-state` (0/1/−1), `children-display` (`submenu`), `shortcut` (`aas`), `disposition` |

### Legacy XEmbed tray

X11 apps that only know the old XEmbed tray (Wine, old Java, some games) need a proxy. KDE ships
`xembedsniproxy` (✅ autostarted on this PC); it is part of `plasma-workspace` and heavy to pull in. Skip
unless a needed app requires it.

---

## C7 Clipboard and primary selection

### Wayland clipboard semantics (why persistence is a DE job)

- On Wayland the **source app owns the data**. A paste opens a pipe and the source writes into it. When the
  source exits, the selection becomes empty: "copy in a terminal, close it, paste" fails unless someone has
  taken a copy.
- Ordinary clients can only set or read the selection when they have keyboard focus (with an input serial).
  Clipboard managers therefore need a privileged protocol.

### Data-control protocols

| Protocol | Status |
|---|---|
| `ext_data_control_manager_v1` (wayland-protocols `staging/ext-data-control`, ✅ in 1.50 on this PC) | the standard; a direct port of the wlr protocol |
| `zwlr_data_control_manager_v1` (v2 adds primary selection) | deprecated upstream but universally implemented; ⚠ Hyprland ext support unconfirmed: bind ext if advertised, else wlr |

Flow: `get_data_device(seat)` → events `data_offer(offer)` then `offer.offer(mime)` ×N then `selection(offer)`
or `primary_selection(offer)`; `selection(null)` = cleared. To read: `offer.receive(mime, fd)` and read the
pipe. To set: `create_data_source()`, `source.offer(mime)` ×N, `device.set_selection(source)`; answer
`source.send(mime, fd)`; `source.cancelled` = someone else took over. No focus needed.

### What a clipboard manager must do (Klipper's behaviour)

1. **Persistence ("prevent empty clipboard")**: on each new selection, read the useful MIME types eagerly into
   memory. When the selection is cleared because the owner died, immediately re-offer the cached data with our
   own data source. Klipper does exactly this. GNOME's Mutter does it internally (C7 in Part 2).
2. **MIME negotiation**: keep the full list but cache a sensible subset, in priority order:
   `image/png` (and convert others to PNG for storage), `text/plain;charset=utf-8`, `text/plain`,
   `UTF8_STRING`/`TEXT`/`STRING` (X11 aliases), `text/uri-list` + `x-special/gnome-copied-files` (file copies in
   GTK file managers) + `application/x-kde-cutselection`, `text/html`, `image/jpeg`. Re-offer every type we
   cached, so pasting into a rich editor still gets HTML.
3. **Password-manager hint**: if the offer contains MIME type **`x-kde-passwordManagerHint`** (data `secret`),
   do **not** store it in history or on disk (KeePassXC sets it; cliphist and Klipper honour it). Still allow the
   live paste.
4. **Don't loop**: ignore offers that came from our own data source; never re-read our own selection.
5. **Async and bounded**: a misbehaving source can hold the pipe open forever. Read with `poll`, time out
   (~500 ms), cap size (e.g. 32 MB images, 1 MB text in history).
6. **Primary selection** (middle-click paste): mirror optional; KDE defaults to *not* recording it in history.
   Never let primary overwrite the clipboard unless the user turns on sync.
7. **History UI**: search, pin, delete, image thumbnails, "paste" = set selection then optionally send a paste
   key to the focused window (Ctrl+V, but Ctrl+Shift+V in terminals: map by window class).
8. **Privacy**: clear on lock (option), exclude by window class, store images under `$XDG_STATE_HOME`.

---

## C8 Screenshots and screen capture

### Capture protocols

| Protocol | Flow |
|---|---|
| `ext_image_copy_capture_manager_v1` + `ext_output_image_capture_source_manager_v1` / `ext_foreign_toplevel_image_capture_source_manager_v1` (✅ Hyprland v0.54.0: "implement image-capture-source-v1 and image-copy-capture-v1") | create source for an output or toplevel → `create_session(source, options: paint_cursors)` → events `buffer_size`, `shm_format`, `dmabuf_device`, `dmabuf_format`, `done` → `create_frame()`, `attach_buffer`, `damage_buffer`, `capture()` → `transform`, `damage`, `presentation_time`, `ready` / `failed` |
| `zwlr_screencopy_manager_v1` (v3) | `capture_output(overlay_cursor, output)` or `capture_output_region` → `buffer(format, w, h, stride)`, `linux_dmabuf`, `buffer_done` → `copy(buffer)` → `flags(y_invert)`, `ready` / `failed` |
| `hyprland_toplevel_export_v1` | window capture (what xdph uses for window sharing) |
| Portal `Screenshot` / `ScreenCast` | for apps; PipeWire streams for video |

### What "frozen-screen" region capture means (Spectacle / GNOME behaviour)

1. Capture every output **first**, at full buffer resolution, without the cursor (or with, as an option).
2. Immediately map a fullscreen `overlay`-layer surface per output that draws the captured image 1:1. The user
   now sees a still image; videos and animations stop. Exclusive keyboard focus, crosshair cursor.
3. Selection modes: drag a region, click a window (outline windows using Hyprland `j/clients` geometry), whole
   output. Magnifier near the cursor, size readout, Esc cancels, Enter accepts, arrow keys nudge.
4. **Crop from the frozen buffer**; never re-capture after selection, or the result differs from what was shown.
5. Output: copy to clipboard as `image/png` (served by our long-lived process, so the image survives: a forked
   `wl-copy` dies with its session) **and/or** save to `$(xdg-user-dir PICTURES)/Screenshots/Screenshot_YYYYMMDD_HHMMSS.png`.
   Then a notification with the image as `image-path` and actions "Open", "Show in folder", "Annotate".
6. Annotation (Spectacle 6 has it built in): arrows, boxes, text, blur/pixelate, highlighter, then copy/save.

### Details that make it seamless (and how to keep them)

- **No fade-in**: our overlay namespace must have Hyprland's layer animation disabled and blur off, or the
  "frozen" screen visibly animates in.
- **Scale/transform**: buffer pixels ≠ logical pixels. Map selection with output scale and transform; handle
  10-bit formats (`XRGB2101010`) and `y_invert`.
- **Speed**: hotkey → overlay visible in one frame. Keep shm buffers allocated per output; capture with dmabuf
  when possible.
- **Hyprland permissions**: if `ecosystem:enforce_permissions` is on, our binary must be allowed `screencopy`
  (⚠ exact Lua syntax).

---

## C9 Polkit authentication agent

Without an agent, every "authenticate as admin" action (mounting an internal disk, `pkexec`, GNOME Software /
dnf frontends, firewall-config, `systemctl` from a GUI, NetworkManager system-wide connections) silently fails.

### Registration (system bus)

- `org.freedesktop.PolicyKit1` at `/org/freedesktop/PolicyKit1/Authority`, interface
  `org.freedesktop.PolicyKit1.Authority`:
  `RegisterAuthenticationAgent((sa{sv}) subject, s locale, s object_path)` or
  `RegisterAuthenticationAgentWithOptions(…, a{sv} options)`.
  Subject = `("unix-session", {"session-id": <XDG_SESSION_ID>})`. One agent per session.
- The agent exports **`org.freedesktop.PolicyKit1.AuthenticationAgent`** at that object path:
  - `BeginAuthentication(s action_id, s message, s icon_name, a{ss} details, s cookie, a(sa{sv}) identities)`:
    returns when auth is done (or errors with `org.freedesktop.PolicyKit1.Error.Cancelled`).
  - `CancelAuthentication(s cookie)`.
- `identities` lists who may authenticate (`unix-user` uid, or `unix-group` like Fedora's `wheel`): show a picker
  when there's more than one.

### Doing the actual authentication

The agent must not verify passwords itself. It runs polkit's privileged helper, which runs PAM and then reports
success to polkitd with `AuthenticationAgentResponse2(uid, cookie, identity)`.
✅ Fedora 45 (polkit 127) has both `/usr/lib/polkit-1/polkit-agent-helper-1` and a socket-activated
`polkit-agent-helper.socket` + `polkit-agent-helper@.service`. That private protocol changed recently, so
**link `libpolkit-agent-1`** (`PolkitAgentListener` + `PolkitAgentSession`; signals `request`, `show-info`,
`show-error`, `completed`) and render our own dialog.

### UX details

- Show `message`, the requesting program (`details["polkit.caller-pid"]`, `program`), and the action id behind a
  "Details" expander, like KDE.
- System-modal: dim all outputs, exclusive keyboard. It must be visually impossible for an app window to imitate
  it, so draw it on an `overlay` layer surface only our process can create.
- Wrong password: shake + error text from `show-error`; the session must be restarted for a retry
  (`PolkitAgentSession` is single-use).

---

## C10 Secrets and keyring

### Secret Service API

Bus name **`org.freedesktop.secrets`**, objects:

| Path | Interface | Key members |
|---|---|---|
| `/org/freedesktop/secrets` | `org.freedesktop.Secret.Service` | `OpenSession(s algorithm "plain"/"dh-ietf1024-sha256-aes128-cbc-pkcs7", v input)`, `SearchItems`, `Unlock(ao)`, `Lock(ao)`, `GetSecrets`, `ReadAlias(s)`, `SetAlias`, `CreateCollection`; props `Collections` |
| `/org/freedesktop/secrets/collection/<name>` (usually `login`) | `org.freedesktop.Secret.Collection` | `SearchItems`, `CreateItem`, `Delete`; props `Locked`, `Label`, `Items` |
| `/org/freedesktop/secrets/aliases/default` | alias of the default collection | |
| `/org/freedesktop/secrets/prompt/<id>` | `org.freedesktop.Secret.Prompt` | `Prompt(s window_id)`, `Dismiss()`, signal `Completed(b dismissed, v result)` |

Clients: libsecret (GTK/GNOME apps, Chromium/Electron via `--password-store=gnome-libsecret`, VS Code, Git
credential helper `libsecret`), QtKeychain (Qt apps: tries Secret Service or KWallet), Python `keyring`.

### Unlock without a prompt (what makes it invisible)

- The login collection is encrypted with the **login password**. A PAM module in the **greeter's** stack captures
  the password at login and unlocks it: `pam_gnome_keyring.so` (`auth optional` + `session optional
  auto_start`) for gnome-keyring; `pam_kwallet5.so` for KWallet. If the greeter's PAM file lacks it, the first app
  that touches a secret triggers an "unlock your keyring" prompt.
- Autologin (no password) means the keyring can't be unlocked at login. Users then set an empty keyring password
  (insecure) or accept a prompt.

### Who draws prompts

gnome-keyring asks a **system prompter**: bus name `org.gnome.keyring.SystemPrompter` (✅ D-Bus-activated as
`/usr/libexec/gcr-prompter` on this PC). GNOME Shell implements that prompter itself, so keyring prompts look
like shell dialogs. A shell can take over that name to draw native prompts (⚠ gcr's prompter interface
`org.gnome.keyring.internal.Prompter` is private: read the gcr source before doing it).

### Providers available on Fedora 45 (✅ repo cache)

| Provider | Notes |
|---|---|
| `gnome-keyring` 51.1 + `gnome-keyring-pam` | mature, GTK prompter, also SSH agent. ✅ Owns `org.freedesktop.secrets` on this KDE install today |
| `oo7-daemon` 0.7.3 + `oo7-portal` | Rust re-implementation; drop-in Secret Service; ⚠ check PAM-unlock support |
| `kf6-kwallet` (`kwalletd6`) | KDE's; Plasma 6 provides Secret Service from it; pulls KF6 |
| KeePassXC 2.8.0 | can act as Secret Service provider (Settings → Secret Service Integration) |

---

## C11 Media controls (MPRIS)

- Each player owns **`org.mpris.MediaPlayer2.<name>`** (Chromium/Electron add `.instance<pid>`; browsers
  expose one per tab playing media). Object **`/org/mpris/MediaPlayer2`**.
- `org.mpris.MediaPlayer2`: `Raise()`, `Quit()`; props `Identity`, `DesktopEntry` (map to icon), `CanRaise`,
  `CanQuit`, `SupportedUriSchemes`.
- `org.mpris.MediaPlayer2.Player`: `Next`, `Previous`, `Pause`, `PlayPause`, `Stop`, `Play`, `Seek(x µs)`,
  `SetPosition(o trackId, x µs)`, `OpenUri(s)`; props `PlaybackStatus` (Playing/Paused/Stopped), `LoopStatus`,
  `Rate`, `Shuffle`, `Metadata` (a{sv}: `mpris:trackid` (o), `mpris:length` (x µs), `mpris:artUrl`,
  `xesam:title`, `xesam:artist` (as), `xesam:album`, `xesam:url`), `Volume`, `Position` (x µs; **not** signalled:
  extrapolate from rate, resync on `Seeked(x)`), `CanGoNext`, `CanGoPrevious`, `CanPlay`, `CanPause`, `CanSeek`,
  `CanControl`.
- Optional `TrackList`, `Playlists` interfaces.
- Discover players with `ListNames` + `NameOwnerChanged` filtered on the prefix.

**UX details:** media keys go to the "current" player: most recent to start playing, else the last one the user
touched (KDE's multiplexer and `playerctld` both do this). `artUrl` may be `file://` (Chromium writes temp files)
or `https://` (fetch asynchronously, cache, size-cap). Show controls in the panel/popup and on the lock screen.

---

## C12 Audio and OSD

- **Stack:** PipeWire + WirePlumber + `pipewire-pulseaudio` (✅ pipewire 1.6.12, wireplumber 0.5.19 on Fedora 45).
  Apps use PulseAudio API, ALSA, JACK or PipeWire directly; all land in PipeWire.
- **Control API for a shell:** both **GNOME (`libgnome-volume-control`) and KDE (`plasma-pa`) use the PulseAudio
  client API (`libpulse`) against `pipewire-pulse`**, not native PipeWire. It's stable C, event-driven
  (`pa_context_subscribe` for sink/source/sink-input/server changes), and covers: default sink/source,
  volume/mute per device and per app stream, device switching, moving streams. Native `libpipewire` +
  WirePlumber metadata is only needed for things PulseAudio can't express.
- **Keys:** `XF86AudioRaiseVolume`/`LowerVolume`/`Mute`/`MicMute` bound in the compositor (Hyprland `bindel`/
  `bindl` so they work while locked and repeat) → our shell → libpulse.
- **OSD:** a small `overlay` layer surface, no input region (`wl_surface.set_input_region` with an empty
  region), no keyboard, shows icon + bar + percentage, auto-hides after ~1.5 s, coalesces repeats.
  Same OSD for brightness, mic mute, keyboard layout, caps lock. KDE: `org.kde.osdService`; GNOME:
  `org.gnome.Shell.ShowOSD`.
- **Feedback sound** on volume change (`audio-volume-change` from the sound theme), optional.
- **Over-amplification** (KDE offers up to 150%) and a "raise maximum volume" setting.
- **Bluetooth audio** profiles (A2DP/HFP) are WirePlumber's job; battery level of headsets appears via
  BlueZ → UPower.

---

## C13 Removable drives

### UDisks2 (system bus)

- **`org.freedesktop.UDisks2`**, `org.freedesktop.DBus.ObjectManager` at **`/org/freedesktop/UDisks2`**:
  `GetManagedObjects()`, signals `InterfacesAdded` / `InterfacesRemoved`.
- Objects `/org/freedesktop/UDisks2/block_devices/<sdb1>` and `/org/freedesktop/UDisks2/drives/<model_serial>`.
- Interfaces: `org.freedesktop.UDisks2.Block` (`IdLabel`, `IdType`, `IdUUID`, `HintIgnore`, `HintSystem`,
  `HintAuto`, `HintName`, `HintIconName`, `Drive` (o), `CryptoBackingDevice`), `…Filesystem`
  (`Mount(a{sv}) → s path` (→ `/run/media/$USER/<label>`), `Unmount(a{sv})`, prop `MountPoints`), `…Drive`
  (`Eject`, `PowerOff`, props `Removable`, `MediaRemovable`, `Ejectable`, `CanPowerOff`, `ConnectionBus`),
  `…Encrypted` (`Unlock(s passphrase, a{sv}) → o cleartext`, `Lock`), `…Loop`, `…PartitionTable`.
- Polkit decides: `org.freedesktop.udisks2.filesystem-mount` is allowed for the active local session (no prompt)
  for removable media; `filesystem-mount-system` (internal disks, `HintSystem=true`) needs admin → **polkit agent
  prompt (C9)**. LUKS on USB → passphrase dialog from us.

### Behaviour details

- "Safely remove" = unmount **every** filesystem on the drive, then `Drive.PowerOff` (flushes and spins down).
  Report "device busy" with the blocking process if possible.
- Automount policy: KDE and GNOME automount on insert only when the session is active and unlocked.
- **GVfs** (`gvfs-udisks2-volume-monitor`) is what makes drives, phones (`gvfs-mtp`), network shares and `trash:///`
  appear in **GTK file choosers and the gtk FileChooser portal**. Without it, USB drives only show if already
  mounted.

---

## C14 Power, sleep, lid and session lifecycle

### systemd-logind (system bus `org.freedesktop.login1`)

| Need | Member on `/org/freedesktop/login1` (`org.freedesktop.login1.Manager`) |
|---|---|
| Power menu | `PowerOff(b interactive)`, `Reboot`, `Suspend`, `Hibernate`, `HybridSleep`, `SuspendThenHibernate`, matching `Can*() → s` ("yes"/"no"/"challenge"/"na"), `ScheduleShutdown` |
| Inhibit | `Inhibit(s what, s who, s why, s mode) → h fd`; `what` ⊂ `shutdown:sleep:idle:handle-power-key:handle-suspend-key:handle-hibernate-key:handle-lid-switch`; `mode` `block` / `delay` |
| Sleep/shutdown hooks | signals `PrepareForSleep(b)`, `PrepareForShutdown(b)` |
| Session object (`org.freedesktop.login1.Session`) | signals `Lock`, `Unlock`; methods `SetIdleHint(b)`, `SetLockedHint(b)`, `SetBrightness(s subsystem, s name, u value)` (backlight without root), `Activate`, `Terminate` |

### Behaviour details that DEs add

- **Power button:** logind's default `HandlePowerKey=poweroff` turns the PC off instantly. KDE/GNOME take a
  `handle-power-key` **block** inhibitor and show a logout/power dialog instead. Do the same.
- **Lid** (laptops): GNOME/KDE take `handle-lid-switch` to apply their own policy (don't suspend when docked
  to an external screen). Simpler: leave it to logind (`HandleLidSwitchDocked=ignore` is already the default).
- **Graceful shutdown/logout:** ask each window to close, wait up to N seconds, show which apps are blocking,
  then exit the compositor and call `PowerOff(false)`. Skipping this makes browsers show "restore session"
  after every reboot. (KDE: `ksmserver`; GNOME: `gnome-session` with `org.gnome.SessionManager.Inhibit` for
  "app is preventing logout".)
- **Lock on suspend** with a delay inhibitor (C3).

### UPower and power profiles

- **`org.freedesktop.UPower`**: `/org/freedesktop/UPower/devices/DisplayDevice` gives the combined battery
  (`Percentage`, `State`, `TimeToEmpty`, `TimeToFull`, `IconName`, `WarningLevel`); `EnumerateDevices()` also
  lists mice, keyboards, headsets (via BlueZ). ✅ upower 1.91.5 on Fedora 45.
- **Power profiles:** **`org.freedesktop.UPower.PowerProfiles`** at `/org/freedesktop/UPower/PowerProfiles`
  (legacy name `net.hadess.PowerProfiles`): props `ActiveProfile` (`power-saver` / `balanced` /
  `performance`), `Profiles`, `ActiveProfileHolds`; `HoldProfile` / `ReleaseProfile`. ✅ Fedora uses `tuned-ppd`
  2.29 for this.
- **Low battery**: warn at `WarningLevel` low/critical; GNOME/KDE also trigger the configured critical action.

---

## C15 App discovery, MIME, launching and autostart

### Desktop entries

- Search path: `$XDG_DATA_HOME/applications` (default `~/.local/share/applications`) first, then each
  `$XDG_DATA_DIRS/applications` (`/usr/local/share`, `/usr/share`, and Flatpak's
  `/var/lib/flatpak/exports/share` and `~/.local/share/flatpak/exports/share`). **First match by desktop-file ID
  wins** (subdirectories become `-` in the ID). `Hidden=true` in a user copy deletes a system entry.
- Keys we must honour: `Type`, `Name[locale]`, `GenericName`, `Comment`, `Icon`, `Exec` (field codes `%f %F %u %U
  %i %c %k`; strip the deprecated ones), `TryExec`, `Path`, `Terminal`, `NoDisplay`, `Hidden`, `OnlyShowIn` /
  `NotShowIn`, `Categories`, `Keywords`, `MimeType`, `StartupWMClass`, `StartupNotify`, `DBusActivatable`
  (launch via `org.freedesktop.Application.Activate`/`Open` on the bus name = desktop id), `Actions` +
  `[Desktop Action x]` (dock right-click jump list), `PrefersNonDefaultGPU`, `SingleMainWindow`, `X-Flatpak`.
- Watch the dirs with inotify and reload (installing an app must show it without a restart).

### MIME and defaults

- Detection: shared-mime-info (`/usr/share/mime`, globs + magic), what `gio`/`xdg-mime` use.
- Defaults (`mimeapps.list`, in order): `$XDG_CONFIG_HOME/<desktop>-mimeapps.list`,
  `$XDG_CONFIG_HOME/mimeapps.list`, `$XDG_CONFIG_DIRS/…`, then `$XDG_DATA_HOME/applications/mimeapps.list`
  (deprecated) and `$XDG_DATA_DIRS/applications/<desktop>-mimeapps.list`, `mimeapps.list`. Sections
  `[Default Applications]`, `[Added Associations]`, `[Removed Associations]`; fallback is `mimeinfo.cache`.
- URL schemes are MIME types: `x-scheme-handler/https`, `x-scheme-handler/mailto`, `x-scheme-handler/vscode`…
- `inode/directory` → the file manager (also what "Show in folder" falls back to).
- **`xdg-open`** (xdg-utils script) branches on `XDG_CURRENT_DESKTOP`; on unknown desktops it uses its generic
  path (`xdg-mime` lookup). Electron's `shell.openExternal` and most CLIs call it. Inside Flatpak it is replaced
  by the OpenURI portal. `gio open` honours the same `mimeapps.list`.

### Icon theme lookup

`$HOME/.icons`, `$XDG_DATA_DIRS/icons`, `/usr/share/pixmaps`. Each theme's `index.theme`: `Directories`/
`ScaledDirectories`, per-dir `Size`, `Scale`, `Type` (Fixed/Scalable/Threshold), `MinSize`/`MaxSize`, `Context`,
and `Inherits` (fallback chain, always ending in `hicolor`). Absolute paths in `Icon=` are used as is. Cache the
directory listing; SVG rendering needs an SVG library.

### Launching like a DE (what GNOME and KDE do)

1. Fork/exec with a clean environment (no shell-internal vars), new session (`setsid`), default signal mask,
   no inherited fds.
2. Pass an **activation token**: get one from `xdg_activation_v1.get_activation_token` (with the launcher's
   surface + input serial), set `XDG_ACTIVATION_TOKEN` (and `DESKTOP_STARTUP_ID` for X11 apps), so the new
   window gets focus instead of a "demands attention" flash.
3. Put the process into its own **systemd transient scope**: `org.freedesktop.systemd1.Manager.StartTransientUnit`
   with name `app-<launcher>-<escaped-desktop-id>-<random>.scope`, `Slice=app.slice`, property `PIDs=[pid]`
   (systemd's desktop-environment naming convention). Gains: the app survives a shell crash/restart, OOM kills
   one app instead of the session, the portal frontend can identify host apps, and our RAM indicator can read
   per-app memory from cgroups.
4. `DBusActivatable=true` apps: activate via D-Bus instead of exec (otherwise single-instance apps misbehave).
5. `Terminal=true`: wrap with the user's terminal (`xdg-terminal-exec` spec, or Ghostty directly).

### Autostart

`$XDG_CONFIG_HOME/autostart/*.desktop` overrides `$XDG_CONFIG_DIRS/autostart` (`/etc/xdg/autostart`).
`Hidden=true` disables, `OnlyShowIn`/`NotShowIn` and `X-GNOME-Autostart-enabled=false` filter.
`systemd-xdg-autostart-generator` turns these into `app-<name>@autostart.service` units under
`xdg-desktop-autostart.target`, which only starts if the session pulls that target in.
✅ This PC's `/etc/xdg/autostart` has 25 entries: some are session plumbing we may want (`gnome-keyring-*`,
`at-spi-dbus-bus`, `xdg-user-dirs`), most are KDE- or app-specific. The Background portal writes into
`~/.config/autostart` when a Flatpak asks to autostart.

---

## C16 Cross-toolkit theming

Apps read appearance from five different places. A DE that feels cohesive writes **all** of them from one
source of truth and notifies running apps.

| Toolkit / app kind | Where it reads appearance | Live update? |
|---|---|---|
| GTK 4 / libadwaita | portal `Settings` (`color-scheme`, `accent-color`, `contrast`, `org.gnome.desktop.interface.*`); libadwaita ignores `gtk-theme`; colours overridable with `@define-color` in `~/.config/gtk-4.0/gtk.css` (`accent_bg_color`, `window_bg_color`, `view_bg_color`, `headerbar_bg_color`, …) | scheme/accent: yes, via `SettingChanged`. gtk.css: ⚠ usually needs an app restart |
| GTK 3 | on Wayland: portal / GSettings `org.gnome.desktop.interface` (`gtk-theme`, `icon-theme`, `cursor-theme`, `cursor-size`, `font-name`, `color-scheme`); fallback `~/.config/gtk-3.0/settings.ini`; colours via theme (Fedora has `adw-gtk3-theme` 6.5) + `~/.config/gtk-3.0/gtk.css` | theme/icon/font changes: yes |
| GTK on XWayland | XSETTINGS (GNOME: gsd-xsettings; KDE: `xsettingsd` started by kde-gtk-config), else `settings.ini` | via XSETTINGS only |
| Qt 5 / Qt 6 | platform theme plugin chosen by `QT_QPA_PLATFORMTHEME` (or auto from `XDG_CURRENT_DESKTOP`): `kde` (from `plasma-integration`, reads `~/.config/kdeglobals`, ✅ 6.8.4 in repo), `qt6ct`/`qt5ct` (✅ qt6ct in repo), `gtk3`, `xdgdesktopportal`. Style: Breeze, Fusion, Kvantum (✅ 1.1.6). Qt ≥ 6.5 exposes `colorScheme` from the portal | `kde` theme: yes on the `org.kde.KGlobalSettings` `notifyChange` signal (path `/KGlobalSettings`); qt6ct: on file change |
| Chromium / Electron (Brave, VS Code, T3, Discord, Slack) | dark/light from portal `color-scheme` (recent versions), older ones from GTK theme name containing `dark`; accent sometimes; their own UI themes otherwise | scheme: yes |
| Firefox | portal `color-scheme`, GTK theme for widgets | yes |
| Flatpak apps | portal Settings (works), GTK themes only if installed as Flatpak extensions or exposed read-only; fonts via `/run/host/fonts`; cursor needs `~/.icons` exposed or cursor-shape-v1 | scheme: yes |
| Cursors | `wp_cursor_shape_v1` (compositor draws: consistent), else `XCURSOR_THEME`/`XCURSOR_SIZE`, GSettings `cursor-theme`, `~/.icons/default/index.theme` `Inherits=` (X11 fallback); Hyprland: hyprcursor + `hyprctl setcursor <theme> <size>` | shape clients: yes |
| Fonts | fontconfig (`~/.config/fontconfig/fonts.conf` aliases for `sans-serif`/`monospace`), GSettings `font-name`/`monospace-font-name`, `kdeglobals [General] font`, qt6ct | partly |

**Decorations:** Hyprland's server-side answer removes Qt/Chromium title bars. GTK header-bar apps still draw
their own, as on GNOME.

---

## C17 Input methods and emoji

| Piece | Contract |
|---|---|
| App side | `zwp_text_input_v3` (GTK 3.24+/4, Qt 6.x, recent Chromium with `--enable-wayland-ime --wayland-text-input-version=3`); older Chromium/Electron used `zwp_text_input_v1` (Hyprland implements both, ⚠ verify) |
| IME side | `zwp_input_method_v2` + `zwp_input_popup_surface_v2` (candidate window placed by the compositor next to the cursor) + `zwp_virtual_keyboard_v1` |
| XWayland apps | `XMODIFIERS=@im=fcitx` (XIM) |
| Engine | Fcitx5 (✅ 5.1.23 in Fedora 45, not installed here) or IBus. On Wayland with text-input-v3, don't set `GTK_IM_MODULE`; Qt may still want `QT_IM_MODULE=fcitx` for some versions (follow Fcitx5's Wayland docs) |
| Keyboard layouts | compositor-side XKB (Hyprland `input:kb_layout`); layout switch shown via IPC `activelayout` event |
| Emoji | GNOME: GTK's `Ctrl+.` emoji chooser in GTK apps + IBus emoji (`Super+.`); KDE: `plasma-emojier` (Meta+.) that copies or types the emoji |

Emoji insertion options for us: (1) type it with `zwp_virtual_keyboard_v1` and a temporary keymap containing
the code point (what `wtype` does); (2) put it on the clipboard via data-control and send a paste key; (3) be
an IME, which conflicts with Fcitx5 (only one IME at a time). Use (1), fall back to (2).

---

## C18 Smaller contracts that are easy to forget

| Contract | Names | Why it matters |
|---|---|---|
| Wi-Fi passwords from GUI | NetworkManager secret agent: `org.freedesktop.NetworkManager.SecretAgent` registered via `org.freedesktop.NetworkManager.AgentManager.Register` (system bus) | without an agent, connecting to a new protected network from any GUI fails. GNOME Shell and plasma-nm (kded) are agents; `nm-applet` is a stand-alone one |
| Bluetooth pairing | BlueZ `org.bluez.Agent1` registered with `org.bluez.AgentManager1` | PIN/passkey confirmation |
| "Show in folder" | `org.freedesktop.FileManager1` (`ShowFolders`, `ShowItems`, `ShowItemProperties`), ✅ Dolphin provides it on this PC | browser downloads, VS Code "Reveal in file manager". Falls back to opening the folder |
| User dirs | `~/.config/user-dirs.dirs` (`XDG_PICTURES_DIR`…), `xdg-user-dirs-update` | where screenshots go |
| Trash | freedesktop Trash spec (`~/.local/share/Trash/{files,info}`); portal `Trash` | file managers and file choosers |
| Recent files | `~/.local/share/recently-used.xbel` | file choosers' "Recent" |
| Thumbnails | `~/.cache/thumbnails/{normal,large,x-large}` + `.thumbnailer` files; D-Bus `org.freedesktop.thumbnails.Thumbnailer1` | file choosers/file managers |
| Accessibility | AT-SPI bus `org.a11y.Bus` (`at-spi2-core`), screen reader Orca | GTK/Qt apps register; shells should expose their own widgets |
| Display config / night light | `zwlr_output_manager_v1` or Hyprland monitor config; gamma via `hyprland_ctm_control_v1` / `zwlr_gamma_control_v1` (hyprsunset); ICC/colour management (Hyprland 0.55 added ICC profiles) | Settings app |
| Location | GeoClue2 `org.freedesktop.GeoClue2` + an agent | night-light timing, weather |
| Startup sound / bell | `xdg_system_bell_v1` (✅ staging in 1.50) | terminal bells |

---

# Part 2. How GNOME and KDE Plasma implement them

## 2.1 The component map

| Role | GNOME | KDE Plasma 6 |
|---|---|---|
| Compositor | **Mutter** (library) running inside the `gnome-shell` process | **KWin** (`kwin_wayland`), separate process from the shell |
| Shell UI | **GNOME Shell** (JavaScript + St/Clutter, same process as Mutter) | **plasmashell** (QML/Qt Quick), a normal privileged Wayland client using KDE protocols (`org_kde_plasma_shell`, `org_kde_plasma_window_management`) |
| Background services | **gnome-settings-daemon** plugins (`gsd-power`, `gsd-media-keys`, `gsd-xsettings`, `gsd-color`, `gsd-sharing`, `gsd-rfkill`, `gsd-screensaver-proxy`, `gsd-housekeeping`…) | **kded6** modules (statusnotifierwatcher, device automounter, kscreen, keyboard, networkmanagement (plasma-nm), bluedevil, gtkconfig, freespacenotifier…), **PowerDevil**, **kglobalaccel** |
| Session | `gnome-session` (systemd targets `gnome-session@…`) | `ksmserver` + `plasma-workspace.target` |
| Portal backend | `xdg-desktop-portal-gnome` (+ `-gtk` for some interfaces) | `xdg-desktop-portal-kde` (+ `plasmanotify`, `kwallet` portals ✅) |
| Secrets | `gnome-keyring` + gcr prompter (prompt drawn by the shell) | KWallet (`kwalletd6`) with Secret Service support, `pam_kwallet` |
| Clipboard history | none built-in (Mutter keeps the clipboard alive; history needs an extension) | **Klipper** (inside plasmashell as the Clipboard applet) |
| Screenshots | built into GNOME Shell (Print key UI) | **Spectacle** (separate app) using KWin's `org.kde.KWin.ScreenShot2` |
| Polkit agent | inside GNOME Shell (`Shell.PolkitAuthenticationAgent`) | `polkit-kde-authentication-agent-1` (✅ autostarted here) |
| Lock screen | inside GNOME Shell (unlock dialog is a shell actor) | `kscreenlocker` integrated in KWin; greeter is `kscreenlocker_greet` |

## 2.2 Contract by contract

| Contract | GNOME | KDE Plasma |
|---|---|---|
| **C1 Windowing** | Mutter implements xdg-shell, xdg-activation, fractional scale, cursor-shape, xdg-foreign, idle-inhibit. **No layer-shell, no third-party session-lock, no foreign-toplevel, no data-control** for clients: everything shell-like lives in the shell process. Window list from Mutter's internal API | KWin implements the full set **plus** layer-shell, `org_kde_plasma_window_management` (task manager), `zwlr_*`/`ext_*` data-control, `org_kde_kwin_blur` (clients request blur behind regions: how panels and Konsole get blur), contrast, slide effects |
| **C2 Idle** | Mutter's idle monitor (`org.gnome.Mutter.IdleMonitor`), `gsd-power` dims/blanks; `org.gnome.SessionManager.Inhibit`; `gsd-screensaver-proxy` maps `org.freedesktop.ScreenSaver` inhibits to gnome-session | **PowerDevil** owns idle policy, implements `org.freedesktop.ScreenSaver` and `org.freedesktop.PowerManagement.Inhibit`; battery applet lists who inhibits |
| **C3 Lock** | GNOME Shell's screen shield; auth via `gdm`'s PAM services (`gdm-password`, `gdm-fingerprint`, `gdm-smartcard` in parallel); compositor-internal, so no crash window | `kscreenlocker`: KWin holds the lock state; the greeter (QML) is a separate process so a greeter crash is recovered by KWin restarting it; PAM service `kde` / `kde-fingerprint` / `kde-smartcard` |
| **C4 Portals** | `xdg-desktop-portal-gnome`: FileChooser (GTK4 dialog), ScreenCast + RemoteDesktop via Mutter's `org.gnome.Mutter.ScreenCast` D-Bus API, Screenshot via `org.gnome.Shell.Screenshot`, Background via the shell, Settings from GSettings, Wallpaper, Clipboard, InputCapture; picker dialogs styled as GNOME Shell dialogs | `xdg-desktop-portal-kde` ✅: 18 interfaces incl. FileChooser (KDE file dialog), ScreenCast via KWin's `zkde_screencast_unstable_v1`, Screenshot via KWin ScreenShot2, GlobalShortcuts via kglobalaccel, Settings from kdeglobals (exposes `org.kde.kdeglobals.*` and derives `color-scheme` and `accent-color` from the active colour scheme) |
| **C5 Notifications** | GNOME Shell implements `org.freedesktop.Notifications` **and** `org.gtk.Notifications`; banners + message list in the calendar drop-down; DND toggle; per-app settings in Settings → Notifications | plasmashell implements `org.freedesktop.Notifications` (✅ `org.kde.plasma.Notifications.service`), history, grouping, inline reply, `x-kde-urls` file previews, job progress (`JobViewServer`), DND auto-enabled during screen sharing and fullscreen, per-app settings via `.notifyrc` |
| **C6 Tray** | **No tray** in stock GNOME. The AppIndicator extension (shipped by Fedora/Ubuntu) implements watcher + host in the shell | `kded6` hosts `org.kde.StatusNotifierWatcher`; plasmashell's System Tray is the host and renders dbusmenu as native Plasma menus; `xembedsniproxy` + `gmenudbusmenuproxy` ✅ bridge legacy tray and GTK `GMenu` |
| **C7 Clipboard** | **Mutter's internal clipboard manager** keeps a copy of the clipboard (selected text/image MIME types, size-limited) when the owner quits. No data-control for 3rd-party managers: history tools are shell extensions (Clipboard Indicator, GPaste) | **Klipper** uses `KSystemClipboard` over data-control: caches all useful MIME types, re-offers when the owner dies ("prevent empty clipboard"), honours `x-kde-passwordManagerHint`, ignores primary selection by default, actions on URL patterns, QR codes |
| **C8 Screenshots** | Print opens the in-shell screenshot UI: the stage is captured at once and shown frozen; area/window/screen modes and a screencast toggle; saves to `~/Pictures/Screenshots` + clipboard + notification. `org.gnome.Shell.Screenshot` is restricted to allow-listed callers since GNOME 41; others must use the portal | Spectacle calls KWin's `org.kde.KWin.ScreenShot2` (`CaptureInteractive`, `CaptureArea`, `CaptureWindow`, `CaptureActiveScreen`, `CaptureWorkspace`), which writes pixels into a pipe fd. Access is limited to apps whose `.desktop` lists `X-KDE-DBUS-Restricted-Interfaces=org.kde.KWin.ScreenShot2`. Region mode shows all screens frozen with magnifier; built-in annotation; screen recording via KWin screencast |
| **C9 Polkit** | in-shell dialog via `libpolkit-agent-1`, system-modal, dims screen | Qt dialog app (`polkit-kde-authentication-agent-1`), KWin keeps it above other windows |
| **C10 Secrets** | `gnome-keyring` (Secret Service, SSH agent), unlocked by `pam_gnome_keyring` in GDM's stack; prompts drawn by GNOME Shell acting as `org.gnome.keyring.SystemPrompter` | KWallet (`kwalletd6`) serves Secret Service, unlocked by `pam_kwallet5` in SDDM's stack (`pam_kwallet_init` autostart ✅); ✅ on **this** Fedora KDE install `org.freedesktop.secrets` is actually D-Bus-activated as gnome-keyring |
| **C11 MPRIS** | Media controls in the calendar drop-down and lock screen; `gsd-media-keys` routes keys | Media Controller applet + lock-screen controls; kglobalaccel routes keys; "multiplexer" chooses the active player |
| **C12 Audio/OSD** | `libgnome-volume-control` (libpulse) in the shell + gsd; OSD drawn by the shell (`org.gnome.Shell.ShowOSD`) | `plasma-pa` (libpulse via `pulseaudio-qt`); OSD via `org.kde.osdService` in plasmashell |
| **C13 Drives** | GVfs `gvfs-udisks2-volume-monitor`; shell shows "autorun" notification; Nautilus | Solid + kded device automounter + "Disks & Devices" applet; Dolphin |
| **C14 Power** | `gsd-power` (idle, lid, power button, battery), `gnome-session` (logout/inhibit), `power-profiles-daemon` UI in quick settings | PowerDevil (idle, lid, buttons, brightness incl. DDC/CI, battery), ksmserver (logout, session restore), power profiles in battery applet |
| **C15 Apps** | GIO `GAppInfo` / `GDesktopAppInfo` (desktop files, `mimeapps.list`, launching into `app-gnome-<id>-<pid>.scope`), shell app system maps windows to apps | KService/KIO (`ApplicationLauncherJob`, `KProcessRunner` launches into `app-<id>-<random>.scope`), task manager mapping rules (`taskmanagerrulesrc`), KRunner/Kickoff |
| **C16 Theming** | GSettings `org.gnome.desktop.interface` is the source of truth; `gsd-xsettings` serves XWayland; libadwaita follows portal Settings; Qt apps get `QGnomePlatform`/adwaita-qt only if installed (often mismatched) | `kdeglobals` is the source of truth; **kde-gtk-config** (kded `gtkconfig`) writes GTK `settings.ini`, GSettings, `gtk.css` colours and runs `xsettingsd`, so GTK apps match Breeze colours, fonts, cursor; plasma-integration platform theme for Qt |
| **C17 IME** | IBus is integrated: the shell starts it, draws the candidate popup, shows the input-source switcher | KWin hosts the input method (pick Fcitx5/IBus in Settings → Virtual Keyboard; KWin launches it) via input-method-v1; best-supported Fcitx5 Wayland target |

## 2.3 Why GNOME and KDE feel cohesive (and what we must copy)

1. **The process that owns the pixels also owns the policy.** GNOME Shell *is* the compositor, so the
   screenshot UI captures the stage and displays it in the same frame; the lock screen, polkit dialog and keyring
   prompt are actors in the compositor's scene graph that no app can cover or imitate. KDE gets most of that by
   giving plasmashell and Spectacle private KWin protocols (`ScreenShot2`, plasma-shell surface roles, blur).
   **For us:** one long-lived shell process with privileged protocols, overlay-layer surfaces for modal UI, and
   Hyprland layer rules (blur, no animation, focus grab) is the closest equivalent.
2. **One source of truth, fanned out to every toolkit.** KDE's `kde-gtk-config` is the unsung hero: change the
   colour scheme and GTK apps, XWayland apps and the portal Settings all follow. GNOME does the same from
   GSettings with `gsd-xsettings`. **For us:** the Lua theme engine writes every target in C16 on each change
   and emits the change signals.
3. **Supervision and D-Bus activation.** Every service is a systemd user unit or D-Bus-activatable. When
   plasmashell crashes it restarts in about a second, the tray watcher (in kded, a *different* process) keeps the
   registered items, and apps never notice. **For us:** run the shell as a systemd user service with
   `Restart=on-failure`; keep the lock screen a separate process (§0.9); expect tray items to re-register when
   the watcher name reappears (most libraries watch `NameOwnerChanged`; some Electron versions don't, ⚠ test).
4. **Consistent app identity.** Desktop id = Wayland `app_id` = notification `desktop-entry` = portal app id =
   systemd scope name. Icons, grouping, per-app notification settings, portal permissions and badges all key on
   it. **For us:** launch into scopes, map windows to desktop files with KDE's rules, and ship
   `.desktop` overrides with `StartupWMClass` for misbehaving apps.
5. **Focus hand-off.** Activation tokens on launch, on notification actions and on tray clicks are why the
   right window comes up on GNOME/KDE instead of an "urgent" flash. **For us:** implement token creation in all
   three places and set Hyprland's `misc:focus_on_activate` appropriately.
6. **Clipboard survives the app.** Mutter does it internally; Klipper does it via data-control. Users notice
   its absence within a day.
7. **Portal dialogs are native and modal.** xdp-kde uses KDE dialogs; xdp-gnome uses GTK4/libadwaita, both
   parented to the calling window through xdg-foreign so they centre on it and block it. **For us:** pick one
   portal dialog toolkit (GTK via `xdg-desktop-portal-gtk`) and theme it via C16; add Hyprland window rules that
   float + centre portal dialogs (class `xdg-desktop-portal-gtk`) in case parenting is missing.
8. **Tray menus look native regardless of the app.** Plasma renders dbusmenu itself rather than letting each
   app pop up its own toolkit menu. **For us:** render dbusmenu in our own frosted popup.
9. **Context-aware DND.** KDE silences notifications while screen-sharing or in fullscreen. Hyprland's
   `screencast` and `fullscreen` IPC events give us the same signal.
10. **Graceful session end.** ksmserver/gnome-session ask apps to close and wait, so browsers don't
    "recover tabs" after every reboot.

---

# Part 3. Bridge plan for Fedora Minimal + Hyprland + Zig/Lua

`ryos` below is a placeholder for the project name (bus names, file names, Lua module names).

## 3.1 Fedora 45 package reality (✅ repo metadata cached on this PC, 2026-12-08)

| Need | Fedora 45 package (version) | Status |
|---|---|---|
| Compositor | `hyprland` | **absent** (retired); COPR or self-build. Fedora has `hyprlang 0.6.4`, `hyprcursor 0.1.11`, `hyprgraphics 0.1.5`, `hyprland-protocols-devel 0.4.0`, `hyprwayland-scanner-devel 0.4.2`, `hyprutils 0.7.1 (fc43, stale)` |
| Hyprland portal | `xdg-desktop-portal-hyprland` | **absent**; same COPR. Upstream latest v1.5.0 |
| Portal frontend / GTK backend | `xdg-desktop-portal 1.22.1`, `xdg-desktop-portal-gtk 1.15.3` | ✅ |
| Fallback portal for wlroots | `xdg-desktop-portal-wlr 0.9.0` | ✅ (ScreenCast/Screenshot via wlr-screencopy; no window sharing) |
| Audio | `pipewire 1.6.12`, `wireplumber 0.5.19` | ✅ |
| Keyring | `gnome-keyring 51.1`, `gnome-keyring-pam 51.1`; alt. `oo7-daemon 0.7.3`, `oo7-portal` | ✅ |
| Polkit | `polkit 127` (socket-activated helper) | ✅. Stand-alone agents in repo: `mate-polkit 1.28.1` (GTK3), `lxqt-policykit 2.5.0`, `polkit-kde 6.8.4`. **No** `polkit-gnome`, **no** `hyprpolkitagent` |
| Drives | `udisks2 2.11.2`, `udiskie 2.8.2` (Python fallback), `gvfs` (⚠ not queried) | ✅ |
| Power | `upower 1.91.5`, `tuned-ppd 2.29.0`, `systemd 262.2` | ✅ |
| Greeter | `greetd 0.10.3` | ✅ (frontends ⚠ not queried) |
| IME | `fcitx5 5.1.23` | ✅ |
| Theming helpers | `adw-gtk3-theme 6.5`, `qt6ct`, `kvantum 1.1.6`, `plasma-integration 6.8.4` | ✅ |
| XWayland screenshare bridge | `xwaylandvideobridge 0.5.2` | ✅ |
| Debug tools | `wl-clipboard 2.3.0`, `grim 1.5.0`, `slurp 1.5.0`, `cliphist 0.7.0`, `mako 1.11.0`, `swaylock 1.8.6`, `swayidle 1.9.1` | ✅ (reference implementations to diff our behaviour against, not dependencies) |
| NVIDIA video/EGL | `libva-nvidia-driver 0.0.18`, `egl-wayland 1.1.24`, `egl-wayland2 1.0.2` | ✅ installed here |
| Alternative compositors (if the Hyprland packaging is a deal-breaker) | `sway 1.12`, `niri 26.04`, `labwc 0.20.2`, `wlroots 0.20.2` | ✅ all official |

**Decision needed (user):** how to get Hyprland on Fedora 45. Options, in the order this document recommends
looking at them:
1. A maintained COPR. Before choosing: confirm a `fedora-45-x86_64` chroot, builds within the last few weeks,
   that it ships `xdg-desktop-portal-hyprland`, and how it handles Qt rebuilds (a Fedora Discussion report
   says one COPR's Qt-based hypr tools broke after a Qt 6.9→6.10 update).
2. Build Hyprland + aquamarine + hyprutils + hyprlang + hyprgraphics + hyprcursor + hyprtoolkit + xdph in our
   install script (pins versions; this is package maintenance, which `PLAN.md` wanted to avoid).
3. Keep the architecture but swap the compositor (sway/niri/labwc are in Fedora). Everything in this document
   except the Hyprland IPC, Hyprland-only protocols and layer rules carries over.

## 3.2 The split: who handles each contract

**(a)** Hyprland + `xdg-desktop-portal-hyprland` + `xdg-desktop-portal-gtk`. **(b)** Small stock daemons.
**(c)** Our Zig core + Lua shell. "→" means "starts as X, ends as Y".

| Contract | (a) Hyprland + portals | (b) Stock daemons | (c) Our shell |
|---|---|---|---|
| Session bootstrap | sets `XDG_CURRENT_DESKTOP`, `HYPRLAND_INSTANCE_SIGNATURE` | `greetd` + PAM (`pam_systemd`, `pam_gnome_keyring`); systemd user manager | env import + `ryos-session.target` (§3.5) |
| C1 Windowing | xdg-shell, decorations, activation, fractional scale, cursor-shape, idle-inhibit, explicit sync, XWayland; blur of our layers via layer rules; window snapping via dispatchers | none | panel, dock, workspace switcher, launcher, window→app mapping, minimise-to-special-workspace, snapping keybind logic in Lua |
| C2 Idle | `ext_idle_notifier_v1`, idle-inhibit protocol, DPMS | none (not `hypridle`: absent from Fedora) | idle ladder, `org.freedesktop.ScreenSaver` + `org.freedesktop.PowerManagement.Inhibit`, inhibitor list UI |
| C3 Lock | `ext_session_lock_v1` | PAM (`/etc/pam.d/ryos-lock`), logind | locker (**separate process of the same binary**), logind Lock/Unlock/PrepareForSleep, `SetLockedHint` |
| C4 Portals | xdph: ScreenCast, Screenshot, GlobalShortcuts, InputCapture; gtk: FileChooser, AppChooser, OpenURI dialogs, Notification (forwards to us), Inhibit, Settings (GSettings keys), Print, Account, Email | `xdg-desktop-portal` frontend, `xdg-document-portal`, `xdg-permission-store`, Secret portal from gnome-keyring | our small backend `org.freedesktop.impl.portal.desktop.ryos` for **Settings** (`org.freedesktop.appearance`: scheme, accent, contrast, reduced-motion) and **Inhibit** (→ our idle manager); later Background |
| C5 Notifications | none | none (not mako) | `org.freedesktop.Notifications` server, history, DND, sounds, inline reply, Unity LauncherEntry badges |
| C6 Tray | none | none | `org.kde.StatusNotifierWatcher` + host + dbusmenu renderer |
| C7 Clipboard | `ext`/`zwlr` data-control; XWayland bridging | none (not cliphist) | history, persistence, MIME caching, password hint, picker UI |
| C8 Screenshots | `ext_image_copy_capture` / `wlr-screencopy`; layer rules (no anim, no blur) | none (not grim/slurp) | frozen overlay, selection, crop, save/copy/notify, annotation later; screen recording later (via portal or `wf-recorder`-style PipeWire) |
| C9 Polkit | none | `polkit` daemon + helper; **MVP agent: `mate-polkit`** (stand-alone, in repo) | native agent with `libpolkit-agent-1` (MVP → ours) |
| C10 Secrets | none | **gnome-keyring** + `pam_gnome_keyring` in greetd's PAM + gcr prompter | later: optional native prompter (`org.gnome.keyring.SystemPrompter`) |
| C11 MPRIS | media keys bound to our global shortcuts | none (not playerctld) | player tracking, panel/lock-screen controls, key routing |
| C12 Audio | `bindel`/`bindl` for keys | PipeWire, WirePlumber, pipewire-pulse | libpulse client: volume/mute/devices/per-app, OSD |
| C13 Drives | none | `udisks2`, `gvfs` (+ `gvfs-mtp`) | device popup, mount/unmount/power-off, LUKS passphrase dialog, notifications (MVP: `udiskie` → ours) |
| C14 Power | DPMS; `bindl` lid switch | logind, upower, tuned-ppd | power menu, power-button inhibitor, graceful logout/shutdown, battery/profile UI |
| C15 Apps | xdg-activation tokens; window classes | `shared-mime-info`, `desktop-file-utils`, `xdg-utils` | `.desktop` index + inotify, icon theme lookup, MIME resolver, launcher, scope-based launching, autostart whitelist |
| C16 Theming | border/shadow/blur colours via generated Lua module; `hyprctl setcursor` | dconf/GSettings, `adw-gtk3-theme`, qt6ct or plasma-integration, fontconfig | theme engine writes every target in C16 and emits change signals; our portal Settings backend |
| C17 IME | text-input v1/v3, input-method-v2, virtual keyboard | `fcitx5` (optional) | emoji picker (virtual keyboard typing, clipboard fallback), layout indicator |
| C18 extras | output management, CTM | NetworkManager, BlueZ, `org.freedesktop.FileManager1` from a file manager (⚠ which one: open decision) | later: NM secret agent, BlueZ agent, network/Bluetooth popups. MVP: `nm-applet` is not wanted (GTK tray app); `nmtui` in a terminal works meanwhile |

## 3.3 Names we must own or bind

### D-Bus names we own (session bus unless noted)

| Bus name | Object path | Interface(s) | Contract |
|---|---|---|---|
| `org.freedesktop.Notifications` | `/org/freedesktop/Notifications` | `org.freedesktop.Notifications` | C5 |
| `org.kde.StatusNotifierWatcher` (+ alias `org.freedesktop.StatusNotifierWatcher`) | `/StatusNotifierWatcher` | `org.kde.StatusNotifierWatcher` | C6 |
| `org.kde.StatusNotifierHost-<pid>` | — | (name only) | C6 |
| `org.freedesktop.ScreenSaver` | `/org/freedesktop/ScreenSaver` **and** `/ScreenSaver` | `org.freedesktop.ScreenSaver` | C2 |
| `org.freedesktop.PowerManagement.Inhibit` (optional, legacy) | `/org/freedesktop/PowerManagement/Inhibit` | same | C2 |
| `org.freedesktop.impl.portal.desktop.ryos` | `/org/freedesktop/portal/desktop` | `org.freedesktop.impl.portal.Settings`, `…Inhibit` (later `…Background`) | C4 |
| (system bus, no name) agent object e.g. `/dev/ryos/PolkitAgent` | that path | `org.freedesktop.PolicyKit1.AuthenticationAgent` | C9 |
| `dev.ryos.Shell` (placeholder) | `/dev/ryos/Shell` | our control API: `Screenshot(s mode)`, `ToggleLauncher()`, `ShowClipboard()`, `Lock()`, `ReloadTheme()`, `Osd(s kind, d value)` | our CLI + Hyprland binds |
| later: `org.gnome.keyring.SystemPrompter` | gcr-defined | `org.gnome.keyring.internal.Prompter` (⚠ private) | C10 |

D-Bus clients we need: `org.freedesktop.login1` (system), `org.freedesktop.UDisks2` (system),
`org.freedesktop.UPower` (+ `.PowerProfiles`) (system), `org.freedesktop.PolicyKit1` (system),
`org.freedesktop.systemd1` (user: `StartTransientUnit`, `SetEnvironment`), `org.freedesktop.DBus`
(`UpdateActivationEnvironment`, `NameOwnerChanged`), every `org.mpris.MediaPlayer2.*`, SNI items, dbusmenu,
`com.canonical.Unity.LauncherEntry` signal match, `org.freedesktop.portal.Desktop` (for our own use of portals
in the Settings app), later NetworkManager and BlueZ.

### Wayland globals we bind

| Global | Min version | Fallback | Used for |
|---|---|---|---|
| `wl_compositor`, `wl_shm`, `wl_seat`, `wl_output`, `xdg_wm_base` | 4+/1/7+/4/2+ | — | basics; `wl_output` v4 for names |
| `zwlr_layer_shell_v1` | 4 | 3 (no `on_demand`) | all shell surfaces |
| `wp_fractional_scale_manager_v1` + `wp_viewporter` | 1 | integer `wl_output.scale` | crisp rendering |
| `wp_cursor_shape_manager_v1` | 1 | load xcursor ourselves | cursor over our surfaces |
| `ext_session_lock_manager_v1` | 1 | none (refuse to "lock" without it) | C3 |
| `ext_idle_notifier_v1` | 1 (2 for input-only) | none | C2 |
| `ext_data_control_manager_v1` | 1 | `zwlr_data_control_manager_v1` v2 | C7 |
| `ext_image_copy_capture_manager_v1` + `ext_output_image_capture_source_manager_v1` | 1 | `zwlr_screencopy_manager_v1` v3 | C8 |
| `ext_foreign_toplevel_list_v1` / `zwlr_foreign_toplevel_manager_v1` | 1 / 3 | Hyprland IPC only | window list, thumbnails |
| `xdg_activation_v1` | 1 | — | launching, notification/tray activation |
| `zwp_virtual_keyboard_manager_v1` | 1 | clipboard + paste key | emoji, paste-from-history |
| `hyprland_global_shortcuts_manager_v1` | 1 | our D-Bus API called from `hyprctl dispatch exec` | keybinds into the shell without spawning a process |
| `hyprland_focus_grab_manager_v1` | 1 | close popups on our own pointer-leave heuristics | popups |
| `hyprland_toplevel_export_manager_v1` | 1 | ext toplevel capture source | thumbnails |
| `wp_single_pixel_buffer_manager_v1` | 1 | 1×1 shm | cheap solid fills (dim layers) |

### Files we write

| File | Purpose |
|---|---|
| `~/.config/xdg-desktop-portal/hyprland-portals.conf` | backend selection (§3.4) |
| `/usr/share/xdg-desktop-portal/portals/ryos.portal` (install script, needs root) | declares our backend; ⚠ check whether 1.22 also scans `$XDG_DATA_DIRS` so `/usr/local/share` works |
| `/etc/pam.d/ryos-lock` (install script) | locker PAM service |
| `/etc/pam.d/greetd` additions (install script) | `pam_gnome_keyring` auth/session lines |
| `~/.config/systemd/user/ryos-session.target`, `ryos-shell.service`, `ryos-polkit.service` (MVP agent) | §3.5 |
| `~/.config/hypr/ryos/*.lua` (generated) | theme colours, layer rules, global binds; `require()`d from `hyprland.lua` |
| `~/.config/gtk-3.0/{settings.ini,gtk.css}`, `~/.config/gtk-4.0/gtk.css`, dconf keys | GTK theming |
| `~/.config/kdeglobals` and/or `~/.config/qt6ct/{qt6ct.conf,colors/ryos.conf}` | Qt theming |
| `~/.config/environment.d/50-ryos.conf` | `QT_QPA_PLATFORMTHEME`, `XCURSOR_*`, `ELECTRON_OZONE_PLATFORM_HINT`, NVIDIA vars (read by the systemd user manager, so D-Bus-activated services also see them) |
| `~/.local/share/applications/*.desktop` overrides | `StartupWMClass`, Electron flags, T3 AppImage entry |
| `~/.config/mimeapps.list` | defaults (Settings app "Default apps" page) |
| `$XDG_STATE_HOME/ryos/{notifications.json,clipboard/…}` | history |

## 3.4 Portal configuration

```ini
# ~/.config/xdg-desktop-portal/hyprland-portals.conf
[preferred]
default=hyprland;gtk
org.freedesktop.impl.portal.ScreenCast=hyprland
org.freedesktop.impl.portal.Screenshot=hyprland
org.freedesktop.impl.portal.GlobalShortcuts=hyprland
org.freedesktop.impl.portal.FileChooser=gtk
org.freedesktop.impl.portal.AppChooser=gtk
org.freedesktop.impl.portal.Settings=ryos;gtk
org.freedesktop.impl.portal.Inhibit=ryos;gtk
org.freedesktop.impl.portal.Notification=gtk
org.freedesktop.impl.portal.Secret=gnome-keyring
```

- FileChooser: pin **gtk** (mature GTK3 dialog, themeable via C16, bookmarks/recent/GVfs) rather than xdph's
  new hyprtoolkit picker or KDE's (pulls KF6). Revisit when xdph's matures.
- Settings `ryos;gtk`: ours answers `org.freedesktop.appearance` exactly from the active theme (RGB accent,
  which GSettings can't express: GNOME's `accent-color` is a named enum); gtk still supplies
  `org.gnome.desktop.interface` keys that GTK reads through the portal.
- Before our backend exists (MVP), `Settings=gtk` with GSettings `color-scheme='prefer-dark'` gets dark mode
  everywhere.
- Restart the frontend after edits: `systemctl --user restart xdg-desktop-portal`.

## 3.5 Session bootstrap units (what uwsm or KDE would otherwise do)

```text
greetd (PAM: pam_systemd, pam_gnome_keyring) → start-hyprland/Hyprland
  hyprland.lua: exec-once equivalent → `ryos session-start`
     1. SetEnvironment / UpdateActivationEnvironment: WAYLAND_DISPLAY DISPLAY XDG_CURRENT_DESKTOP
        XDG_SESSION_TYPE XDG_SESSION_DESKTOP HYPRLAND_INSTANCE_SIGNATURE
     2. systemctl --user start ryos-session.target
           ryos-session.target  BindsTo=graphical-session.target  Wants=ryos-shell.service
           ryos-shell.service   PartOf=graphical-session.target  Restart=on-failure  Type=notify
                                 (READY=1 after all bus names are owned and first frame is up)
           (MVP) ryos-polkit.service → mate-polkit
  logout: ryos power menu → close windows gracefully → `ryos session-stop`
     (stop target, UnsetEnvironment) → Hyprland exit
```

- Deliberately **don't** pull in `xdg-desktop-autostart.target` (the user's "apps only run when opened" rule).
  Start a short whitelist explicitly: keyring (if not PAM-started), and Fcitx5 when the user enables it.
- `ryos-shell.service` must not be in the same cgroup as apps it launches: launched apps go into their own
  `app-ryos-<id>-<rand>.scope` (C15).

## 3.6 Gotchas

### NVIDIA (RTX 3060, open kernel module 620.73)

- ✅ This PC: `nvidia-drm.modeset=1` on the kernel command line; `nvidia-suspend`, `-resume`, `-hibernate`,
  `-suspend-then-hibernate` services enabled; driver params `PreserveVideoMemoryAllocations: 2`,
  `UseKernelSuspendNotifiers: 1`. Reproduce the same on the KIOXIA install (RPM Fusion's packages set most of
  this), then test suspend/resume with the lock screen up: corrupted textures after resume are the classic
  symptom when video memory preservation is off.
- Explicit sync (`linux-drm-syncobj-v1`, driver ≥ 555, Hyprland ≥ 0.42) fixes most XWayland/Electron flicker.
  If an Electron app still flickers or shows black frames, try `--disable-gpu-compositing` for that app only.
- Environment commonly needed (⚠ re-check the current Hyprland NVIDIA wiki page; our fetch couldn't read the
  body): `LIBVA_DRIVER_NAME=nvidia` and `NVD_BACKEND=direct` (VA-API via `libva-nvidia-driver`, mostly helps
  Firefox; Chromium's VA-API on NVIDIA is unreliable), `__GLX_VENDOR_LIBRARY_NAME=nvidia`. Treat
  `GBM_BACKEND=nvidia-drm` as optional (historically broke some apps).
- Hardware cursor glitches have needed `cursor:no_hardware_cursors` in the past (⚠ check the current option).
- **Our own renderer**: start with `wl_shm` + CPU rendering (pixman-style compositing, FreeType/HarfBuzz text).
  It sidesteps NVIDIA EGL/GBM client quirks entirely, panels are small, and Hyprland does the blur. Move hot
  paths to GLES (EGL on `wl_egl_window` via `egl-wayland`) only if profiling demands it.
- Screen sharing on NVIDIA through xdph uses dmabuf; if you get black frames, test the shm fallback in xdph's
  config and update both Hyprland and xdph together (they are tied by the `hyprland_toplevel_export` protocol).

### Electron and Chromium (T3 Code, VS Code, Brave, Discord)

| Issue | Fix |
|---|---|
| Runs under XWayland (blurry on fractional scale, no IME, no per-monitor scale) | recent Chromium/Electron auto-select Wayland (⚠ version-dependent); older: `--ozone-platform-hint=auto` or `ELECTRON_OZONE_PLATFORM_HINT=auto`. For apps still on XWayland, Hyprland `xwayland:force_zero_scaling` + per-app scale flag |
| **Flags files** | ✅ Fedora's Brave wrapper (`/opt/brave.com/brave/brave-browser`) and VS Code wrapper (`/usr/share/code/bin/code`) **don't read any `*-flags.conf`** (that's an Arch packaging convention). Use `.desktop` overrides in `~/.local/share/applications`, `~/.vscode/argv.json` (supports `"password-store"`), or `brave://flags` |
| Passwords stored as "basic" (unencrypted) | `--password-store=gnome-libsecret` (Brave/Chromium/Electron); VS Code: `"password-store": "gnome-libsecret"` in `argv.json` |
| IME doesn't work | `--enable-wayland-ime --wayland-text-input-version=3` |
| Tray icon missing | the watcher must exist **before** the app starts (fine in normal use; matters when restarting the shell). Test whether each app re-registers after a shell restart |
| Tray left click opens nothing / menu empty | call `AboutToShow(0)` before `GetLayout`; respect `ItemIsMenu` |
| Notifications: click does nothing | send `ActionInvoked(id, "default")` for body clicks and the `ActivationToken` signal first |
| Screen share | WebRTC uses the ScreenCast portal via PipeWire (default in current Chromium). Discord's official client has a long history of broken Wayland screen share / missing audio; Vesktop is the usual alternative (⚠ test current Discord) |
| Push-to-talk / global hotkeys | only via the GlobalShortcuts portal (Chromium has a `GlobalShortcutsPortal` feature; ⚠ Discord support varies). Users bind it in Hyprland config as a `global` bind |
| Dock icon doesn't match the window | ship `.desktop` overrides with `StartupWMClass` = Hyprland `class` (read it with `hyprctl clients`). **T3 Code is an AppImage**: it has no system `.desktop` file, so create one with `Icon=`, `StartupWMClass=`, and an `Exec` pointing at the AppImage |
| App spawns subprocesses with odd env | AppImages export `APPIMAGE`, `APPDIR`, `ARGV0` into children (this PC's notes record `ARGV0` breaking mise inside T3). Our launcher must pass a clean env; it can't fix what the AppImage runtime adds |
| Dark mode | portal `color-scheme` (our Settings backend or GSettings via gtk) |

### Flatpak apps

- Portals are the **only** desktop contract inside the sandbox (file dialogs, open-URI, screenshots,
  screencast, settings, secrets, inhibit, background). A wrong `hyprland-portals.conf` shows up here first.
- File access from dialogs goes through `xdg-document-portal` (FUSE at `/run/user/$UID/doc`): needs `fuse3`.
- Dark mode/accent: works via portal Settings. GTK3 Flatpaks need the theme as a Flatpak extension
  (`org.gtk.Gtk3theme.adw-gtk3-dark`); Qt Flatpaks read `kdeglobals` only if granted.
- Tray: apps need `--talk-name=org.kde.StatusNotifierWatcher` (chat apps usually have it).
- Notifications: direct `org.freedesktop.Notifications` if permitted, else the Notification portal → gtk
  backend → us.
- Background portal: neither xdph nor gtk implements it, so "run in background"/autostart requests fail. That
  fits the "apps run only when opened" rule; implement `impl.portal.Background` in our backend only if an app
  misbehaves without it.
- Launcher: include `/var/lib/flatpak/exports/share` and `~/.local/share/flatpak/exports/share` in the app
  search path even if `XDG_DATA_DIRS` arrived without them (sessions started without a login shell can miss
  `/etc/profile.d/flatpak.sh`).
- `wp_security_context_v1` lets Hyprland hide privileged protocols (data-control, screencopy, layer-shell)
  from Flatpak apps.

### XWayland

- X11-only screen-sharing apps can't see Wayland windows: `xwaylandvideobridge` (✅ in Fedora) bridges it.
- No XSETTINGS daemon on Hyprland: X11 GTK apps fall back to `~/.config/gtk-3.0/settings.ini`, so write it.
- Clipboard/primary between X11 and Wayland is bridged by Hyprland; our data-control client sees it as usual.

### Nested testing inside KDE (Phases 0–2)

- The host session bus already has `org.freedesktop.Notifications` (plasmashell), `org.kde.StatusNotifierWatcher`
  (kded6), `org.freedesktop.ScreenSaver` (PowerDevil). Never steal them: run nested tests with a **private
  session bus** and a **private `XDG_RUNTIME_DIR`** (the standing rules forbid sharing `/run/user/1000` with
  `dbus-run-session`), plus `prlimit --core=1:1` and `ulimit -c 0`.
- Portals in the nested session: start our own `xdg-desktop-portal`, `-gtk` and xdph on that private bus with
  the nested `WAYLAND_DISPLAY`.
- The systemd user manager is the host's. Launching apps into scopes from a nested test would mix them into
  the host session: detect "no matching systemd session" and fall back to plain fork/exec in tests.
- System-bus contracts (logind, udisks, polkit) are the real host's: in nested mode, run them read-only (don't
  suspend or power off the host from a test!). Make "dry-run" a build option for power actions.
- `ext-session-lock` inside nested Hyprland locks only the nested window: safe to test.

## 3.7 Zig core notes that follow from the contracts

- **One event loop** (`epoll`): Wayland display fd, session + system D-Bus fds, Hyprland `.socket2.sock`,
  `timerfd`s (clock, OSD hide, notification expiry, idle ladder), `signalfd`, `inotify` (`applications/`,
  `mimeapps.list`, theme files, Lua config), `eventfd`s from worker threads (PAM, polkit, image decoding,
  clipboard reads).
- **D-Bus library: sd-bus** (`libsystemd`, always present on Fedora). C API, integrates with an external loop
  (`sd_bus_get_fd`, `sd_bus_get_events`, `sd_bus_get_timeout`, `sd_bus_process`), vtables for exported objects,
  `sd_bus_track` for "drop inhibitor when client vanishes". Simpler and better maintained than libdbus.
  A pure-Zig D-Bus is possible but large.
- **GLib-only libraries** (`libpolkit-agent-1`): run them on a dedicated thread with its own
  `GMainContext`, talk to the main loop via `eventfd` + a queue.
- **PAM on a worker thread**; the conversation callback blocks on a condition variable while the UI thread
  collects input.
- **Lua boundary:** Lua owns layout, theme, widgets, keybinding tables. Zig owns protocols, security-sensitive
  flows (lock, polkit, password fields: Lua should never see the password string), and anything with a fd.
  Expose typed events to Lua (`on_notification`, `on_workspace`, `on_window`), not raw D-Bus.
- **Crash domains:** `ryos shell` (panel, popups, notifications, tray, clipboard, OSD) and `ryos lock`
  (locker + PAM only, minimal Lua or none) as separate processes of one binary. Clipboard history survives a
  shell restart by persisting to `$XDG_STATE_HOME`; tray items re-register; notifications in flight are lost
  (as on Plasma).
- **Images:** PNG decode (stb-style or libpng), SVG for icons (lunasvg/resvg/librsvg: pick by dependency
  weight), and ARGB32 network-order conversion for SNI pixmaps.
- **Hyprland IPC wrapper:** check `j/version` on startup, keep one parser per event name, ignore unknown
  events, fail soft (degraded panel) on parse errors.

## 3.8 Build order: MVP to KDE-parity daily driver

Each milestone ends with a check you can do yourself (the `PLAN.md` style). Phase numbers refer to `PLAN.md`.

| # | Milestone | Contracts | Done when | Phase |
|---|---|---|---|---|
| M0 | Session skeleton | 1.0, C1 basics | Nested Hyprland on a private bus/runtime dir; our layer-shell bar draws; Hyprland blurs it via layer rule; env import + `ryos-session.target` work in a VM | 0 |
| M1 | Panel + dock + launcher | C1, C15 | Clock with seconds, workspaces 1–6 from IPC, pinned/running icons with correct icons for Ghostty, Brave, VS Code, T3 (AppImage) and a Flatpak; launching uses activation tokens + scopes; installing a `.desktop` file shows up without restart | 1 |
| M2 | Notifications | C5 | `notify-send` with actions/urgency/replace/image works; Brave and VS Code notifications clickable and raise their window; history + DND; Discord badge via LauncherEntry | 2 |
| M3 | Tray | C6 | Electron (Discord/Slack), Qt (KeePassXC), Ayatana (if any) icons show, menus open on first click with checkboxes/submenus; items survive a shell restart (or document which don't) | 1–2 |
| M4 | Clipboard | C7 | copy in a terminal, close it, paste still works; images round-trip; KeePassXC passwords never land in history; no CPU spin with a stuck source | 2 |
| M5 | Screenshots + OSD + audio + MPRIS | C8, C12, C11 | hotkey → frozen overlay in one frame (no fade), region/window/screen; copy + save + notification; volume/mute keys show OSD via libpulse; media keys control the right player | 2 |
| M6 | Lock, idle, power | C3, C2, C14 | `loginctl lock-session`, idle timeout, and suspend all lock **before** the screen shows; YouTube in Brave prevents idle; power button opens our power menu; logout closes apps gracefully; killing the shell process never unlocks | 2 |
| M7 | Polkit + keyring + portals config | C9, C10, C4 | MVP: `mate-polkit` + gnome-keyring unlocked by greetd PAM; Brave/VS Code use libsecret; file chooser, screen share (Brave + a Flatpak) and screenshot portal work; then swap in the native polkit agent | 2 → 4 |
| M8 | Theme engine + Settings app | C16, C4 (our Settings backend) | switching among the 7 themes recolours shell, Hyprland, Ghostty, GTK3/4, Qt and flips dark/light in Brave/VS Code/Flatpaks with zero restarts of the shell (apps that need restart are listed) | 3 |
| M9 | Real hardware | all | on the KIOXIA install with the RTX 3060: suspend/resume ×10 with lock, screen share in Brave and Discord, Electron apps on Wayland, idle RAM/CPU vs KDE measured | 4 |
| M10 | Drives, network, Bluetooth, IME, emoji | C13, C18, C17 | USB stick: notify, mount, safe remove; LUKS stick unlocks with our dialog; new Wi-Fi from our popup (NM secret agent); Bluetooth pairing; emoji picker types into Brave and a GTK app; Fcitx5 optional | 4–5 |
| M11 | KDE-parity polish | — | inline reply, notification history persisted, clipboard actions, window thumbnails on hover, screenshot annotation + screen recording, keyring prompter in-shell, Background portal if needed, accessibility basics | 5 |

---

## Appendix A. Test commands

Run inside the test session (nested private bus, VM, or the KIOXIA install), never against the host KDE
session's names.

```sh
# Wayland: which globals and versions does this Hyprland build expose?
wayland-info | grep -E 'interface:' | sort          # (wayland-utils)
hyprctl version; hyprctl -j clients | head

# Who owns the contract names?
busctl --user list | grep -E 'Notifications|StatusNotifier|ScreenSaver|secrets|portal|mpris'
busctl --user introspect org.freedesktop.Notifications /org/freedesktop/Notifications

# Notifications
notify-send -u critical -A default=Open -A later=Later -h string:desktop-entry:org.gnome.Nautilus "Title" "Body <b>bold</b>"
gdbus call --session -d org.freedesktop.Notifications -o /org/freedesktop/Notifications \
  -m org.freedesktop.Notifications.GetCapabilities

# Tray
busctl --user get-property org.kde.StatusNotifierWatcher /StatusNotifierWatcher \
  org.kde.StatusNotifierWatcher RegisteredStatusNotifierItems

# Portals
gdbus call --session -d org.freedesktop.portal.Desktop -o /org/freedesktop/portal/desktop \
  -m org.freedesktop.portal.Settings.ReadOne org.freedesktop.appearance color-scheme
/usr/libexec/xdg-desktop-portal -v -r      # replace the running frontend with a verbose one
journalctl --user -u xdg-desktop-portal -u xdg-desktop-portal-gtk -f

# Idle inhibit
dbus-monitor --session "interface='org.freedesktop.ScreenSaver'"
systemd-inhibit --list

# Lock / logind
loginctl lock-session; loginctl show-session $XDG_SESSION_ID -p LockedHint -p IdleHint

# Clipboard
wl-copy --type text/plain 'hello'; wl-paste --list-types
printf secret | wl-copy --type x-kde-passwordManagerHint   # then copy text and check history

# Media
playerctl -l; playerctl metadata

# Audio
pactl subscribe; wpctl status

# Drives
udisksctl status; gdbus introspect --system -d org.freedesktop.UDisks2 -o /org/freedesktop/UDisks2 -r | head

# Polkit
pkexec true

# App identity
hyprctl -j clients | jq -r '.[] | "\(.class)\t\(.initialClass)\t\(.title)"'
systemd-cgls --user-unit app.slice
```

## Appendix B. Open questions and unverified items

| # | Item | How to settle it |
|---|---|---|
| 1 | Hyprland source on Fedora 45 (COPR vs self-build vs other compositor) | user decision; then check chroot/build dates of the chosen COPR |
| 2 | Does the target Hyprland advertise `ext_data_control_manager_v1`, `zxdg_exporter_v2` (xdg-foreign), `ext_background_effect_manager_v1`, `zwp_text_input_v1` | `wayland-info` on the target build |
| 3 | Hyprland 0.55+ Lua syntax for layer rules (`blur`, `ignorealpha`, `noanim`), permissions (`screencopy`), global binds, `misc:allow_session_lock_restore` | current wiki for the installed version |
| 4 | Whether `xdg-desktop-portal 1.22` reads `.portal` files from `$XDG_DATA_DIRS` (so `/usr/local/share` works) | read `man xdg-desktop-portal` / source for 1.22 |
| 5 | Exact NVIDIA env vars recommended for current Hyprland | Hyprland wiki NVIDIA page (our fetch couldn't read the body) |
| 6 | Which Electron apps re-register tray items after a watcher restart | M3 test |
| 7 | Discord (official) Wayland screen share + audio + PTT status | M9 test; Vesktop as fallback |
| 8 | Which file manager provides `org.freedesktop.FileManager1` and `inode/directory` on the new install | user decision (Nautilus, Dolphin, Thunar, or a built-in minimal one later) |
| 9 | `oo7-daemon` PAM unlock support (vs gnome-keyring) | oo7 docs |
| 10 | gcr private prompter interface details (for an in-shell keyring prompt) | gcr source (`gcr/gcr-system-prompter.c`) |
| 11 | Whether `gvfs` / `gvfs-mtp` and a greetd frontend (tuigreet/regreet/gtkgreet) are in Fedora 45 | `dnf repoquery` when online |

## Appendix C. Sources

Specs and upstream docs (the canonical references for every interface listed above):

- Desktop Notifications spec: https://specifications.freedesktop.org/notification-spec/latest/
- StatusNotifierItem: https://www.freedesktop.org/wiki/Specifications/StatusNotifierItem/ and KDE's
  `kstatusnotifieritem` sources; dbusmenu XML: `libdbusmenu` `dbus-menu.xml`
- XDG Desktop Portal docs: https://flatpak.github.io/xdg-desktop-portal/docs/ (and `man portals.conf`)
- Secret Service API: https://specifications.freedesktop.org/secret-service-spec/latest/
- MPRIS 2.2: https://specifications.freedesktop.org/mpris-spec/latest/
- Desktop Entry, Icon Theme, Shared MIME-info, MIME apps, Autostart, Base Directory specs:
  https://specifications.freedesktop.org/
- systemd-logind D-Bus API: `man org.freedesktop.login1`; systemd desktop-environment integration (scopes and
  slices): https://systemd.io/DESKTOP_ENVIRONMENTS/
- polkit agent API: `man polkit`, https://www.freedesktop.org/software/polkit/docs/latest/
- UDisks2 D-Bus API: https://storaged.org/doc/udisks2-api/latest/
- Wayland protocol registry: https://wayland.app/protocols/ (layer-shell, ext-session-lock, ext-idle-notify,
  ext-data-control, ext-image-copy-capture, foreign-toplevel, text-input-v3, input-method-v2)

Checked online on 2026-12-08:

- Fedora Hyprland retirement: https://bugzilla.redhat.com/show_bug.cgi?id=2385067,
  https://bugzilla.redhat.com/show_bug.cgi?id=2366813,
  https://bugzilla.redhat.com/show_bug.cgi?id=2385739,
  https://discussion.fedoraproject.org/t/hyprland-package-seems-to-be-missing-from-fedora-43-repositories/172183,
  https://discussion.fedoraproject.org/t/sdegler-hyprland/173920
- Hyprland releases (v0.57.2 latest; v0.54.0 ext-image-copy-capture; v0.57.1 session-lock fix):
  https://github.com/hyprwm/Hyprland/releases
- Hyprland Lua config (0.55): https://hypr.land/news/26_lua/, https://phoronix.com/news/hyprland-0.55-wayland-comp
- xdph portal file and v1.5.0: https://raw.githubusercontent.com/hyprwm/xdg-desktop-portal-hyprland/main/hyprland.portal,
  https://github.com/hyprwm/xdg-desktop-portal-hyprland/releases
- Hyprland must-haves and NVIDIA pages: https://wiki.hypr.land/Useful-Utilities/Must-have/,
  https://wiki.hypr.land/Nvidia/
- ext-data-control: https://wayland.app/protocols/ext-data-control-v1

Checked on this PC on 2026-12-08 (read-only): installed portal backends and `kde-portals.conf`, portal interface
XMLs, D-Bus service files for secrets/notifications/FileManager1/gcr prompter, `/etc/xdg/autostart`, polkit helper
units, package versions in the cached Fedora 45 metadata, wayland-protocols 1.50 staging list, Brave and VS Code
wrapper scripts, NVIDIA driver params and suspend units.
