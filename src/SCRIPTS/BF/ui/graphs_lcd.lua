-- Live Rates & Filters curves rendered with EdgeTX lcd.* (zero flicker)
local T = ...
local lcd = T.gfx

local Graphs = {}

local function clamp(v, lo, hi)
    if v < lo then return lo end
    if v > hi then return hi end
    return v
end

local function drawPolyline(pts, col, thick)
    if not pts or #pts < 2 then return end
    for i = 1, #pts - 1 do
        local x1, y1 = pts[i][1], pts[i][2]
        local x2, y2 = pts[i + 1][1], pts[i + 1][2]
        lcd.drawLine(x1, y1, x2, y2, T.FL_SOLID, col)
        if thick and thick >= 2 then
            lcd.drawLine(x1, y1 + 1, x2, y2 + 1, T.FL_SOLID, col)
        end
    end
end

-- ============================================================================
-- 1. RATES CURVE (ACTUAL, BF, QUICK, KISS, RF)
-- ============================================================================

local function calcRateDegS(rateType, stick, a, b, c)
    local s = clamp(stick, 0, 1)
    if rateType == "ACTUAL" then
        local expof = s * ((s ^ 5) * c + s * (1 - c))
        local movement = math.max(b - a, 0)
        return a * s + movement * expof
    elseif rateType == "QUICK" then
        local rcRate = math.max(a, 0.01)
        local maxRate = math.max(b, rcRate * 200)
        local superFactor = 1 - (rcRate * 200 / maxRate)
        local expo = (s ^ 3) * c + s * (1 - c)
        local denom = math.max(1 - (expo * superFactor), 0.01)
        return (s * rcRate * 200) / denom
    elseif rateType == "KISS" then
        local kissRpy = 1 - (s * math.min(b, 0.99))
        local kissExpo = ((s ^ 3) * c + s * (1 - c)) * a
        return (200 * kissExpo) / math.max(kissRpy, 0.01)
    elseif rateType == "RF" then
        local expo = c / 100
        local acro = b / 100
        local angleRate = (1 + 0.01 * expo * 100 * (s * s - 1)) * s * a
        return angleRate * (1 + s * acro)
    else
        local rcRate = a
        if rcRate > 2.0 then
            rcRate = rcRate + 14.54 * (rcRate - 2.0)
        end
        local rcCommandf = s * ((s ^ 3) * c + (1 - c))
        local angleRate = 200 * rcRate * rcCommandf
        if b > 0 then
            angleRate = angleRate / math.max(1 - (s * b), 0.01)
        end
        return angleRate
    end
end

