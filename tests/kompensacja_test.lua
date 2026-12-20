-- Test czystej matematyki koloru (kompensacja.lua) dla WSZYSTKICH palet z palettes.lua.
-- Uruchomienie z katalogu wtyczki:  lua tests/kompensacja_test.lua
-- Bez zależności od KOReadera (gettext podstawiony atrapą).

local dir = (arg and arg[0] or "tests/x.lua"):match("^(.*)/tests/[^/]*$") or "."
package.path = dir .. "/?.lua;" .. package.path
package.preload["gettext"] = function() return function(s) return s end end

local K        = require("kompensacja")
local Palettes = require("palettes")

local failures, checks = 0, 0
local function check(cond, msg)
    checks = checks + 1
    if not cond then
        failures = failures + 1
        print("FAIL: " .. msg)
    end
end
local function near(a, b, tol, msg)
    local ok = true
    for i = 1, 3 do
        if math.abs(a[i] - b[i]) > tol then ok = false end
    end
    check(ok, string.format("%s: {%d,%d,%d} vs {%d,%d,%d} (tol %d)", msg,
        a[1], a[2], a[3], b[1], b[2], b[3], tol))
end

-- Kolory podświetleń KOReadera (BB.HIGHLIGHT_COLORS) + akcenty palet.
local KO_COLORS = {
    red = { 0xFF, 0x33, 0x00 }, orange = { 0xFF, 0x88, 0x00 },
    yellow = { 0xFF, 0xFF, 0x33 }, green = { 0x00, 0xAA, 0x66 },
    olive = { 0x88, 0xFF, 0x77 }, cyan = { 0x00, 0xFF, 0xEE },
    blue = { 0x00, 0x66, 0xFF }, purple = { 0xEE, 0x00, 0xFF },
}
local LF = 0.2   -- domyślny lighten_factor KOReadera

-- Pokrycie: każda paleta z defs jest w order i odwrotnie.
local in_order = {}
for _, n in ipairs(Palettes.order) do in_order[n] = true; check(Palettes.defs[n], "order wskazuje nieistniejącą paletę " .. n) end
for n in pairs(Palettes.defs) do check(in_order[n], "paleta " .. n .. " nie jest w order") end

local function gamut(pal, night)
    -- zakres, który filtr potrafi wyprodukować: obraz 0 i 255 na kanał
    local lo = K.apply_filter(pal, { 0, 0, 0 }, night)
    local hi = K.apply_filter(pal, { 255, 255, 255 }, night)
    local g = { lo = {}, hi = {} }
    for i = 1, 3 do
        g.lo[i] = math.min(lo[i], hi[i]); g.hi[i] = math.max(lo[i], hi[i])
    end
    return g
end

