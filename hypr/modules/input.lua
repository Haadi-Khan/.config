---------------
---- INPUT ----
---------------

hl.config({
    input = {
        kb_layout  = "us",
        kb_variant = "",
        kb_model   = "",
        kb_options = "",
        kb_rules   = "",
        kb_file    = os.getenv("HOME") .. "/.config/xkb/us-dashes.xkb", -- us + F23/F24 = en/em dash (used by keyd Alt+-)

        follow_mouse = 2, -- pointer focus follows mouse (scroll/hover), keyboard focus only changes on click

        sensitivity = 0, -- -1.0 - 1.0, 0 means no modification.

        touchpad = {
            natural_scroll = true,
            scroll_factor  = 0.25,
            clickfinger_behavior = true, -- 2-finger click = right click, 3-finger = middle
        },
    },
})

hl.gesture({
    fingers = 3,
    direction = "horizontal",
    action = "workspace"
})

