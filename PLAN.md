# ryos: our own desktop + Fedora distro: plan

Started 2026-12-08. Name **ryos** (user, 2026-12-08). Repo `~/developer/zig/ryos` (local git only until the user says push).
Reverse-DNS prefix for bus names, portal ids and app ids: `io.github.fakelozic.ryos` (the GitHub account we control).

## Decisions made 2026-12-08 (evening)
1. **Hyprland is built from source** by our own build script (full control over versions and build flags), not from a COPR.
   Pinned versions live in one file; the script builds the whole `hypr*` stack into a prefix we own.
2. **Our own file manager, `buzz`** (Zig, same look as the shell). It provides `org.freedesktop.FileManager1`
   and `inode/directory`. Until buzz exists, `xdg-open` on a folder falls back to a terminal in that folder.
3. **No arc/fan dock** (prototyped and rejected 2026-12-08). Apps stay in the KDE-style bottom panel.
Full contract reference: [docs/DE_CONTRACTS.md](docs/DE_CONTRACTS.md).
Clickable UI prototype: [design/prototype.html](design/prototype.html) (open in a browser; Alt stands in for Meta).

---

## Decisions (user, 2026-12-08)

- **Base OS: Fedora Minimal (Everything netinstall).** No AUR, minimal maintenance. "Our distro" = a minimal Fedora install + our install script (via local `git bundle` during development, or GitHub once approved) that installs the compositor, our custom shell, and config. A `bootc` image or ISO can come later.
- **Compositor: Hyprland (behind a thin Zig compositor adapter).** Chosen over `dwl` and `MangoWC` for NVIDIA support, built-in JSON IPC, blur/shadows/animations, and `xdg-desktop-portal-hyprland`. Keeping compositor-specific code (IPC, layer rules, workspace/window control) behind a small Zig adapter interface means swapping compositors later is a small file, not a rewrite.
  - **⚠ Packaging conflict on Fedora 45:** `hyprland` and `xdg-desktop-portal-hyprland` were retired from official Fedora repos in late 2025 (`sway 1.12`, `niri 26.04`, `labwc 0.20.2`, and `xdg-desktop-portal-wlr 0.9.0` *are* in official repos). **Resolved: we build the full stack from source** (see "Decisions made 2026-12-08 (evening)").
