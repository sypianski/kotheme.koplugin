--[[
KoTheme — cosmetic patches for KOReader's built-in widgets + reading palettes.

Two independent layers:

1. Widget geometry (the original KoTheme): rounded notifications, more padding,
   thinner borders, subtle button rounding, pillow-shaped highlight rects.
   Toggle: More tools → KoTheme → "Widget style". Setting key `enabled`.

2. Reading palettes (LCD/OLED-friendly colour): a warm page filter + accent
   highlights + (light palettes) chrome tinting, driven by palettes.lua.
   Pick: More tools → KoTheme → "Reading colour". Setting key `variant`.

   Palette mechanisms (see palettes.lua):
     multiply  light — multiply the page by the cream bg (white→cream, ink dark).
     invert    dark  — invert page (white↔black) then warm the ink; grafit lifts
                       the black floor. If KOReader night mode is already ON we
                       skip our invert (it already inverted) and only warm-tint,
                       so page + UI stay consistent with no double-invert.

   Dark chrome (menus/popups) is intentionally left to KOReader's own night mode
   — recolouring every grayscale widget's text is not something a plugin can do
   safely, but night mode already does it correctly. Light palettes tint the
   chrome frames directly (dark ink on cream stays readable).

NOTE: the page filter runs every ReaderView paint — cheap on LCD/OLED, wasteful
on e-ink. It is opt-in per variant, off by default.
]]

local DataStorage     = require("datastorage")
local Device          = require("device")
local Font            = require("ui/font")
local LuaSettings     = require("luasettings")
local logger          = require("logger")
local Size            = require("ui/size")
local UIManager       = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local Palettes        = require("palettes")
local Kompensacja     = require("kompensacja")
local _               = require("gettext")
local Screen          = Device.screen

local KoTheme = WidgetContainer:extend{
    name        = "kotheme",
    is_doc_only = false,
}

-- Stan współdzielony przez wszystkie egzemplarze modułu w procesie. Łatki wiszą na
-- klasach KOReadera i przeżywają przeładowanie wtyczki; gdyby stan był w zmiennych
-- modułu, stara łatka czytałaby martwą kopię (menu nowego egzemplarza nic by nie
-- zmieniało), a ponowne nałożenie łatki dawałoby podwójny filtr.
local S = package.loaded["kotheme_state"]
if not S then
    S = {
        enabled = true,     -- widget geometry layer
        variant = nil,      -- active reading palette name, or nil = off
        warned  = {},       -- klucze błędów już zalogowanych w tej sesji
    }
    package.loaded["kotheme_state"] = S
end

local _patch_highlight_rect  -- hoisted forward decls
local _patch_readerview_filter
local _patch_notification
local _patch_infomessage
local _patch_button

-- Jeden wpis w logu na klucz i sesję — błąd w ścieżce rysowania nie może być
-- cichy (zepsuta paleta, zmiana API bufora), ale też nie zaleje logu przy każdym repaint.
local function warn_once(key, err)
    if S.warned[key] then return end
    S.warned[key] = true
    logger.warn("KoTheme: " .. key .. " failed (further errors suppressed):", err)
end

-- Nakłada łatkę na metodę klasy najwyżej raz (znacznik na klasie, nie w module)
-- i zachowuje oryginał w Class._kotheme_orig_<metoda>. `make(orig)` zwraca wrapper.
local function install(Class, method, make)
    local marker = "_kotheme_patched_" .. method
    if rawget(Class, marker) then return false end
    local orig = Class[method]
    rawset(Class, "_kotheme_orig_" .. method, orig)
    Class[method] = make(orig)
    rawset(Class, marker, true)
    return true
end

local function is_night()
    return (G_reader_settings and G_reader_settings:isTrue("night_mode")) or false
end

----------------------------------------------------------------------
-- Colour helpers — build Blitbuffer colours from palettes.lua {r,g,b}.
-- Blitbuffer must be required lazily (after the FFI is up).
----------------------------------------------------------------------

local function col24(t)
    local Blitbuffer = require("ffi/blitbuffer")
    return Blitbuffer.ColorRGB24(t[1], t[2], t[3])
end

local function col32(t)
    local Blitbuffer = require("ffi/blitbuffer")
    return Blitbuffer.ColorRGB32(t[1], t[2], t[3], t[4] or 0xFF)
end

local function active_pal()
    return S.variant and Palettes.get(S.variant) or nil
end