for _, name in ipairs(Palettes.order) do
    local pal = Palettes.defs[name]
    local nights = pal.kind == "invert" and { false, true } or { false }

    -- Palety jasne: bez zmian (brak regresji) — kompensacja tożsamościowa, brak planu.
    if pal.kind ~= "invert" then
        for cn, c in pairs(KO_COLORS) do
            near(K.compensate(pal, c, false), c, 0, name .. " jasna: compensate tożsamościowe " .. cn)
            check(K.highlight_plan(pal, c, LF, false) == nil, name .. ": plan dla jasnej palety musi być nil")
        end
        check(K.highlight_plan(pal, nil, LF, false) == nil, name .. ": plan akcentu dla jasnej palety musi być nil")
        -- filtr jasny: biała strona → page_bg
        near(K.apply_filter(pal, { 255, 255, 255 }, false), pal.page_bg, 1, name .. ": biel → page_bg")
    end

    for _, night in ipairs(nights) do
        local tag = name .. (night and "/noc" or "/dzień")
        local g = gamut(pal, night)

        -- Sanity filtra ciemnego: biała strona → ciemne tło, czarny tekst → page_fg.
        if pal.kind == "invert" then
            local raw_bg   = night and { 0, 0, 0 } or { 255, 255, 255 }
            local raw_ink  = night and { 255, 255, 255 } or { 0, 0, 0 }
            local bg  = K.apply_filter(pal, raw_bg, night)
            local ink = K.apply_filter(pal, raw_ink, night)
            check(K.luminance(bg) < K.luminance(ink), tag .. ": tło ciemniejsze od tekstu")
            local want_ink = pal.page_fg
            if pal.lift and not night then
                want_ink = K.blend_over(pal.page_fg, pal.lift, (pal.lift[4] or 255) / 255)
            end
            near(ink, want_ink, 1, tag .. ": tekst → page_fg (z lift, jeśli jest)")
            if pal.lift and not night then
                check(bg[1] > 0 or bg[2] > 0 or bg[3] > 0, tag .. ": graphite ma podniesioną podłogę")
            end
        end

        local colors = {}
        for cn, c in pairs(KO_COLORS) do colors[cn] = c end
        colors.accent = pal.accent
        colors.szary = { 0x80, 0x80, 0x80 }

        for cn, c in pairs(colors) do
            local cc = K.compensate(pal, c, night)
            if pal.kind ~= "invert" then goto continue end
            -- AC2: kolor po kompensacji i filtrze = zamierzony (w zakresie osiągalnym przez filtr).
            local after = K.apply_filter(pal, cc, night)
            local want = {}
            for i = 1, 3 do want[i] = math.max(g.lo[i], math.min(g.hi[i], c[i])) end
            near(after, want, 2, tag .. " " .. cn .. ": filtr(kompensacja(c)) = c")

            -- Pełne podświetlenie: blend OVER na pikselach strony == blend zamierzonego koloru
            -- na już przefiltrowanej stronie (z tolerancją na zaokrąglenia 8-bitowe).
            for _, p in ipairs({ 0, 40, 128, 215, 255 }) do
                local raw = { p, p, p }
                local drawn = K.blend_over(raw, cc, LF)
                local got = K.apply_filter(pal, drawn, night)
                local exp = K.blend_over(K.apply_filter(pal, raw, night), want, LF)
                near(got, exp, 3, tag .. " " .. cn .. " p=" .. p .. ": blend przed filtrem = blend po filtrze")
            end
            ::continue::
        end

        -- Barwa żółtego/czerwonego/zielonego zgodna z wybraną: kolejność kanałów zachowana
        -- (czerwony: R dominuje, zielony: G dominuje, żółty: R i G ponad B) — nie dopełniający.
        if pal.kind == "invert" then
            local function shown(c)
                -- kolor na ekranie przy pełnym kryciu
                return K.apply_filter(pal, K.compensate(pal, c, night), night)
            end
            local r = shown(KO_COLORS.red)
            check(r[1] > r[2] and r[1] > r[3], tag .. ": czerwony ma dominujące R")
            local gr = shown(KO_COLORS.green)
            check(gr[2] > gr[1] and gr[2] > gr[3], tag .. ": zielony ma dominujące G")
            local y = shown(KO_COLORS.yellow)
            check(y[1] > y[3] and y[2] > y[3], tag .. ": żółty ma R i G ponad B")
        end

        -- TASK-24: akcent w palecie ciemnej ma minimalny kontrast względem tła strony,
        -- a tekst na nim pozostaje czytelny.
        if pal.kind == "invert" then
            local plan = K.highlight_plan(pal, nil, LF, night)
            check(plan ~= nil, tag .. ": brak planu akcentu")
            if plan then
                local raw_bg  = night and { 0, 0, 0 } or { 255, 255, 255 }
                local raw_ink = night and { 255, 255, 255 } or { 0, 0, 0 }
                local page_bg = K.apply_filter(pal, raw_bg, night)
                local hl_bg   = K.apply_filter(pal, K.blend_over(raw_bg, plan.color, plan.alpha), night)
                local hl_ink  = K.apply_filter(pal, K.blend_over(raw_ink, plan.color, plan.alpha), night)
                local c1 = K.contrast(hl_bg, page_bg)
                check(c1 >= K.MIN_HL_CONTRAST,
                    string.format("%s: kontrast podświetlenia %.2f < %.2f", tag, c1, K.MIN_HL_CONTRAST))
                local c2 = K.contrast(hl_ink, hl_bg)
                check(c2 >= K.MIN_TEXT_CONTRAST,
                    string.format("%s: kontrast tekstu na podświetleniu %.2f < %.2f", tag, c2, K.MIN_TEXT_CONTRAST))
                -- barwa akcentu zachowana: ciepły (R >= G >= B), jak akcent palety
                check(hl_bg[1] >= hl_bg[3], tag .. ": podświetlenie akcentem jest ciepłe, nie dopełniające")
            end
        end
    end
end

print(string.format("kompensacja_test: %d sprawdzeń, %d błędów", checks, failures))
os.exit(failures == 0 and 0 or 1)
