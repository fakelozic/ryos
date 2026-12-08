-- ryos: the Hyprland config the ryos session starts with (Hyprland 0.57, Lua).
-- `ryos shell` draws the wallpaper and the panel; Hyprland blurs what is behind the panel.
-- Values follow design/prototype.src.html (Doomsday theme).

hl.monitor({
    output   = "",
    mode     = "preferred",
    position = "auto",
    scale    = 1,
})

local terminal = "ghostty"
local mainMod  = "SUPER"

-- Started once Hyprland is up (its Wayland socket exists). Errors go to the state folder.
-- If it crashes it starts again a second later (a clean exit ends it).
hl.on("hyprland.start", function()
    hl.exec_cmd('mkdir -p "${XDG_STATE_HOME:-$HOME/.local/state}"; until ryos shell 2>>"${XDG_STATE_HOME:-$HOME/.local/state}/ryos-shell.log"; do sleep 1; done')
end)

hl.config({
    general = {
        gaps_in     = 5,
        gaps_out    = 10,
        border_size = 2,
        col = {
            -- Focused: the accent at .75 (prototype .win.focus). Others: the highlight at .08.
            active_border   = "rgba(98bc66bf)",
            inactive_border = "rgba(dcf0c814)",
        },
        layout = "dwindle",
    },

    decoration = {
        -- 14 px corners (prototype --r), G2: rounding_power 2 is a circle, higher is smoother.
        -- 5 is the exponent ryos draws its own G2 corners with (src/draw.zig).
        -- Settings (Super+S) changes these; its choices are applied at the end of this file.
        rounding       = 14,
        rounding_power = 5,
        shadow = {
            enabled      = true,
            range        = 12,
            render_power = 3,
            color        = 0x3d000000,
        },
        blur = {
            enabled = true,
            size    = 10,
            passes  = 3,
            noise   = 0.02,
            vibrancy = 0.45,
        },
    },

    animations = { enabled = true },

    input = {
        kb_layout    = "us",
        follow_mouse = 1,
        repeat_delay = 250,
        repeat_rate  = 35,
    },

    misc = {
        disable_hyprland_logo    = true,
        disable_splash_rendering = true,
        background_color         = 0xff080b07,
        -- If the lock screen dies, `ryos lock` may take over the still-locked session.
        allow_session_lock_restore = true,
    },
})

-- The panel: blurred behind, only where it is drawn (its G2 shape, not its square).
hl.layer_rule({
    name         = "ryos-panel-blur",
    match        = { namespace = "^ryos-panel$" },
    blur         = true,
    ignore_alpha = 0.02,
})

-- The shell's pop-ups (theme name, launcher, tooltips, notifications, menus): the same frost.
hl.layer_rule({
    name         = "ryos-popup-blur",
    match        = { namespace = "^ryos-(osd|launcher|tip|toast|menu)$" },
    blur         = true,
    ignore_alpha = 0.02,
})

-- The Settings window floats at the prototype's size, in the middle.
hl.window_rule({
    name   = "ryos-settings",
    match  = { class = "^io\\.github\\.fakelozic\\.ryos\\.settings$" },
    float  = true,
    size   = "640 560",
    center = true,
})

-- Each bind has a description: Settings > Shortcuts lists them from Hyprland (`hyprctl binds`).
hl.bind(mainMod .. " + Return", hl.dsp.exec_cmd(terminal), { description = "terminal" })
-- The launcher (prototype Alt+Space). Again, or Escape, closes it.
hl.bind(mainMod .. " + Space",  hl.dsp.exec_cmd("ryos launcher"), { description = "launcher" })
-- Settings: theme, corners, frost, glass, panel, focus (the prototype's Settings window).
hl.bind(mainMod .. " + S",      hl.dsp.exec_cmd("ryos settings"), { description = "settings" })
-- Next theme (the prototype's Alt+T). `ryos theme list` shows them all.
hl.bind(mainMod .. " + T",      hl.dsp.exec_cmd("ryos theme next"), { description = "next theme" })
hl.bind(mainMod .. " + L",      hl.dsp.exec_cmd("ryos lock"), { description = "lock screen" })
-- Show the desktop (the panel's right edge), again to bring the windows back.
hl.bind(mainMod .. " + D",      hl.dsp.exec_cmd("ryos show-desktop"), { description = "show desktop" })
hl.bind(mainMod .. " + Q",      hl.dsp.window.close(), { description = "close window" })
hl.bind(mainMod .. " + V",      hl.dsp.window.float({ action = "toggle" }), { description = "float / tile window" })
hl.bind(mainMod .. " + F",      hl.dsp.window.fullscreen(), { description = "full screen" })
hl.bind(mainMod .. " + SHIFT + E", hl.dsp.exec_cmd("hyprctl dispatch 'hl.dsp.exit()'"), { description = "log out" })

-- Six desktops, as the panel shows.
for i = 1, 6 do
    hl.bind(mainMod .. " + " .. i,         hl.dsp.focus({ workspace = i }), { description = "go to desktop" })
    hl.bind(mainMod .. " + SHIFT + " .. i, hl.dsp.window.move({ workspace = i }), { description = "send window" })
end

-- Sound keys: through the shell, so the level shows. They work on the lock screen too.
hl.bind("XF86AudioRaiseVolume", hl.dsp.exec_cmd("ryos volume-up"),   { repeating = true, locked = true, description = "louder" })
hl.bind("XF86AudioLowerVolume", hl.dsp.exec_cmd("ryos volume-down"), { repeating = true, locked = true, description = "quieter" })
hl.bind("XF86AudioMute",        hl.dsp.exec_cmd("ryos mute"),        { locked = true, description = "mute" })

hl.bind(mainMod .. " + mouse:272", hl.dsp.window.drag(),   { mouse = true, description = "move window" })
hl.bind(mainMod .. " + mouse:273", hl.dsp.window.resize(), { mouse = true, description = "resize window" })

-- Last: the Settings app's choices (corners, frost, focus follows mouse) and the theme's
-- colours, which `ryos shell` writes to ~/.config/ryos/hyprland.lua. Run with dofile, not
-- require, so Hyprland doesn't watch it: a slider writes it many times a second.
pcall(dofile, (os.getenv("XDG_CONFIG_HOME") or (os.getenv("HOME") .. "/.config")) .. "/ryos/hyprland.lua")