function KoTheme:init()
    self.settings = LuaSettings:open(DataStorage:getSettingsDir() .. "/kotheme.lua")
    S.enabled = self.settings:nilOrTrue("enabled")
    S.variant = self.settings:readSetting("variant")   -- nil = off
    if S.variant and not Palettes.get(S.variant) then S.variant = nil end

    -- Każda łatka jest idempotentna (znacznik na klasie), więc wołamy je bez flag.
    _patch_notification()
    _patch_infomessage()
    _patch_button()
    _patch_highlight_rect()   -- installed once; wrapper honours S.enabled at call time
    _patch_readerview_filter()

    if self.ui and self.ui.menu then
        self.ui.menu:registerToMainMenu(self)
    end
end

----------------------------------------------------------------------
-- Menu
----------------------------------------------------------------------

function KoTheme:_variant_menu()
    local items = {
        {
            text = _("Off (default grayscale)"),
            radio = true,
            checked_func = function() return S.variant == nil end,
            callback = function() self:_set_variant(nil) end,
        },
    }
    for _, name in ipairs(Palettes.order) do
        local def = Palettes.get(name)
        table.insert(items, {
            text = def.label .. (def.dark and _("  (dark — pair with Night mode)") or ""),
            radio = true,
            checked_func = function() return S.variant == name end,
            callback = function() self:_set_variant(name) end,
        })
    end
    return items
end

function KoTheme:_set_variant(name)
    S.variant = name
    self.settings:saveSetting("variant", name)
    self.settings:flush()
    UIManager:setDirty("all", "full")   -- repaint everything with the new filter
end

function KoTheme:addToMainMenu(menu_items)
    menu_items.kotheme = {
        text = _("KoTheme"),
        sorting_hint = "more_tools",
        sub_item_table = {
            {
                text_func = function()
                    return S.enabled and _("Widget style: enabled")
                                     or  _("Widget style: disabled")
                end,
                keep_menu_open = true,
                callback = function()
                    S.enabled = not S.enabled
                    self.settings:saveSetting("enabled", S.enabled)
                    self.settings:flush()
                    -- Wrapper already honours S.enabled at call time, so the
                    -- next repaint reverts to (or restores) styled highlights
                    -- with no restart. Force a repaint so it shows immediately.
                    UIManager:setDirty("all", "ui")
                end,
            },
            {
                text_func = function()
                    local pal = active_pal()
                    return pal and (_("Reading colour: ") .. pal.label)
                               or  _("Reading colour: off")
                end,
                sub_item_table_func = function() return self:_variant_menu() end,
            },
        },
    }
end

function KoTheme:onFlushSettings()
    if self.settings then self.settings:flush() end
end

----------------------------------------------------------------------
-- Reading-page colour filter (all variants) — patch ReaderView.paintTo
--
-- Filtr leci po narysowaniu całej strony (razem z podświetleniami), dlatego
-- podświetlenia w paletach ciemnych rysujemy kolorem skompensowanym
-- (kompensacja.lua) — patrz drawHighlightRect niżej.
----------------------------------------------------------------------

-- Wykonuje na buforze listę operacji z Kompensacja.filter_ops (ta sama, którą
-- testuje tests/kompensacja_test.lua).
local function run_filter(bb, pal, night, px, py, pw, ph)
    for _, op in ipairs(Kompensacja.filter_ops(pal, night)) do
        if op.op == "invert" then
            bb:invertRect(px, py, pw, ph)
        elseif op.op == "multiply" then
            bb:multiplyRectRGB(px, py, pw, ph, col24(op.color))
        elseif op.op == "blend" then
            bb:blendRectRGB32(px, py, pw, ph, col32(op.color))
        end
    end
end

_patch_readerview_filter = function()
    local ok, ReaderView = pcall(require, "apps/reader/modules/readerview")
    if not ok or not ReaderView then return end

    install(ReaderView, "paintTo", function(_orig)
        return function(self, bb, x, y)
            _orig(self, bb, x, y)
            local pal = active_pal()
            if not pal then return end
            local dimen = self.dimen
            if not dimen then return end
            local fok, ferr = pcall(function()
                -- Dark: KOReader night mode has already inverted the buffer → we only
                -- warm the ink (filter_ops knows). Light: multiply by page_bg.
                run_filter(bb, pal, is_night(), dimen.x, dimen.y, dimen.w, dimen.h)
            end)
            if not fok then warn_once("page filter", ferr) end
        end
    end)
end

----------------------------------------------------------------------
-- Highlight rect — pillow shape (geometry) + palette accent (colour)
----------------------------------------------------------------------