- **All-in-one custom shell (Zig core + embedded Lua):** no Quickshell/Qt bloat and no gluing together separate third-party ricing tools (`waybar`, `mako`, `cliphist`, `wofi`, `hyprlock`, `hyprshot`, `hypridle`).
  - **Single binary, two independent crash domains (separate systemd user units):**
    - `ryos-shell.service` (`ryos shell`): panel, dock, launcher, notifications, tray, clipboard, screenshots, OSD, MPRIS, Settings.
    - `ryos-lock.service` (`ryos lock`, or a tiny `ryos idled` + `ryos lock` unit): owns `ext_session_lock_v1` + PAM, logind `Lock`/`Unlock`, `PrepareForSleep` delay inhibitor, `handle-power-key` inhibitor, and the idle→lock trigger. Because it is in its own cgroup/unit (never spawned inside `ryos-shell.service`), a shell crash or restart during suspend or while locked can never kill the locker or resume unlocked. Zero Lua in `ryos lock`: it reads a flat compiled theme cache written by the theme engine (with built-in fallback colours).
  - **Zig 0.17 core:**
    - Single `epoll` event loop; Wayland bindings generated cleanly for Zig 0.17; C headers via `translate_c` in `build.zig` (never `@cImport`, removed in 0.17); vendored pinned Lua 5.4.
    - D-Bus via `sd-bus` (`libsystemd`); `libpolkit-agent-1` wrapped in a tiny C shim on a dedicated GLib thread (never re-implementing polkit 127's socket-activated helper); `libpulse` via `pa_mainloop_api` on our `epoll` loop (or threaded mainloop + `eventfd`); PAM on a worker thread.
    - `wl_shm` + CPU rendering first (sidesteps NVIDIA EGL/GBM client quirks; Hyprland does the frosted blur behind our surfaces; move hot paths to GLES only if profiling demands it).
    - Hotkeys via `hyprland_global_shortcuts_manager_v1` (no process spawn per keypress, keeping screenshot overlay single-frame).
  - **Embedded Lua:** config, 7-theme definitions, panel/widget layout, snapping/keybind tables, hot-reloadable without recompiling Zig. Lua never sees passwords or raw file descriptors.
  - **Hyprland 0.55+ Lua config:** Hyprland 0.55+ (latest 0.57.2) uses `~/.config/hypr/hyprland.lua`. Our theme engine writes `~/.config/hypr/ryos/*.lua` atomically (temp file + rename) and triggers a reload over IPC.
- **Windows behave like today:** floating by default (float-everything window rule), 6 desktops (`Meta+1..6`), focus follows the mouse, no title bars, plus keyboard snapping (centre, halves, main+side). Hidden windows on the special workspace are persisted/restored across shell restarts so none get stranded.
- **Panel like today's KDE panel:** one full-width floating bar at the bottom.
  - Left: clock with seconds (JetBrains Mono), launcher, desktops 1–6 (plain numbers in square cells; current = soft highlight, desktops with windows = brighter number, empty = dim; no dots; scroll to switch).
  - Centre (always centred): app icons, pinned + running; click to switch, click the focused one to hide it, several windows = count badge and clicks cycle, windows on other desktops switch desktop.
  - Right: RAM indicator, StatusNotifier tray (native frosted dbusmenu popups), show-desktop strip.
- **Themes, one file each (colours + wallpaper):** Doomsday (default), Forge, Rooftop, Tokyo Night, Gruvbox Hard, Nord, Solitude (Omarchy's palette — credit under its license).
- **Look settings live in a Settings app** (theme picker with previews, corner shape G2/G1/square, corner size, frost, glass darkness, panel position, focus follows mouse, shortcut list, default apps); changes apply instantly, nothing floats over the desktop.
- **Spare 224 GB KIOXIA SATA SSD (`sda1`, btrfs, label `backup`)** becomes the real-hardware test disk (moved up to **Phase 0b** so session/PAM/keyring/polkit/logind contracts are tested for real from Phase 1 onward), **only after its contents move to the Windows drive** (Lexar 256 GB, `nvme0n1p3`, NTFS) and checksums are verified from disk. Daily Fedora/KDE on the WD NVMe is never touched.

---

## Architecture & DE contract split

Summarised from [docs/DE_CONTRACTS.md](docs/DE_CONTRACTS.md) (18 contracts, C1–C18):

| Layer | Owned by | Responsibilities |
|---|---|---|
| **Compositor + portals** | Hyprland + `xdg-desktop-portal-hyprland` + `xdg-desktop-portal-gtk` | Windowing, XWayland, DRM/KMS, explicit sync, input/IME, frosted blur behind our layer-shell surfaces (layer rules + alpha threshold), shadows, animations, ScreenCast/Screenshot/GlobalShortcuts portals (`xdph`), FileChooser/AppChooser/OpenURI/Notification portals (`gtk`). |
| **Stock Fedora daemons** | Fedora 45 packages | PipeWire + WirePlumber (`pipewire-pulse`), `gnome-keyring` + `pam_gnome_keyring` (Secret Service), `gcr-ssh-agent.socket` (SSH agent), `polkit 127` (`mate-polkit` as MVP agent until ours replaces it), `udisks2` + `gvfs`, `upower`, `tuned-ppd`, `systemd-logind`, `greetd` (`agreety`/`tuigreet` in Phase 0b), optional `fcitx5`. |
| **Our Zig + Lua shell (`ryos`)** | `ryos-shell.service` + `ryos-lock.service` | **Core 6 (must-have):** notifications (`org.freedesktop.Notifications` + history + DND + `LauncherEntry` badges), tray (`StatusNotifierWatcher` + host + frosted dbusmenu), persistent clipboard (`ext`/`zwlr` data-control, never stores offers carrying `x-kde-passwordManagerHint`), frozen-screen screenshots (`ext_image_copy_capture`/`wlr-screencopy`), lock screen (`ext_session_lock_v1` + PAM), audio/volume OSD (`libpulse`). **Cohesion 4 (MVP stock → ours):** idle manager + `org.freedesktop.ScreenSaver` + `Inhibit` portal backend (M6), MPRIS/media keys, native polkit agent (`libpolkit-agent-1`, Phase 4), `Settings` portal backend (`org.freedesktop.impl.portal.desktop.ryos` + `ryos.portal` + D-Bus activation file, Phase 3). |
| **Session bootstrap** | `ryos session-start` + systemd user units | Imports `WAYLAND_DISPLAY`, `DISPLAY`, `XDG_CURRENT_DESKTOP`, `XDG_SESSION_TYPE`, `XDG_SESSION_DESKTOP`, `HYPRLAND_INSTANCE_SIGNATURE` into systemd user manager & D-Bus activation; starts `ryos-session.target` → `ryos-shell.service` (`Type=notify`, `Restart=on-failure`) + `ryos-lock.service`. Deliberately skips `xdg-desktop-autostart.target` ("apps only run when opened"), while explicitly whitelisting `xdg-user-dirs-update` and AT-SPI. Launches apps into `app-ryos-<id>-<rand>.scope` with `xdg_activation_v1` tokens. |

### Hyprland tuning & optimization (verify option names against installed Lua config)
- Single Zig+Lua daemon replacing 10+ helper daemons.
- Keep defaults `misc:vfr = true` and `blur:new_optimizations = true`; disable Hyprland logo/splash/default wallpaper; set `misc:allow_session_lock_restore = true` and float-everything window rule.
- Keep `render:direct_scanout = 0` initially (flicker risk on NVIDIA); test `2` on the RTX 3060 in Phase 4.
- Cheap blur (`passes = 1`–`2`), small shadow range (~10–14, `render_power = 2`), snappy 150–200ms animations, zero Hyprland C++ plugins.
- Version-checked thin IPC wrapper (`j/version` on startup, fail soft on unknown events).

---

## Facts checked on this PC (2026-12-08)

- **Toolchain & OS:** Zig 0.17.1, Fedora 45 repos + RPM Fusion for NVIDIA.
- **Hardware:** i5-12400F, 16 GB RAM, NVIDIA RTX 3060 (open kernel module 620.73, `PreserveVideoMemoryAllocations: 2`, `UseKernelSuspendNotifiers: 1`, `nvidia-suspend`/`-resume`/`-hibernate` enabled).
- **Disks:** WD 500 GB NVMe = daily Fedora/KDE (untouched); Lexar 256 GB NVMe = Windows NTFS; KIOXIA 224 GB SATA = `backup` btrfs, unmounted.
- **Electron/Chromium flags on Fedora (KIOXIA install only — never touch daily WD `$HOME`):** Brave and VS Code wrappers do **not** read `*-flags.conf`. Ship `.desktop` overrides (generated/checked against current Brave `Exec`) and `~/.vscode/argv.json` with `--password-store=gnome-libsecret` and Wayland/IME flags on the KIOXIA install. Discord is a Flatpak: apply `flatpak override --user` on KIOXIA only.

---

## Phases (mapped to M0–M11 in `DE_CONTRACTS.md`)

Each phase ends with a check you do yourself before the next starts.

### Phase 0a: local repo, build deps & nested bar (`M0` UI)
- Settle open decisions: Hyprland source on Fedora 45, file manager (`org.freedesktop.FileManager1`), and project name.
- Read the Zig knowledge bank (`README`, cheatsheet, `lessons.md`) before writing Zig.
- New git repo (local only; GitHub only when approved).
- Install build deps: `wayland-devel`, `wayland-protocols-devel`, `wayland-utils`, `libxkbcommon-devel`, `systemd-devel` (`sd-bus`), `pam-devel`, `pulseaudio-libs-devel`, `polkit-devel`, `glib2-devel`, `freetype-devel`, `harfbuzz-devel`, `fontconfig-devel`, `libpng-devel`, chosen SVG library, and vendored Lua 5.4.
- Build the thin compositor adapter + `epoll` loop + `wl_shm` layer-shell client + nested test harness (throwaway `HOME` + `XDG_*` on disk, private `XDG_RUNTIME_DIR`, private session bus with `org.freedesktop.secrets` masked, read-only/stubbed system bus).
- **Done when:** nested Hyprland runs in the isolated harness, our Zig layer-shell bar draws with G2 squircle corners, Hyprland blurs behind it with a clean edge at G2 corners (`ignorealpha` verified), and `wayland-info` confirms available globals.
- **Status 2026-12-08: done except the bus stubs.**
  - The full Hyprland 0.57.2 stack is built from source by `scripts/hypr/build.sh`.
  - `scripts/nested.sh` runs it isolated, with a throwaway HOME, XDG folders and runtime folder, a private session bus, no core dumps and capped memory.
  - `ryos shell` draws the bar with G2 corners and blur. The blur edge is clean at a zoomed corner.
  - The bar shows workspaces live through Hyprland IPC, plus the date and a clock with seconds.
  - Idle cost: about 0.1% CPU and 4.5 MB RSS (release build).
  - `wayland-info` lists every global the plan needs:
    - layer-shell, session-lock and data-control;
    - foreign-toplevel, ext-workspace and screencopy;
    - `ext_background_effect_v1`, a standard blur request that could replace the layer rule.
  - Not done yet:
    - masking `org.freedesktop.secrets` and stubbing the system bus in the harness;
    - clicking a workspace number is not tested (needs a virtual-pointer test tool);
    - `hyprland-guiutils` is not built (Hyprland warns about it);
    - the harness starts `Hyprland` directly instead of through `start-hyprland`.

### Phase 0b: KIOXIA real-hardware test install (`M0` session)
1. **Safe backup of KIOXIA (`sda1`) to Lexar (`nvme0n1p3`):**
   - Confirm Windows was shut down fully (Fast Startup/hibernation off) and check Lexar for BitLocker / device encryption.
   - Run `btrfs scrub -r` on `sda1`; mount `subvolid=5` read-only and run `btrfs subvolume list` so no subvolumes/snapshots are missed.
   - Check actual archive size against Lexar free space (reflinked snapshots expand in tar).
   - Archive with `tar --xattrs --acls --numeric-owner -S` (or `btrfs send` stream file) onto Lexar, generate a `sha256` manifest from the source, unmount + remount + drop caches, and verify checksums from disk. Wipe `sda1` only after your explicit confirmation.
2. **Safe Fedora Minimal install on KIOXIA:**
   - Select **only** the KIOXIA disk and create a new EFI partition on it (best: disable/unplug WD and Lexar during install so Anaconda cannot touch WD's `EFI/fedora` or GRUB). Restore firmware boot order afterwards; enroll KIOXIA's `akmod-nvidia` MOK if Secure Boot is on.
3. **Install base stack via local `git bundle` (no public push required):**
   - Install script refuses to run if `plasma-workspace` is present or root UUID doesn't match KIOXIA.
   - Installs compositor, `ryos`, `greetd` (`agreety` or `tuigreet`) + `pam_gnome_keyring`, `gcr-ssh-agent.socket`, `ryos-session.target`, `ryos-shell.service`, `ryos-lock.service`, `hyprland-portals.conf`, and RPM Fusion NVIDIA driver.
- **Done when:** booting KIOXIA from the UEFI menu logs in via `greetd`, starts `ryos-session.target` cleanly with imported env vars, and shows our frosted bar on the RTX 3060 while daily KDE on WD remains completely untouched.

### Phase 1: Hyprland base config, minimal widget kit, panel, dock & launcher (`M1`)
- Configure Hyprland (`hyprland.lua` + generated `ryos/*.lua`): float-everything rule, 6 workspaces (`Meta+1..6`, `Meta+Shift+1..6`), focus follows mouse, keyboard repeat (250 ms / 35/s), flat mouse accel (Razer Viper Mini), keyboard snapping (centre, halves, main+side), blur + slight drop shadows, `hyprland_global_shortcuts_manager_v1`.
- Build **minimal widget kit** in Zig+Lua: text entry, `xkbcommon` compose, client-side key repeat (`repeat_info`), focus, scrolling, paste.
- Build **wallpaper + bottom panel**: clock with seconds, workspace switcher (1–6), centred pinned/running app dock (window→`.desktop` mapping, Ghostty/Brave/VS Code/T3 AppImage/Flatpak icons, `StartupWMClass` overrides, hidden-window persistence), RAM indicator, show-desktop strip.
- Build **fuzzy app launcher** + window jump across all 6 desktops, launching into `app-ryos-<id>-<rand>.scope` on KIOXIA (fork/exec fallback in nested tests) with `xdg_activation_v1` tokens and `inotify` reload of `.desktop` files.
- **Done when:** UI works smoothly nested, and on KIOXIA you can launch into scopes, switch, hide, and snap Ghostty, Brave, VS Code, T3, and a Flatpak with new `.desktop` files appearing without restart.

### Phase 2: integrated shell features (`M2`–`M7` MVP)
- **Notifications (`M2`):** `org.freedesktop.Notifications` server (frosted cards, actions + activation tokens, urgency, replace, images, history, DND + auto-DND on fullscreen/screencast, `LauncherEntry` badges).
- **Tray (`M3`):** `StatusNotifierWatcher` + host + frosted dbusmenu renderer (`AboutToShow(0)` before `GetLayout`, respect `ItemIsMenu`).
- **Clipboard (`M4`):** `ext`/`zwlr` data-control history (text + images, persists to `$XDG_STATE_HOME`, survives app close, never stores offers carrying `x-kde-passwordManagerHint`, searchable frosted popup).
- **Screenshots + Audio/OSD + MPRIS (`M5`):** frozen-screen overlay via `ext_image_copy_capture`/`wlr-screencopy` (no fade, region/window/screen, copy + save + notify), `libpulse` volume/mute + frosted OSD (nested audio uses private PipeWire/WirePlumber/pipewire-pulse, never host `PULSE_SERVER`), MPRIS media controls + key routing.
- **Lock + Idle + Power (`M6`):** `ryos-lock.service` (`ext_session_lock_v1` + PAM on worker thread; nested tests use `pam_start_confdir()` with a no-`pam_faillock` stack), idle ladder + `org.freedesktop.ScreenSaver` + our `Inhibit` portal backend, logind `Lock`/`Unlock`/`PrepareForSleep`/`SetLockedHint` + `handle-power-key` inhibitor, graceful logout power menu. Explicitly test `kill -9` on `ryos shell` while locked and during `PrepareForSleep`.
- **Polkit + Keyring + Portals (`M7` MVP on KIOXIA):** `mate-polkit` + `gnome-keyring` (PAM-unlocked) + Brave/VS Code `gnome-libsecret` overrides + verified `hyprland-portals.conf` (file chooser, screen share, screenshot).
- **Done when:** a full day's work on KIOXIA covers notifications, tray, clipboard, frozen screenshots, lock, OSD, media keys, and portals with zero third-party ricing glue.

### Phase 3: Settings app & 7-theme engine (`M8`)
- Single Lua theme file format (colours + wallpaper) for all 7 themes + flat compiled cache for `ryos lock`.
- Theme fan-out (target-root guarded so nested runs only touch throwaway `HOME`): updates our shell, generated Hyprland Lua module (atomic write + IPC reload), Ghostty, GTK3/4 (`settings.ini`, `gtk.css`, dconf), Qt (`qt6ct` — avoiding `plasma-integration`/KF6), cursor, icon theme, fontconfig, and our `org.freedesktop.impl.portal.desktop.ryos` `Settings` backend (`ryos.portal` + D-Bus activation file) for dark mode + RGB accent.
- Settings app covering Appearance, Panel, Windows, Shortcuts, and Default Apps.
- **Status 2026-12-08: the Settings app exists** (`ryos settings`, Super+S, pinned on the panel; `src/settings_app.zig`,
  `src/settings.zig`). Appearance (7-theme grid, corners G2/G1/Square, corner size, Frost, Glass darkness),
  Panel (bottom/top, live clock), Windows (focus follows mouse), Shortcuts (Hyprland's live binds).
  Choices live in `~/.config/ryos/settings`; `ryos shell` applies them live (Hyprland over IPC, its own glass,
  corners and panel position) and writes `~/.config/ryos/hyprland.lua`, which `hyprland.lua` runs last so a
  reload keeps them. Not done: Default Apps, theme fan-out to GTK/Qt/Ghostty.
- **Done when:** switching themes recolours the shell, Hyprland, and supporting apps cleanly with zero shell restart (explicitly documenting any GTK4/Qt/Electron apps that need a restart).

### Phase 4: real-hardware hardening, native polkit & measurement (`M7` native, `M9`)
- Swap `mate-polkit` for our native `libpolkit-agent-1` agent (tiny C shim on GLib thread).
- RTX 3060 stress tests on KIOXIA: 10× suspend/resume with lock screen, Brave/Discord (Flatpak) screen share + audio, Electron apps on Wayland, test `render:direct_scanout = 2`.
- Measure idle **PSS with `smem`** against KDE on the same open apps, listing the exact process set (compositor, shell, XWayland, portals, PipeWire, keyring) and recording the numbers here.
- **Done when:** KIOXIA runs reliably on the RTX 3060 with lower idle PSS than KDE and matching smoothness.

### Phase 5: make it a distro & KDE-parity polish (`M10`–`M11`)
- One command on a fresh minimal Fedora installs everything (packages, compositor, `ryos`, `greetd`, theme).
- Drives (`udisks2` + LUKS popup), NetworkManager/BlueZ popups, emoji picker, optional `fcitx5`.
- Polish: inline notification reply, window thumbnails on hover, screenshot annotation + screen recording, optional in-shell keyring prompter, custom `greetd` greeter / `bootc` image or ISO later.

---

## Ground rules (from this PC's standing rules)
- **Strict isolation of nested GUI tests:** throwaway `HOME` + `XDG_*` on disk (never `/tmp`), private `XDG_RUNTIME_DIR`, private session bus (`org.freedesktop.secrets` masked), private PipeWire if testing audio, read-only/stubbed system bus, `pam_start_confdir()` without `pam_faillock`, `prlimit --core=1:1`, `ulimit -c 0`. Never touch daily KDE or `/run/user/1000`.
- **Zig workflow:** read the Zig knowledge bank (`README`, cheatsheet, `lessons.md`) before writing Zig; update `lessons.md` after Zig work.
- No builds in `/tmp`. Cap RAM of test runs; one heavy job at a time.
- Measure, don't guess (PSS via `smem`, CPU, frames), and always state what wasn't verified.

## Open decisions & risks
- **Open decisions:** none blocking Phase 0a (all three settled 2026-12-08, see top).
- **buzz (file manager)** gets its own phase after Phase 3 (it reuses the widget kit and theme engine).
- **Risks:**
  - `ignorealpha` jaggedness at anti-aliased G2 squircle edges behind Hyprland blur (checked in Phase 0a).
  - Hyprland IPC / Lua config changes across updates (mitigated by thin version-checked IPC wrapper + compositor adapter).
  - NVIDIA suspend/resume texture corruption & dmabuf screen sharing (tested explicitly in Phase 4).
  - Electron tray re-registration on shell restart and Discord Wayland screen share/PTT (tested in `M3`/`M9`; Vesktop as fallback).
