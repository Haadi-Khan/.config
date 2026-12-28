------------------
---- MONITORS ----
------------------

-- See https://wiki.hypr.land/Configuring/Basics/Monitors/
-- Laptop panel
hl.monitor({
    output   = "eDP-1",
    mode     = "preferred",
    position = "auto",
    scale    = "1.67",
    -- scale    = "2",
})

-- Anything else plugged in: let Hyprland pick a sensible scale
hl.monitor({
    output   = "",
    mode     = "preferred",
    position = "auto",
    scale    = "auto",
})

-- Don't auto-switch to HDR for fullscreen apps: on this Intel eDP panel the
-- switch blacks out the screen (e.g. fullscreen Claude Desktop) and breaks
-- backlight control.
hl.config({
    render = {
        cm_auto_hdr = 0,
    },
})