_patch_highlight_rect = function()
    local ok, ReaderView = pcall(require, "apps/reader/modules/readerview")
    if not ok or not ReaderView then return end
    local Blitbuffer = require("ffi/blitbuffer")

    -- Apply row_fn to each row of a pillow-shaped rect (rounded corners + outward bow).
    -- Wymiary w pikselach ekranu (scaleBySize liczone przy rysowaniu); bez stylu
    -- widgetów (radius = bow = 0) wychodzi zwykły prostokąt.
    local function draw_rounded_rows(bb, x, y, w, h, radius, bow_px, row_fn)
        local r = math.min(radius, math.floor(w / 2), math.floor(h / 2))
        for i = 0, h - 1 do
            local ed = math.min(i, h - 1 - i)
            local clip = 0
            if ed < r then
                local dy = r - ed
                clip = r - math.floor(math.sqrt(r * r - dy * dy))
            end
            local bow = 0
            if h > 1 and bow_px > 0 then
                local t = 2 * i / (h - 1) - 1
                bow = math.floor(bow_px * math.sqrt(math.max(0, 1 - t * t)) + 0.5)
            end
            local lx = x + clip - bow
            local rw = w - 2 * clip + 2 * bow
            if rw > 0 then
                row_fn(lx, y + i, rw)
            end
        end
    end

    install(ReaderView, "drawHighlightRect", function(_orig)
        return function(self, bb, _x, _y, rect, drawer, color, draw_note_mark)
            local pal = active_pal()
            local night = is_night()
            -- Paleta ciemna: filtr odwróci to, co narysujemy → kolory wstępnie
            -- skompensowane. Model obowiązuje, gdy bufor jest jeszcze „papierowy"
            -- (brak trybu nocnego) albo odwrócony programowo (night + inverse).
            local comp = Kompensacja.needs_compensation(pal)
                and (not night or bb:getInverse() == 1)
            local has_rgb = color ~= nil and color.r ~= nil
            local geometry = S.enabled

            if not geometry and not comp then
                -- Widget-style layer off, brak kompensacji → stock highlights.
                return _orig(self, bb, _x, _y, rect, drawer, color, draw_note_mark)
            end

            -- Kolor przekazywany do rysowania KOReadera (podkreślenie, przekreślenie,
            -- znacznik notatki): pełne krycie, więc wystarczy skompensować kolor.
            local eff_color = color
            if comp and not night and has_rgb then
                local cc = Kompensacja.compensate(pal, { color.r, color.g, color.b }, false)
                eff_color = Blitbuffer.ColorRGB32(cc[1], cc[2], cc[3], 0xFF)
            end

            if drawer == "lighten" or drawer == "invert" then
                local x, y, w, h = rect.x, rect.y, rect.w, rect.h
                local pct = G_reader_settings:readSetting("highlight_height_pct")
                if pct ~= nil then
                    h = math.floor(h * pct / 100)
                    y = y + math.ceil((rect.h - h) / 2)
                end
                local radius, bow_px, pad = 0, 0, 0
                if geometry then
                    radius = Screen:scaleBySize(8)
                    bow_px = Screen:scaleBySize(3)
                    pad    = Screen:scaleBySize(2)  -- horizontal breathing room on each side
                end
                local dok, derr = pcall(function()
                    local px, pw = x - pad, w + 2 * pad
                    if drawer == "lighten" then
                        local lf = self.highlight.lighten_factor
                        local plan = comp and Kompensacja.highlight_plan(
                            pal, has_rgb and { color.r, color.g, color.b } or nil, lf, night)
                        if plan and (has_rgb or not color) then
                            -- Paleta ciemna: blend OVER skompensowanym kolorem; akcent
                            -- palety (bez koloru) ma własną alfę, żeby miał kontrast.
                            local c = Blitbuffer.ColorRGB32(plan.color[1], plan.color[2], plan.color[3],
                                                            Kompensacja.alpha8(plan.alpha))
                            if bb:getInverse() == 1 then c = c:invert() end
                            draw_rounded_rows(bb, px, y, pw, h, radius, bow_px, function(lx, ry, rw)
                                bb:blendRectRGB32(lx, ry, rw, 1, c)
                            end)
                        elseif pal and not color then
                            -- Light palette: cohesive accent tint instead of the flat grey darken.
                            local acc = col24(pal.accent)
                            draw_rounded_rows(bb, px, y, pw, h, radius, bow_px, function(lx, ry, rw)
                                bb:multiplyRectRGB(lx, ry, rw, 1, acc)
                            end)
                        elseif not color then
                            draw_rounded_rows(bb, px, y, pw, h, radius, bow_px, function(lx, ry, rw)
                                bb:darkenRect(lx, ry, rw, 1, lf)
                            end)
                        elseif bb:getInverse() == 1 then
                            local c = Blitbuffer.ColorRGB32(color.r, color.g, color.b,
                                                            math.floor(0xFF * lf)):invert()
                            draw_rounded_rows(bb, px, y, pw, h, radius, bow_px, function(lx, ry, rw)
                                bb:blendRectRGB32(lx, ry, rw, 1, c)
                            end)
                        else
                            draw_rounded_rows(bb, px, y, pw, h, radius, bow_px, function(lx, ry, rw)
                                bb:multiplyRectRGB(lx, ry, rw, 1, color)
                            end)
                        end
                    else  -- "invert"
                        draw_rounded_rows(bb, px, y, pw, h, radius, bow_px, function(lx, ry, rw)
                            bb:invertRect(lx, ry, rw, 1)
                        end)
                    end
                end)
                if dok then
                    -- note-mark only (drawer=nil skips rect drawing in _orig)
                    _orig(self, bb, _x, _y, rect, nil, eff_color, draw_note_mark)
                else
                    -- fallback: let _orig draw normally if our code errored
                    warn_once("highlight rect", derr)
                    _orig(self, bb, _x, _y, rect, drawer, color, draw_note_mark)
                end
            else
                _orig(self, bb, _x, _y, rect, drawer, eff_color, draw_note_mark)
            end
        end
    end)
