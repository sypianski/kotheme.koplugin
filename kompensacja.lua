--[[
kompensacja.lua — czysta matematyka koloru kotheme (bez importów KOReadera).

Dlaczego to istnieje: filtr palety (main.lua, ReaderView.paintTo) jest nakładany
na GOTOWY obraz strony, czyli już po narysowaniu podświetleń przez KOReadera.
Dla palety ciemnej (kind = "invert") filtr to: odwrócenie → pomnożenie przez
page_fg → (graphite) podmieszanie `lift`. Podświetlenie narysowane „normalnie"
przeszłoby przez ten sam filtr i wyszłoby w kolorze dopełniającym (żółte jako
niebieskie). Rozwiązanie: rysować podświetlenie kolorem WSTĘPNIE SKOMPENSOWANYM
tak, żeby po filtrze dał kolor zamierzony.

Kluczowa obserwacja: blend OVER (kolor C, alfa a) przechodzi przez filtr, który
jest afiniczny na kanał, jako ten sam blend OVER, tylko w innej przestrzeni
barw. Wystarczy więc przeliczyć sam kolor (compensate), a alfa zostaje.

Dwa stany bufora, w którym rysujemy podświetlenie (parametr `night`):
  night = false — bufor ma jeszcze „papierową" polaryzację (jasne tło, ciemny
                  tekst); filtr dopiero go odwróci.
  night = true  — programowy tryb nocny KOReadera: bufor jest już odwrócony
                  (ciemne tło, jasny tekst); filtr tylko mnoży przez page_fg.

Moduł jest używany przez main.lua i testowany w tests/kompensacja_test.lua
(`lua tests/kompensacja_test.lua`), wszystkie operacje odtwarzają 1:1
arytmetykę blitbuffera KOReadera (DIV_255 z zaokrągleniem).
]]

local K = {}

-- Progi widoczności podświetlenia akcentowego w paletach ciemnych (WCAG).
K.MIN_HL_CONTRAST   = 1.4   -- tło podświetlenia względem tła strony
K.MIN_TEXT_CONTRAST = 3.0   -- tekst na podświetleniu względem jego tła

local floor = math.floor

local function clamp(v, lo, hi)
    if v < lo then return lo end
    if v > hi then return hi end
    return v
end

-- DIV_255 z blitbuffer.c: (((v + 128) >> 8) + (v + 128)) >> 8
local function div255(v)
    local t = v + 128
    return floor((floor(t / 256) + t) / 256)
end

-- Alfa 0..1 → 0..255 tak jak robi to KOReader (`0xFF * lighten_factor`, obcięcie).
function K.alpha8(a)
    return clamp(floor(255 * a), 0, 255)
end

----------------------------------------------------------------------
-- Operacje na pikselu (model blitbuffera)
----------------------------------------------------------------------

-- Pojedyncza operacja filtra → nowy piksel {r,g,b}.
local function apply_op(op, px)
    local out = {}
    if op.op == "invert" then
        for i = 1, 3 do out[i] = 255 - px[i] end
    elseif op.op == "multiply" then
        for i = 1, 3 do out[i] = div255(px[i] * op.color[i]) end
    elseif op.op == "blend" then
        local a = op.alpha or 255
        for i = 1, 3 do
            out[i] = div255(a * op.color[i] + (255 - a) * px[i])
        end
    else
        error("kompensacja: nieznana operacja " .. tostring(op.op))
    end
    return out
end

--- Blend OVER koloru `c` z alfą 0..1 na piksel `px` (model rysowania podświetlenia).
function K.blend_over(px, c, alpha)
    return apply_op({ op = "blend", color = c, alpha = K.alpha8(alpha) }, px)
end

--- Lista operacji filtra palety (to samo wykonuje main.lua na buforze).
-- @param pal   definicja palety (palettes.lua)
-- @param night true gdy bufor jest już odwrócony przez tryb nocny KOReadera
function K.filter_ops(pal, night)
    if pal.kind == "multiply" then
        return { { op = "multiply", color = pal.page_bg } }
    end
    local ops = {}
    if not night then ops[#ops + 1] = { op = "invert" } end
    ops[#ops + 1] = { op = "multiply", color = pal.page_fg }
    if pal.lift and not night then
        ops[#ops + 1] = { op = "blend", color = pal.lift, alpha = pal.lift[4] or 255 }
    end
    return ops
end

--- Wynik filtra palety dla piksela `px` (model do testów).
function K.apply_filter(pal, px, night)
    local out = { px[1], px[2], px[3] }
    for _, op in ipairs(K.filter_ops(pal, night)) do
        out = apply_op(op, out)
    end
    return out
end

----------------------------------------------------------------------
-- Kompensacja koloru
----------------------------------------------------------------------

--- Kolor do narysowania PRZED filtrem, tak by po filtrze wyszedł `c`.
-- Dla palet jasnych (multiply) zwraca `c` bez zmian — tam filtr nie odwraca
-- kolorów, a zachowanie ma pozostać jak dotąd. Wartości spoza zakresu, który
-- filtr potrafi dać (np. żółć jaśniejsza niż page_fg), są obcinane do 0..255.
-- @return {r,g,b} liczby całkowite 0..255
function K.compensate(pal, c, night)
    if pal.kind ~= "invert" then
        return { c[1], c[2], c[3] }
    end
    local al = 0
    if pal.lift and not night then al = (pal.lift[4] or 255) / 255 end
    local out = {}
    for i = 1, 3 do
        local fg = math.max(pal.page_fg[i], 1)
        local target = c[i]
        if al > 0 then
            -- filtr kończy się blendem lift (alfa al): F = (1-al)*S + al*L
            target = (c[i] - al * pal.lift[i]) / (1 - al)
        end
        local v
        if night then
            v = target * 255 / fg
        else
            v = 255 - target * 255 / fg
        end
        out[i] = clamp(floor(v + 0.5), 0, 255)
    end
    return out
end

--- Czy podświetlenia w tej palecie wymagają kompensacji (paleta ciemna).
function K.needs_compensation(pal)
    return pal ~= nil and pal.kind == "invert"
end

--- Plan rysowania podświetlenia typu „lighten" w palecie ciemnej.
-- Zwraca nil dla palet jasnych i braku palety — wtedy main.lua zostaje przy
-- dotychczasowym rysowaniu (multiply akcentem / kolorem), bez regresji.
-- @param color {r,g,b} wybrany kolor podświetlenia albo nil (akcent palety)
-- @param lf    lighten_factor KOReadera (alfa dla podświetleń kolorowych)
-- @return { color = {r,g,b}, alpha = 0..1 } — blend OVER w buforze przed filtrem
function K.highlight_plan(pal, color, lf, night)
    if not K.needs_compensation(pal) then return nil end
    if color then
        return { color = K.compensate(pal, color, night), alpha = lf }
    end
    return {
        color = K.compensate(pal, pal.accent, night),
        alpha = pal.accent_alpha or 0.4,
    }
end

----------------------------------------------------------------------
-- Kontrast (WCAG) — do testów progu widoczności
----------------------------------------------------------------------

local function lin(v)
    v = v / 255
    if v <= 0.03928 then return v / 12.92 end
    return ((v + 0.055) / 1.055) ^ 2.4
end

function K.luminance(px)
    return 0.2126 * lin(px[1]) + 0.7152 * lin(px[2]) + 0.0722 * lin(px[3])
end

function K.contrast(a, b)
    local la, lb = K.luminance(a), K.luminance(b)
    if la < lb then la, lb = lb, la end
    return (la + 0.05) / (lb + 0.05)
end

return K
