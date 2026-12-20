--[[
palettes.lua — reading palettes for kotheme (the design tokens / "CSS variables").

Single source of truth for every colour kotheme applies. No KOReader import: each
colour is a plain {r,g,b} triple (0–255) so this file is trivially inspectable and
testable. main.lua turns them into Blitbuffer colours lazily (Blitbuffer must be
required inside a function, after the FFI is up — same pattern as the highlight
patch).

Design intent (one cohesive warm family, dominant surface + a single sharp amber
accent — deliberately not a timid evenly-distributed palette):

  papier  — warm cream paper, espresso ink. Daytime, low blue light.
  oled    — true black (OLED pixels off → power + deep contrast), warm off-white.
  grafit  — warm graphite, soft off-white. Night, gentler than pure black (less
            halation around glyph edges).

`kind` drives the page filter mechanism in main.lua:
  "multiply" — light themes: multiply the rendered page by page_bg (white→cream,
               ink stays dark). A classic sepia filter, one op, version-proof.
  "invert"   — dark themes: invert the page (white↔black) then multiply by page_fg
               (white text→warm off-white, black bg stays black); `lift` blends a
               translucent floor over pure black for the graphite variant.
]]

local _ = require("gettext")

local Palettes = {}

-- Menu order (also the cycle order of the variant toggle).
Palettes.order = { "papier", "oled", "grafit" }

Palettes.defs = {
    papier = {
        label   = _("Warm paper"),
        kind    = "multiply",
        dark    = false,
        page_bg = { 0xF2, 0xE6, 0xCE },  -- cream page
        page_fg = { 0x3B, 0x32, 0x25 },  -- espresso ink (accent for UI text)
        ui_bg   = { 0xEA, 0xDB, 0xBE },  -- chrome sits a shade deeper than the page
        ui_fg   = { 0x2E, 0x26, 0x19 },
        border  = { 0xC9, 0xB4, 0x8A },
        accent  = { 0xC8, 0x89, 0x2E },  -- amber (highlights, active bits)
        lift    = nil,
    },
    oled = {
        label   = _("OLED black"),
        kind    = "invert",
        dark    = true,
        page_bg = { 0x00, 0x00, 0x00 },  -- true black
        page_fg = { 0xCD, 0xC6, 0xB4 },  -- warm off-white ink
        ui_bg   = { 0x0A, 0x0A, 0x0A },
        ui_fg   = { 0xCD, 0xC6, 0xB4 },
        border  = { 0x2A, 0x26, 0x21 },
        accent  = { 0xB8, 0x86, 0x2F },
        accent_alpha = 0.4,              -- siła podświetlenia akcentem (paleta ciemna)
        lift    = nil,
    },
    grafit = {
        label   = _("Dark graphite"),
        kind    = "invert",
        dark    = true,
        page_bg = { 0x1A, 0x17, 0x12 },  -- warm graphite (via lift over black)
        page_fg = { 0xC4, 0xBB, 0xA6 },
        ui_bg   = { 0x22, 0x1E, 0x18 },
        ui_fg   = { 0xC4, 0xBB, 0xA6 },
        border  = { 0x3A, 0x34, 0x2B },
        accent  = { 0xC8, 0x92, 0x3A },
        accent_alpha = 0.35,           -- graphite: tekst jest tu przygaszony przez lift, więc słabiej
        -- Blend this over pure black (after invert) to lift the floor to graphite.
        -- {r,g,b,alpha} — alpha 0–255.
        lift    = { 0x1A, 0x17, 0x12, 0x66 },
    },
}

function Palettes.get(name)
    return name and Palettes.defs[name] or nil
end

return Palettes
