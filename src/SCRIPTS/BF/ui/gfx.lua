-- Colour screen scaling wrapper for the touch UI.
-- Logical canvas is at least 480x320 across all colour screen resolutions.
local raw, floor = lcd, math.floor
local PW, PH = LCD_W or 480, LCD_H or 320
local s = 1
if PW >= 320 then
    s = math.min(PW / 480, PH / 320)
end

local G = {
    W = floor(PW / s + 0.5),
    H = floor(PH / s + 0.5),
    S = s,
    lang = "en",
    RGB = raw and raw.RGB,
}

local function p(v)
    return floor(v * s + 0.5)
end

local SML, MID, BLD = SMLSIZE or 0, MIDSIZE or 0, BOLD or 0
local FONT = bit32.bor(SML, MID, BLD, TINSIZE or 0, DBLSIZE or 0)

local function fit(flags)
    if s >= 0.8 then
        return flags
    end
    local f = bit32.band(flags, FONT)
    local rest = flags - f
    if f == MID then
        return rest
    end
    if f == 0 or f == BLD then
        return bit32.bor(rest, SML)
    end
    return flags
end

function G.fontH(flag)
    local px = 18
    if flag == SML then
        px = 13
    elseif flag == MID then
        px = 24
    end
    if s < 0.8 then
        px = (flag == MID) and 18 or 13
    end
    return floor(px / s + 0.5)
end

function G.touch(t)
    if not t or s == 1 then
        return t
    end
    local r = {}
    for _, k in ipairs({ "x", "startX", "slideX" }) do
        if t[k] then
            r[k] = t[k] / s
        end
    end
    for _, k in ipairs({ "y", "startY", "slideY" }) do
        if t[k] then
            r[k] = t[k] / s
        end
    end
    r.tapCount, r.swipeUp, r.swipeDown = t.tapCount, t.swipeUp, t.swipeDown
    r.swipeLeft, r.swipeRight = t.swipeLeft, t.swipeRight
    return r
end

local dict, patterns

function G.setLang(code)
    G.lang = (code == "fr") and "fr" or "en"
    if G.lang == "fr" and not dict then
        local chunk = loadScript("ui/lang_fr.lua")
        if chunk then
            local d = chunk()
            dict, patterns = d.exact, d.patterns
        end
    elseif G.lang == "en" and dict then
        dict, patterns = nil, nil
        collectgarbage()
    end
end

function G.tr(str)
    if G.lang ~= "fr" or not dict then
        return str
    end
    if dict[str] then
        return dict[str]
    end
    if patterns then
        for i = 1, #patterns do
            local out, n = string.gsub(str, patterns[i][1], patterns[i][2])
            if n > 0 then
                return out
            end
        end
    end
    return str
end

function G.load()
    local f = io.open("/SCRIPTS/BF/lang.cfg", "r")
    local code = f and io.read(f, 2)
    if f then
        io.close(f)
    end
    G.setLang(code == "fr" and "fr" or "en")
end

function G.save(code)
    G.setLang(code)
    local f = io.open("/SCRIPTS/BF/lang.cfg", "w")
    if f then
        io.write(f, G.lang)
        io.close(f)
    end
end

function G.drawText(x, y, str, flags)
    raw.drawText(p(x), p(y), G.tr(str), fit(flags or 0))
end

local function rect(fn, x, y, w, h, c)
    local a, b = p(x), p(y)
    fn(a, b, math.max(1, p(x + w) - a), math.max(1, p(y + h) - b), c)
end

function G.drawRectangle(x, y, w, h, c)
    rect(raw.drawRectangle, x, y, w, h, c)
end

function G.drawFilledRectangle(x, y, w, h, c)
    rect(raw.drawFilledRectangle, x, y, w, h, c)
end

function G.drawLine(a, b, c, d, pat, fl)
    raw.drawLine(p(a), p(b), p(c), p(d), pat, fl)
end

-- Only expose primitives that exist on the host firmware so drone3d.lua
-- fallbacks run cleanly on firmware builds without these lcd helpers.
if raw and raw.drawCircle then
    function G.drawCircle(x, y, r, c)
        raw.drawCircle(p(x), p(y), p(r), c)
    end
end

if raw and raw.drawFilledCircle then
    function G.drawFilledCircle(x, y, r, c)
        raw.drawFilledCircle(p(x), p(y), p(r), c)
    end
end

if raw and raw.drawFilledTriangle then
    function G.drawFilledTriangle(a, b, c, d, e, f, col)
        raw.drawFilledTriangle(p(a), p(b), p(c), p(d), p(e), p(f), col)
    end
end

return G