function Graphs.drawRates(x, y, w, h, Page)
    if not Page or not Page.fields or #Page.fields < 9 then return end

    local rateType = "BF"
    if Page.getRatesType then
        rateType = Page.getRatesType(Page) or "BF"
    elseif Page.ratesType then
        rateType = Page.ratesType
    end

    local f = Page.fields
    local axes = {
        { name = "R", col = T.COL_ROLL,  a = f[1].value or 0, b = f[4].value or 0, c = f[7].value or 0 },
        { name = "P", col = T.COL_PITCH, a = f[2].value or 0, b = f[5].value or 0, c = f[8].value or 0 },
        { name = "Y", col = T.COL_YAW,   a = f[3].value or 0, b = f[6].value or 0, c = f[9].value or 0 },
    }

    T.fill(x, y, w, h, T.BG_CARD)
    T.frame(x, y, w, h, T.BORDER, 1)
    T.fill(x, y, w, 3, T.COL_CYAN)

    local maxDeg = 400
    local peaks = {}
    for i = 1, 3 do
        local pk = math.floor(calcRateDegS(rateType, 1.0, axes[i].a, axes[i].b, axes[i].c) + 0.5)
        peaks[i] = pk
        if pk > maxDeg then maxDeg = pk end
    end
    maxDeg = math.ceil(maxDeg / 200) * 200

    T.text(x + 8, y + 6, "RATES " .. tostring(rateType), T.COL_CYAN, T.FL_SML)
    T.text(x + w - 134, y + 6, "R:" .. peaks[1], T.COL_ROLL,  bit32.bor(T.FL_SML, T.FL_RIGHT))
    T.text(x + w - 70,  y + 6, "P:" .. peaks[2], T.COL_PITCH, bit32.bor(T.FL_SML, T.FL_RIGHT))
    T.text(x + w - 8,   y + 6, "Y:" .. peaks[3], T.COL_YAW,   bit32.bor(T.FL_SML, T.FL_RIGHT))

    local px = x + 38
    local py = y + 23
    local pw = w - 48
    local ph = h - 40

    T.fill(px, py, pw, ph, T.BG_PLOT)
    T.frame(px, py, pw, ph, T.BORDER, 1)

    for g = 1, 3 do
        local gx = px + math.floor(pw * g / 4)
        lcd.drawLine(gx, py + 1, gx, py + ph - 2, T.FL_DOTTED, T.GRID_LINE)
    end
    for g = 1, 2 do
        local gy = py + math.floor(ph * g / 3)
        lcd.drawLine(px + 1, gy, px + pw - 2, gy, T.FL_DOTTED, T.GRID_LINE)
    end

    T.text(px - 3, py - 2,                    tostring(maxDeg),               T.TXT_MUTED, bit32.bor(T.FL_SML, T.FL_RIGHT))
    T.text(px - 3, py + math.floor(ph/2) - 6, tostring(math.floor(maxDeg/2)), T.TXT_MUTED, bit32.bor(T.FL_SML, T.FL_RIGHT))
    T.text(px - 3, py + ph - 12,              "0",                            T.TXT_MUTED, bit32.bor(T.FL_SML, T.FL_RIGHT))

    T.text(px,                    py + ph + 2, "0%",   T.TXT_MUTED, T.FL_SML)
    T.text(px + math.floor(pw/2), py + ph + 2, "50%",  T.TXT_MUTED, bit32.bor(T.FL_SML, T.FL_CENTER))
    T.text(px + pw,               py + ph + 2, "100%", T.TXT_MUTED, bit32.bor(T.FL_SML, T.FL_RIGHT))

    local steps = 22
    local order = { 3, 2, 1 }
    for oi = 1, 3 do
        local ax = axes[order[oi]]
        local pts = {}
        for s = 0, steps do
            local st = s / steps
            local deg = calcRateDegS(rateType, st, ax.a, ax.b, ax.c)
            local cx = px + 2 + math.floor((pw - 4) * st + 0.5)
            local cy = py + ph - 3 - math.floor((ph - 5) * clamp(deg / maxDeg, 0, 1) + 0.5)
            pts[#pts + 1] = { cx, cy }
        end
        drawPolyline(pts, ax.col, 2)
    end
end

-- ============================================================================
-- 2. FILTERS RESPONSE CURVES (FILTERS 1 & FILTERS 2)
-- ============================================================================

-- Same factors as in the firmware (filter.c): -3 dB at the cutoff for each order
local CUTOFF_CORRECTION_PT2 = 1.553773974
local CUTOFF_CORRECTION_PT3 = 1.961459177
local function lpResponse(freq, cutoff, fType)
    if not cutoff or cutoff <= 0 then return 1.0 end
    local r = freq / cutoff
    local r2 = r * r
    if fType == 1 then
        local d1 = 1 - r2
        local d2 = r / 0.7071
        return 1 / math.sqrt(d1 * d1 + d2 * d2)
    elseif fType == 2 then
        return 1 / (1 + r2 / (CUTOFF_CORRECTION_PT2 ^ 2))
    elseif fType == 3 then
        return 1 / ((1 + r2 / (CUTOFF_CORRECTION_PT3 ^ 2)) ^ 1.5)
    end
    return 1 / math.sqrt(1 + r2)
end

-- Matches filterGetNotchQ() in Betaflight firmware (filter.c), or uses an explicit Q
local function notchResponse(freq, center, cutoff, qOverride)
    if not center or center <= 0 then
        return 1.0
    end
    local q = qOverride
    if not q then
        if not cutoff or cutoff <= 0 or cutoff >= center then
            return 1.0
        end
        q = (center * cutoff) / (center * center - cutoff * cutoff)
    end
    local r = freq / center
    local num = math.abs(1 - r * r)
    local den = math.sqrt((1 - r * r) ^ 2 + (r / math.max(q, 0.2)) ^ 2)
    if den <= 0.0001 then return 0 end
    return clamp(num / den, 0, 1)
end

local function findFieldVal(Page, byteIdx)
    if not Page or not Page.fields then return nil end
    for i = 1, #Page.fields do
        local f = Page.fields[i]
        if f.vals and f.vals[1] == byteIdx then
            return f.value or 0
        end
    end
    return nil
end

local function valByByte(Page, byteIdx)
    return findFieldVal(Page, byteIdx) or 0
end

function Graphs.drawFilters1(x, y, w, h, Page)
    if not Page or not Page.fields then return end

    T.fill(x, y, w, h, T.BG_CARD)
    T.frame(x, y, w, h, T.BORDER, 1)
    T.fill(x, y, w, 3, T.COL_AMBER)

    local gDynMin = valByByte(Page, 30)
    local gDynMax = valByByte(Page, 32)
    local gLp1    = valByByte(Page, 21)
    if gLp1 == 0 then gLp1 = valByByte(Page, 1) end
    local gLp1T   = valByByte(Page, 25)
    local gLp2    = valByByte(Page, 23)
    local gLp2T   = valByByte(Page, 26)
    local gN1C    = valByByte(Page, 6)
    local gN1Cut  = valByByte(Page, 8)
    local gN2C    = valByByte(Page, 14)
    local gN2Cut  = valByByte(Page, 16)

    local dDynMin = valByByte(Page, 34)
    local dLp1    = valByByte(Page, 2)
    local dLp1T   = valByByte(Page, 18)
    local dLp2    = valByByte(Page, 27)
    local dLp2T   = valByByte(Page, 29)
    local dNC     = valByByte(Page, 10)
    local dNCut   = valByByte(Page, 12)

    local gEff1 = (gDynMin > 0) and gDynMin or gLp1
    local dEff1 = (dDynMin > 0) and dDynMin or dLp1

    T.text(x + 8, y + 6, "FILTERS 0-1kHz", T.COL_AMBER, T.FL_SML)
    T.fill(x + w - 126, y + 9, 7, 7, T.COL_CYAN)
    T.text(x + w - 116, y + 6, "GYRO",   T.COL_CYAN,  T.FL_SML)
    T.fill(x + w - 68,  y + 9, 7, 7, T.COL_AMBER)
    T.text(x + w - 58,  y + 6, "D-TERM", T.COL_AMBER, T.FL_SML)

    local px = x + 38
    local py = y + 23
    local pw = w - 48
    local ph = h - 40
    local maxHz = 1000

    T.fill(px, py, pw, ph, T.BG_PLOT)
    T.frame(px, py, pw, ph, T.BORDER, 1)

    for g = 1, 3 do
        local gx = px + math.floor(pw * g / 4)
        lcd.drawLine(gx, py + 1, gx, py + ph - 2, T.FL_DOTTED, T.GRID_LINE)
    end
    local y3db = py + math.floor(ph * (1 - 0.707))
    lcd.drawLine(px + 1, y3db, px + pw - 2, y3db, T.FL_DOTTED, T.BORDER)

    T.text(px - 3, py - 2,       "0dB",  T.TXT_MUTED, bit32.bor(T.FL_SML, T.FL_RIGHT))
    T.text(px - 3, y3db - 6,     "-3dB", T.TXT_MUTED, bit32.bor(T.FL_SML, T.FL_RIGHT))
    T.text(px - 3, py + ph - 12, "0%",   T.TXT_MUTED, bit32.bor(T.FL_SML, T.FL_RIGHT))

    T.text(px,                    py + ph + 2, "0Hz",   T.TXT_MUTED, T.FL_SML)
    T.text(px + math.floor(pw/2), py + ph + 2, "500Hz", T.TXT_MUTED, bit32.bor(T.FL_SML, T.FL_CENTER))
    T.text(px + pw,               py + ph + 2, "1kHz",  T.TXT_MUTED, bit32.bor(T.FL_SML, T.FL_RIGHT))

    local steps = 30
    local gyroPts, gyroMaxPts, dtermPts = {}, {}, {}
    for s = 0, steps do
        local fHz = (s / steps) * maxHz
        local cx = px + 2 + math.floor((pw - 4) * (s / steps) + 0.5)

        local gGain = lpResponse(fHz, gEff1, gLp1T)
            * lpResponse(fHz, gLp2, gLp2T)
            * notchResponse(fHz, gN1C, gN1Cut)
            * notchResponse(fHz, gN2C, gN2Cut)
        gyroPts[#gyroPts + 1] = { cx, py + ph - 3 - math.floor((ph - 5) * clamp(gGain, 0, 1) + 0.5) }

        if gDynMin > 0 and gDynMax > gDynMin then
            local gMax = lpResponse(fHz, gDynMax, gLp1T)
                * lpResponse(fHz, gLp2, gLp2T)
                * notchResponse(fHz, gN1C, gN1Cut)
                * notchResponse(fHz, gN2C, gN2Cut)
            gyroMaxPts[#gyroMaxPts + 1] = { cx, py + ph - 3 - math.floor((ph - 5) * clamp(gMax, 0, 1) + 0.5) }
        end

        local dGain = lpResponse(fHz, dEff1, dLp1T)
            * lpResponse(fHz, dLp2, dLp2T)
            * notchResponse(fHz, dNC, dNCut)
        dtermPts[#dtermPts + 1] = { cx, py + ph - 3 - math.floor((ph - 5) * clamp(dGain, 0, 1) + 0.5) }
    end

    if #gyroMaxPts > 1 then
        drawPolyline(gyroMaxPts, T.COL_YAW, 1)
    end
    drawPolyline(dtermPts, T.COL_AMBER, 2)
    drawPolyline(gyroPts, T.COL_CYAN, 2)
end

function Graphs.drawFilters2(x, y, w, h, Page)
    if not Page or not Page.fields then return end

    T.fill(x, y, w, h, T.BG_CARD)
    T.frame(x, y, w, h, T.BORDER, 1)
    T.fill(x, y, w, 3, T.COL_PURPLE)

    local rpmHarm = valByByte(Page, 44)
    local rpmMin  = valByByte(Page, 45)
    local dnCount = findFieldVal(Page, 49)
    local dnQ     = valByByte(Page, 40)
    local dnMin   = valByByte(Page, 42)
    local dnMax   = valByByte(Page, 46)
    if dnMax <= 0 then dnMax = 600 end

    T.text(x + 8, y + 6, "RPM & DYNAMIC NOTCH", T.COL_PURPLE, T.FL_SML)
    T.text(x + w - 70, y + 6, "RPM:" .. rpmHarm .. "x", T.COL_CYAN,   bit32.bor(T.FL_SML, T.FL_RIGHT))
    T.text(x + w - 8,  y + 6, "Q:" .. dnQ,              T.COL_PURPLE, bit32.bor(T.FL_SML, T.FL_RIGHT))

    local px = x + 12
    local py = y + 23
    local pw = w - 24
    local ph = h - 40
    local maxHz = 1000

    T.fill(px, py, pw, ph, T.BG_PLOT)
    T.frame(px, py, pw, ph, T.BORDER, 1)

    for g = 1, 3 do
        local gx = px + math.floor(pw * g / 4)
        lcd.drawLine(gx, py + 1, gx, py + ph - 2, T.FL_DOTTED, T.GRID_LINE)
    end

    if (dnCount == nil or dnCount > 0) and dnMin > 0 and dnMax > dnMin then
        local x1 = px + math.floor(pw * clamp(dnMin / maxHz, 0, 1))
        local x2 = px + math.floor(pw * clamp(dnMax / maxHz, 0, 1))
        local bw = math.max(x2 - x1, 4)
        T.fill(x1, py + 2, bw, ph - 4, T.BG_CARD_ALT)
        T.frame(x1, py + 2, bw, ph - 4, T.COL_PURPLE, 1)

        local notchNum = math.min(dnCount or 3, 5)
        local qVal = math.max((dnQ > 0 and dnQ or 300) / 100, 1.0)
        local pts = {}
        local steps = 36
        for s = 0, steps do
            local fHz = (s / steps) * maxHz
            local gain = 1.0
            for n = 1, notchNum do
                local cHz = dnMin + ((dnMax - dnMin) * n) / (notchNum + 1)
                gain = gain * notchResponse(fHz, cHz, nil, qVal)
            end
            local cx = px + 2 + math.floor((pw - 4) * (s / steps) + 0.5)
            local cy = py + ph - 4 - math.floor((ph - 8) * clamp(gain, 0, 1) + 0.5)
            pts[#pts + 1] = { cx, cy }
        end
        drawPolyline(pts, T.COL_PURPLE, 2)
    end

    if rpmHarm > 0 and rpmMin > 0 then
        for hm = 1, math.min(rpmHarm, 3) do
            local fHz = rpmMin * hm
            if fHz <= maxHz then
                local hx = px + math.floor(pw * (fHz / maxHz))
                T.fill(hx, py + 2, 2, ph - 4, T.COL_CYAN)
            end
        end
    end

    T.text(px,                    py + ph + 2, "0 Hz",    T.TXT_MUTED, T.FL_SML)
    T.text(px + math.floor(pw/2), py + ph + 2, "500 Hz",  T.TXT_MUTED, bit32.bor(T.FL_SML, T.FL_CENTER))
    T.text(px + pw,               py + ph + 2, "1000 Hz", T.TXT_MUTED, bit32.bor(T.FL_SML, T.FL_RIGHT))
end

return Graphs