end

function KoTheme:onReaderReady()
    _patch_highlight_rect()   -- install-once; wrapper honours S.enabled at call time
    _patch_readerview_filter()
end

----------------------------------------------------------------------
-- Chrome tinting for light palettes — dark ink on cream stays readable.
-- (Dark palettes: chrome is left to KOReader night mode; see file header.)
----------------------------------------------------------------------

local function tint_frame(frame)
    local pal = active_pal()
    if not (frame and pal) or pal.dark then return end
    local ok, err = pcall(function()
        frame.background = col24(pal.ui_bg)
        frame.color      = col24(pal.border)
    end)
    if not ok then warn_once("chrome tint", err) end
end

----------------------------------------------------------------------
-- Notification — rounded corners, more padding, readable font
----------------------------------------------------------------------

_patch_notification = function()
    local ok, err = pcall(function()
        local Notification = require("ui/widget/notification")
        install(Notification, "init", function(_orig)
            return function(self)
                if S.enabled then
                    self.padding = Screen:scaleBySize(8)
                    self.margin  = Screen:scaleBySize(6)
                    self.face    = Font:getFace("smallinfofont")
                end
                _orig(self)
                if S.enabled and self.frame then
                    self.frame.radius     = Size.radius.window
                    self.frame.bordersize = Size.border.thin
                end
                if self.frame then tint_frame(self.frame) end
            end
        end)
    end)
    if not ok then
        logger.warn("KoTheme: Notification patch skipped:", err)
    end
end

----------------------------------------------------------------------
-- InfoMessage — more breathing room, thinner border
----------------------------------------------------------------------

_patch_infomessage = function()
    local ok, err = pcall(function()
        local InfoMessage = require("ui/widget/infomessage")
        install(InfoMessage, "init", function(_orig)
            return function(self)
                _orig(self)
                -- movable[1] is the outer FrameContainer
                local frame = self.movable and self.movable[1]
                if S.enabled and frame then
                    frame.padding    = Screen:scaleBySize(10)
                    frame.bordersize = Size.border.thin
                end
                if frame then tint_frame(frame) end
            end
        end)
    end)
    if not ok then
        logger.warn("KoTheme: InfoMessage patch skipped:", err)
    end
end

----------------------------------------------------------------------
-- Button — more padding, thinner border, subtle rounding
--
-- Uses Size.radius.default (2) instead of .button (7) so that the
-- highlight feedback code (which checks radius == Size.radius.button)
-- falls through to the safe invert path.
----------------------------------------------------------------------

_patch_button = function()
    local ok, err = pcall(function()
        local Button = require("ui/widget/button")
        install(Button, "init", function(_orig)
            return function(self)
                if S.enabled then
                    if not rawget(self, "padding") then
                        self.padding = Screen:scaleBySize(4)
                    end
                    if not rawget(self, "bordersize") then
                        self.bordersize = Size.border.default
                    end
                end
                _orig(self)
                if S.enabled and self.frame and not self.frame.radius then
                    self.frame.radius = Size.radius.default
                end
                if self.frame then tint_frame(self.frame) end
            end
        end)
    end)
    if not ok then
        logger.warn("KoTheme: Button patch skipped:", err)
    end
end

return KoTheme
