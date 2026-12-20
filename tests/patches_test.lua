-- Test łatek main.lua na atrapach klas KOReadera.
-- Uruchomienie z katalogu wtyczki:  lua tests/patches_test.lua
-- Sprawdza: idempotencję łatek przy ponownym załadowaniu modułu, wspólny stan,
-- log błędów raz na sesję, skalowanie wymiarów oraz rysowanie podświetleń
-- (paleta jasna bez zmian, ciemna — kolor skompensowany).

local dir = (arg and arg[0] or "tests/x.lua"):match("^(.*)/tests/[^/]*$") or "."
package.path = dir .. "/?.lua;" .. package.path

local failures, checks = 0, 0
local function check(cond, msg)
    checks = checks + 1
    if not cond then failures = failures + 1; print("FAIL: " .. msg) end
end

----------------------------------------------------------------------
-- Atrapy KOReadera
----------------------------------------------------------------------
local SCALE = 1
local warns = {}
local night = false

G_reader_settings = {
    isTrue = function(_, k) return k == "night_mode" and night end,
    readSetting = function() return nil end,
}

local function stub(name, mod) package.preload[name] = function() return mod end end

stub("gettext", function(s) return s end)
stub("datastorage", { getSettingsDir = function() return "/tmp" end })
stub("device", { screen = { scaleBySize = function(_, n) return n * SCALE end } })
stub("ui/font", { getFace = function() return {} end })
stub("logger", { warn = function(...) warns[#warns + 1] = { ... } end, info = function() end })
stub("ui/size", { radius = { window = 7, default = 2 }, border = { thin = 1, default = 2 } })
stub("ui/uimanager", { setDirty = function() end })
stub("luasettings", { open = function()
    local st = {}
    return {
        nilOrTrue = function(_, k) return st[k] == nil or st[k] end,
        readSetting = function(_, k) return st[k] end,
        saveSetting = function(_, k, v) st[k] = v end,
        flush = function() end,
    }
end })
stub("ui/widget/container/widgetcontainer", {
    extend = function(self, t) t = t or {}; t.__index = t; return setmetatable(t, { __index = self }) end,
})

local function color(r, g, b, a)
    local c = { r = r, g = g, b = b, alpha = a or 255 }
    function c:invert() return color(255 - r, 255 - g, 255 - b, c.alpha) end
    return c
end
stub("ffi/blitbuffer", {
    ColorRGB24 = function(r, g, b) return color(r, g, b) end,
    ColorRGB32 = function(r, g, b, a) return color(r, g, b, a) end,
})

local ReaderView = {}
local orig_calls = { paint = 0, hl = {} }
function ReaderView:paintTo() orig_calls.paint = orig_calls.paint + 1 end
function ReaderView:drawHighlightRect(_, _, _, _, drawer, c) orig_calls.hl[#orig_calls.hl + 1] = { drawer = drawer, color = c } end
stub("apps/reader/modules/readerview", ReaderView)

local widget_inits = { notification = 0, infomessage = 0, button = 0 }
local Notification = { init = function() widget_inits.notification = widget_inits.notification + 1 end }
local InfoMessage  = { init = function() widget_inits.infomessage = widget_inits.infomessage + 1 end }
local Button       = { init = function() widget_inits.button = widget_inits.button + 1 end }
stub("ui/widget/notification", Notification)
stub("ui/widget/infomessage", InfoMessage)
stub("ui/widget/button", Button)

local function new_bb(opts)
    opts = opts or {}
    local bb = { log = {}, inverse = opts.inverse or 0 }
    function bb:getInverse() return self.inverse end
    function bb:invertRect() self.log[#self.log + 1] = { "invert" } end
    function bb:multiplyRectRGB(x, y, w, h, c)
        if opts.fail_multiply then error("boom multiply") end
        self.log[#self.log + 1] = { "multiply", x = x, w = w, c = c }
    end
    function bb:blendRectRGB32(x, y, w, h, c) self.log[#self.log + 1] = { "blend", x = x, w = w, c = c } end
    function bb:darkenRect(x, y, w, h) self.log[#self.log + 1] = { "darken", x = x, w = w } end
    return bb
end

local function load_plugin()
    local KoTheme = dofile(dir .. "/main.lua")
    local obj = setmetatable({ ui = {} }, { __index = KoTheme })
    obj:init()
    return obj
end

local function view()
    return setmetatable({ dimen = { x = 0, y = 0, w = 100, h = 100 }, highlight = { lighten_factor = 0.2 } },
        { __index = ReaderView })
end

----------------------------------------------------------------------
-- TASK-25 AC1: dwukrotne załadowanie modułu nie nakłada łatek podwójnie
----------------------------------------------------------------------
local p1 = load_plugin()
local paint_after_first = ReaderView.paintTo
local hl_after_first = ReaderView.drawHighlightRect
local notif_after_first = Notification.init
local p2 = load_plugin()   -- „przeładowanie wtyczki": nowy chunk, ten sam proces
check(ReaderView.paintTo == paint_after_first, "paintTo nie jest opakowywane drugi raz")
check(ReaderView.drawHighlightRect == hl_after_first, "drawHighlightRect nie jest opakowywane drugi raz")
check(Notification.init == notif_after_first, "Notification.init nie jest opakowywane drugi raz")
check(ReaderView._kotheme_orig_paintTo ~= nil and ReaderView._kotheme_orig_paintTo ~= ReaderView.paintTo,
    "oryginał paintTo zachowany na klasie")

-- Paleta ustawiona przez NOWY egzemplarz działa w starej łatce (wspólny stan).
p2:_set_variant("oled")
local bb = new_bb()
ReaderView.paintTo(view(), bb, 0, 0)
local ops = {}
for _, e in ipairs(bb.log) do ops[#ops + 1] = e[1] end
check(table.concat(ops, ",") == "invert,multiply", "filtr ciemny wykonany raz: invert,multiply (jest: " .. table.concat(ops, ",") .. ")")
check(orig_calls.paint == 1, "oryginalny paintTo wywołany raz")

local sc = 0
SCALE = 1
-- Notification: jedna warstwa łatki = 2 wywołania scaleBySize na wywołanie init
local calls = 0
local dev = require("device")
local orig_scale = dev.screen.scaleBySize
dev.screen.scaleBySize = function(s, n) calls = calls + 1; return orig_scale(s, n) end
Notification.init({ frame = {} })
check(calls == 2, "Notification.init: jedna warstwa łatki (scaleBySize wołane " .. calls .. "x)")
check(widget_inits.notification == 1, "oryginalny Notification.init wywołany raz")
dev.screen.scaleBySize = orig_scale

----------------------------------------------------------------------
-- TASK-25 AC2: błąd w rysowaniu palety = jeden wpis w logu na sesję
----------------------------------------------------------------------
p2:_set_variant("papier")   -- multiply → multiplyRectRGB
warns = {}
for _ = 1, 5 do ReaderView.paintTo(view(), new_bb({ fail_multiply = true }), 0, 0) end
check(#warns == 1, "błąd filtra zalogowany raz na sesję (wpisów: " .. #warns .. ")")
check(tostring(warns[1] and warns[1][1]):find("page filter", 1, true) ~= nil, "wpis wskazuje, co zawiodło")

----------------------------------------------------------------------
-- TASK-25 AC3: wymiary skalują się z gęstością ekranu
----------------------------------------------------------------------
local function min_left(scale)
    SCALE = scale
    local b = new_bb()
    ReaderView.drawHighlightRect(view(), b, 0, 0, { x = 100, y = 10, w = 60, h = 40 }, "lighten", nil, nil)
    local lo, hi = math.huge, -math.huge
    for _, e in ipairs(b.log) do
        lo = math.min(lo, e.x); hi = math.max(hi, e.x + e.w)
    end
    return lo, hi
end
local lo1, hi1 = min_left(1)
local lo2, hi2 = min_left(2)
check((hi2 - lo2) > (hi1 - lo1) and (100 - lo2) >= 2 * (100 - lo1) - 1,
    string.format("dopełnienie i wygięcie rosną z gęstością (%d..%d vs %d..%d)", lo1, hi1, lo2, hi2))
SCALE = 1

----------------------------------------------------------------------
-- Rysowanie podświetleń
----------------------------------------------------------------------
local K = require("kompensacja")
local P = require("palettes")

-- Paleta jasna: akcent mnożony jak dotąd (bez regresji).
p2:_set_variant("papier")
local b = new_bb()
ReaderView.drawHighlightRect(view(), b, 0, 0, { x = 0, y = 0, w = 50, h = 20 }, "lighten", nil, nil)
local all_mul = #b.log > 0
for _, e in ipairs(b.log) do
    all_mul = all_mul and e[1] == "multiply" and e.c.r == P.defs.papier.accent[1]
end
check(all_mul, "paleta jasna: akcent nadal rysowany przez multiply")

-- Paleta ciemna, bez trybu nocnego: żółte podświetlenie = blend skompensowanym kolorem.
for _, name in ipairs({ "oled", "grafit" }) do
    p2:_set_variant(name)
    night = false
    b = new_bb()
    local yellow = color(0xFF, 0xFF, 0x33)
    ReaderView.drawHighlightRect(view(), b, 0, 0, { x = 0, y = 0, w = 50, h = 20 }, "lighten", yellow, nil)
    local want = K.compensate(P.defs[name], { 0xFF, 0xFF, 0x33 }, false)
    local ok_rows = #b.log > 0
    for _, e in ipairs(b.log) do
        ok_rows = ok_rows and e[1] == "blend" and e.c.r == want[1] and e.c.g == want[2]
            and e.c.b == want[3] and e.c.alpha == K.alpha8(0.2)
    end
    check(ok_rows, name .. ": żółte podświetlenie rysowane skompensowanym blendem")

    -- Akcent w trybie nocnym (programowym: bufor odwrócony) — widoczny blend, nie multiply.
    night = true
    b = new_bb({ inverse = 1 })
    ReaderView.drawHighlightRect(view(), b, 0, 0, { x = 0, y = 0, w = 50, h = 20 }, "lighten", nil, nil)
    local blend_rows = #b.log > 0
    for _, e in ipairs(b.log) do blend_rows = blend_rows and e[1] == "blend" end
    check(blend_rows, name .. "/noc: akcent rysowany blendem (nie multiply na czarnym tle)")
    night = false
end

-- Podkreślenie kolorem w palecie ciemnej: do KOReadera idzie kolor skompensowany.
p2:_set_variant("oled")
orig_calls.hl = {}
ReaderView.drawHighlightRect(view(), new_bb(), 0, 0, { x = 0, y = 0, w = 50, h = 20 }, "underscore", color(0xFF, 0x33, 0x00), nil)
local want = K.compensate(P.defs.oled, { 0xFF, 0x33, 0x00 }, false)
local got = orig_calls.hl[#orig_calls.hl]
check(got and got.color.r == want[1] and got.color.g == want[2] and got.color.b == want[3],
    "underscore w palecie ciemnej dostaje kolor skompensowany")

p2:_set_variant(nil)
print(string.format("patches_test: %d sprawdzeń, %d błędów", checks, failures))
os.exit(failures == 0 and 0 or 1)
