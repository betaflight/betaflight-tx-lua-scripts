-- Live 3D FPV Quadcopter renderer (colour LCD)
-- Betaflight Configurator PC style:
--   * 6 deg horizontal chase view, rear RED / front GREEN props, cyan motors
--   * Full background coordinate grid (minor + major lines)
--   * 3 live circular gauges in bottom-right: Artificial Horizon, Compass, Altimeter
local lcd = assert(loadScript("ui/gfx.lua"))()
local loader = assert(loadScript("loader.lua"))()
local T = loader("ui/theme.lua")

local Drone3D = {}

-- Local RGB helper for instrument colors
local function rgb(r, g, b)
    if lcd and lcd.RGB then
        return lcd.RGB(r, g, b)
    end
    return 0
end

-- Grid & flight instrument palette (matching Betaflight Configurator PC)
local COL_GRID_MIN   = rgb(21, 26, 34)
local COL_GRID_MAJ   = rgb(34, 42, 54)
local COL_DIAL_BG    = rgb(17, 21, 27)
local COL_DIAL_RING  = rgb(76, 86, 102)
local COL_SKY        = rgb(74, 140, 204)
local COL_GROUND     = rgb(116, 76, 42)
local COL_INST_ORG   = rgb(245, 130, 32)
local COL_INST_RED   = rgb(225, 68, 48)
local COL_INST_TICK  = rgb(195, 205, 220)

-- Precomputed unit circle tables
local PROP_SEGS = 12
local CIRCLE_C = {}
local CIRCLE_S = {}
for i = 0, PROP_SEGS do
    local a = (i / PROP_SEGS) * 2 * math.pi
    CIRCLE_C[i] = math.cos(a)
    CIRCLE_S[i] = math.sin(a)
end

-- Precomputed half-widths for r=13 circular gauges (dy = -12..12)
local GAUGE_R = 13
local GAUGE_HW = {}
for dy = -(GAUGE_R - 1), (GAUGE_R - 1) do
    local inner = (GAUGE_R - 1) * (GAUGE_R - 1) - dy * dy
    GAUGE_HW[dy] = (inner > 0) and math.floor(math.sqrt(inner)) or 0
end

-- Optional EdgeTX telemetry altitude sensor cache for the Altimeter dial
local altSensorChecked = false
local altSensorId = nil
local function readAltitudeMeters()
    if not altSensorChecked then
        altSensorChecked = true
        if getFieldInfo then
            local info = getFieldInfo("Alt")
            if info and info.id then
                altSensorId = info.id
            end
        end
    end
    if altSensorId and getValue then
        local ok, v = pcall(getValue, altSensorId)
        if ok and type(v) == "number" then
            return v
        end
    end
    return 0
end

-- Drawing helpers with safe fallbacks
local function clampInt(v, lo, hi)
    if v < lo then return lo end
    if v > hi then return hi end
    return v
end

local function fillTri(x1, y1, x2, y2, x3, y3, col)
    if lcd.drawFilledTriangle then
        lcd.drawFilledTriangle(x1, y1, x2, y2, x3, y3, col)
    else
        lcd.drawLine(x1, y1, x2, y2, T.FL_SOLID, col)
        lcd.drawLine(x2, y2, x3, y3, T.FL_SOLID, col)
        lcd.drawLine(x3, y3, x1, y1, T.FL_SOLID, col)
    end
end

local function fillQuad(p1, p2, p3, p4, col)
    fillTri(p1[1], p1[2], p2[1], p2[2], p3[1], p3[2], col)
    fillTri(p1[1], p1[2], p3[1], p3[2], p4[1], p4[2], col)
end

local function drawThickLine(x1, y1, x2, y2, col)
    lcd.drawLine(x1, y1, x2, y2, T.FL_SOLID, col)
    lcd.drawLine(x1 + 1, y1, x2 + 1, y2, T.FL_SOLID, col)
    lcd.drawLine(x1, y1 + 1, x2, y2 + 1, T.FL_SOLID, col)
end

local function fillDisk(cx, cy, r, col)
    if lcd.drawFilledCircle then
        lcd.drawFilledCircle(cx, cy, r, col)
    else
        for dy = -(r - 1), (r - 1) do
            local hw = GAUGE_HW[dy] or math.floor(math.sqrt(math.max(0, r * r - dy * dy)))
            lcd.drawLine(cx - hw, cy + dy, cx + hw, cy + dy, T.FL_SOLID, col)
        end
    end
end

local function drawRing(cx, cy, r, col)
    if lcd.drawCircle then
        lcd.drawCircle(cx, cy, r, col)
    else
        local prevX, prevY
        for i = 0, PROP_SEGS do
            local px = math.floor(cx + r * CIRCLE_C[i] + 0.5)
            local py = math.floor(cy + r * CIRCLE_S[i] + 0.5)
            if prevX then
                lcd.drawLine(prevX, prevY, px, py, T.FL_SOLID, col)
            end
            prevX, prevY = px, py
        end
    end
end

-- ============================================================================
-- Background Coordinate Grid (Betaflight Configurator PC style)
-- ============================================================================

local function drawBackgroundGrid(minX, maxX, minY, maxY)
    local step = 12
    local colIdx = 0
    for gx = minX + step, maxX - 1, step do
        colIdx = colIdx + 1
        local col = (colIdx % 3 == 0) and COL_GRID_MAJ or COL_GRID_MIN
        lcd.drawLine(gx, minY, gx, maxY, T.FL_SOLID, col)
    end
    local rowIdx = 0
    for gy = minY + step, maxY - 1, step do
        rowIdx = rowIdx + 1
        local col = (rowIdx % 3 == 0) and COL_GRID_MAJ or COL_GRID_MIN
        lcd.drawLine(minX, gy, maxX, gy, T.FL_SOLID, col)
    end
end

-- ============================================================================
-- 3 Mini Flight Instrument Gauges (Bottom-Right Corner, like Betaflight PC)
-- ============================================================================

-- 1. Artificial Horizon (Attitude Indicator)
local function drawHorizonGauge(cx, cy, r, rollDeg, pitchDeg)
    local rRad = math.rad(rollDeg or 0)
    local nx = math.sin(rRad)
    local ny = math.cos(rRad)
    local pOff = math.max(-(r - 2), math.min(r - 2, (pitchDeg or 0) * 0.22))

    -- Scanline fill clipped strictly inside circle r-1
    for dy = -(r - 1), (r - 1) do
        local hw = GAUGE_HW[dy] or 0
        if hw > 0 then
            local yRow = cy + dy
            if math.abs(nx) < 0.001 then
                local col = (ny * dy >= -pOff) and COL_GROUND or COL_SKY
                lcd.drawLine(cx - hw, yRow, cx + hw, yRow, T.FL_SOLID, col)
            else
                local xSplit = math.floor((-(pOff + ny * dy) / nx) + 0.5)
                if nx > 0 then
                    local skyR = math.min(hw, xSplit)
                    local gndL = math.max(-hw, xSplit + 1)
                    if -hw <= skyR then
                        lcd.drawLine(cx - hw, yRow, cx + skyR, yRow, T.FL_SOLID, COL_SKY)
                    end
                    if gndL <= hw then
                        lcd.drawLine(cx + gndL, yRow, cx + hw, yRow, T.FL_SOLID, COL_GROUND)
                    end
                else
                    local gndR = math.min(hw, xSplit)
                    local skyL = math.max(-hw, xSplit + 1)
                    if -hw <= gndR then
                        lcd.drawLine(cx - hw, yRow, cx + gndR, yRow, T.FL_SOLID, COL_GROUND)
                    end
                    if skyL <= hw then
                        lcd.drawLine(cx + skyL, yRow, cx + hw, yRow, T.FL_SOLID, COL_SKY)
                    end
                end
            end
        end
    end

    -- Subtle white pitch bars at center
    lcd.drawLine(cx - 3, cy - 4, cx + 3, cy - 4, T.FL_SOLID, COL_INST_TICK)
    lcd.drawLine(cx - 3, cy + 4, cx + 3, cy + 4, T.FL_SOLID, COL_INST_TICK)

    -- Fixed orange aircraft wings reference & top bank pointer
    lcd.drawLine(cx - 7, cy, cx - 2, cy, T.FL_SOLID, COL_INST_ORG)
    lcd.drawLine(cx + 2, cy, cx + 7, cy, T.FL_SOLID, COL_INST_ORG)
    T.fill(cx - 1, cy - 1, 3, 3, COL_INST_ORG)
    fillTri(cx, cy - r + 2, cx - 2, cy - r + 5, cx + 2, cy - r + 5, COL_INST_ORG)

    -- Metallic bezel ring
    drawRing(cx, cy, r, COL_DIAL_RING)
    drawRing(cx, cy, r - 1, T.BG_TRACK)
end

-- 2. Heading Indicator (Compass with rotating ticks & red aircraft outline)
local function drawCompassGauge(cx, cy, r, yawDeg)
    fillDisk(cx, cy, r - 1, COL_DIAL_BG)

    -- 8 rotating compass rose ticks (North in bright red/orange)
    local yawRad = math.rad(yawDeg or 0)
    for k = 0, 7 do
        local ang = (k * math.pi / 4) - yawRad
        local sx = math.sin(ang)
        local sy = -math.cos(ang)
        local rOut = r - 2
        local rIn  = (k % 2 == 0) and (r - 5) or (r - 4)
        local col  = (k == 0) and COL_INST_RED or COL_INST_TICK
        local x1 = math.floor(cx + sx * rIn + 0.5)
        local y1 = math.floor(cy + sy * rIn + 0.5)
        local x2 = math.floor(cx + sx * rOut + 0.5)
        local y2 = math.floor(cy + sy * rOut + 0.5)
        lcd.drawLine(x1, y1, x2, y2, T.FL_SOLID, col)
    end

    -- Fixed red/orange miniature aircraft silhouette pointing UP (like Betaflight PC)
    lcd.drawLine(cx, cy - 6, cx, cy + 6, T.FL_SOLID, COL_INST_RED)
    lcd.drawLine(cx - 6, cy + 1, cx + 6, cy + 1, T.FL_SOLID, COL_INST_RED)
    lcd.drawLine(cx - 3, cy + 5, cx + 3, cy + 5, T.FL_SOLID, COL_INST_RED)
    lcd.drawLine(cx - 1, cy - 4, cx + 1, cy - 4, T.FL_SOLID, COL_INST_RED)

    -- Bezel ring
    drawRing(cx, cy, r, COL_DIAL_RING)
    drawRing(cx, cy, r - 1, T.BG_TRACK)
end

-- 3. Altimeter Dial (10 ticks + short & long needles)
local function drawAltimeterGauge(cx, cy, r, altMeters)
    fillDisk(cx, cy, r - 1, COL_DIAL_BG)

    -- 10 perimeter tick marks (0..9)
    for k = 0, 9 do
        local ang = (k / 10) * 2 * math.pi
        local sx = math.sin(ang)
        local sy = -math.cos(ang)
        local rOut = r - 2
        local rIn  = (k % 5 == 0) and (r - 5) or (r - 4)
        local x1 = math.floor(cx + sx * rIn + 0.5)
        local y1 = math.floor(cy + sy * rIn + 0.5)
        local x2 = math.floor(cx + sx * rOut + 0.5)
        local y2 = math.floor(cy + sy * rOut + 0.5)
        lcd.drawLine(x1, y1, x2, y2, T.FL_SOLID, COL_INST_TICK)
    end

    -- Small striped indicator mark at lower half (classic altimeter detail)
    lcd.drawLine(cx - 3, cy + 5, cx + 3, cy + 5, T.FL_DOTTED, T.TXT_MUTED)

    -- Needles driven by altitude (or 0m at rest)
    local aVal = altMeters or 0
    local angFine   = ((aVal % 10) / 10) * 2 * math.pi
    local angCoarse = ((aVal % 100) / 100) * 2 * math.pi

    -- Short thick needle (tens/hundreds)
    local sx1 = math.floor(cx + math.sin(angCoarse) * (r - 7) + 0.5)
    local sy1 = math.floor(cy - math.cos(angCoarse) * (r - 7) + 0.5)
    lcd.drawLine(cx, cy, sx1, sy1, T.FL_SOLID, T.TXT_MAIN)
    lcd.drawLine(cx + 1, cy, sx1 + 1, sy1, T.FL_SOLID, T.TXT_MAIN)

    -- Long thin needle (meters)
    local sx2 = math.floor(cx + math.sin(angFine) * (r - 4) + 0.5)
    local sy2 = math.floor(cy - math.cos(angFine) * (r - 4) + 0.5)
    lcd.drawLine(cx, cy, sx2, sy2, T.FL_SOLID, T.TXT_MAIN)

    -- Center pin + bezel ring
    T.fill(cx - 1, cy - 1, 3, 3, T.TXT_MAIN)
    drawRing(cx, cy, r, COL_DIAL_RING)
    drawRing(cx, cy, r - 1, T.BG_TRACK)
end

-- ============================================================================
-- 3D Quadcopter Projection (6 deg horizontal view, Betaflight PC colors)
-- ============================================================================

local CAM_COS = math.cos(math.rad(6))
local CAM_SIN = math.sin(math.rad(6))

local function makeProjector(cx, cy, scaleBase, rollDeg, pitchDeg, yawDeg, minX, maxX, minY, maxY)
    local r = math.rad(rollDeg or 0)
    local p = math.rad(pitchDeg or 0)
    local w = math.rad(yawDeg or 0)

    local cr, sr = math.cos(r), math.sin(r)
    local cp, sp = math.cos(p), math.sin(p)
    local cw, sw = math.cos(w), math.sin(w)

    local dist = 4.5

    return function(x, y, z)
        -- 1. Roll around +Y (right wing down when r > 0)
        local x1 = x * cr + z * sr
        local y1 = y
        local z1 = -x * sr + z * cr

        -- 2. Pitch around +X (nose down when p > 0)
        local x2 = x1
        local y2 = y1 * cp + z1 * sp
        local z2 = -y1 * sp + z1 * cp

        -- 3. Yaw around +Z (CW from top when w > 0: nose +Y swings toward +X)
        local x3 = x2 * cw + y2 * sw
        local y3 = -x2 * sw + y2 * cw
        local z3 = z2

        -- 4. Camera view tilt (looking along +Y and down by 6 deg)
        local depth = y3 * CAM_COS - z3 * CAM_SIN
        local up    = y3 * CAM_SIN + z3 * CAM_COS

        local persp = dist / math.max(dist + depth, 1.4)
        local sx = clampInt(math.floor(cx + x3 * scaleBase * persp + 0.5), minX, maxX)
        local sy = clampInt(math.floor(cy - up * scaleBase * persp + 0.5), minY, maxY)
        return { sx, sy, depth }
    end
end

-- Draw motor bell hub + elevated 3D-tilted propeller disc at model coords (mx, my, mz)
local function drawPropAndMotor(proj, mx, my, mz, radius, ringCol, hubCol, spinPhase, isClose)
    local hub = proj(mx, my, mz + 0.07)
    local hw = isClose and 8 or 7
    local hh = 6
    T.fill(hub[1] - math.floor(hw / 2), hub[2] - math.floor(hh / 2), hw, hh, hubCol)
    T.frame(hub[1] - math.floor(hw / 2), hub[2] - math.floor(hh / 2), hw, hh, T.TXT_MAIN, 1)

    local prev = nil
    local first = nil
    for i = 0, PROP_SEGS do
        local px = mx + radius * CIRCLE_C[i]
        local py = my + radius * CIRCLE_S[i]
        local pt = proj(px, py, mz + 0.16)
        if i == 0 then
            first = pt
        else
            lcd.drawLine(prev[1], prev[2], pt[1], pt[2], T.FL_SOLID, ringCol)
            lcd.drawLine(prev[1], prev[2] + 1, pt[1], pt[2] + 1, T.FL_SOLID, ringCol)
        end
        prev = pt
    end
    if prev and first then
        lcd.drawLine(prev[1], prev[2], first[1], first[2], T.FL_SOLID, ringCol)
        lcd.drawLine(prev[1], prev[2] + 1, first[1], first[2] + 1, T.FL_SOLID, ringCol)
    end

    local bCos = math.cos(spinPhase) * (radius * 0.90)
    local bSin = math.sin(spinPhase) * (radius * 0.90)
    local b1 = proj(mx - bCos, my - bSin, mz + 0.16)
    local b2 = proj(mx + bCos, my + bSin, mz + 0.16)
    local b3 = proj(mx - bSin, my + bCos, mz + 0.16)
    local b4 = proj(mx + bSin, my - bCos, mz + 0.16)
    lcd.drawLine(b1[1], b1[2], b2[1], b2[2], T.FL_SOLID, ringCol)
    lcd.drawLine(b1[1], b1[2] + 1, b2[1], b2[2] + 1, T.FL_SOLID, ringCol)
    lcd.drawLine(b3[1], b3[2], b4[1], b4[2], T.FL_SOLID, ringCol)
end

-- Main render function for the 3D Drone Viewport
function Drone3D.draw(x, y, w, h, rollDeg, pitchDeg, yawDeg, srcTag, hasTelem)
    -- Viewport card frame
    T.fill(x, y, w, h, T.BG_PLOT)
    T.frame(x, y, w, h, T.BORDER_HI, 1)
    T.fill(x, y, w, 3, T.BF_ORANGE)

    -- Inner canvas bounds (strictly inside top header & bottom angle bar)
    local minX, maxX = x + 2, x + w - 3
    local minY, maxY = y + 19, y + h - 18

    -- 1. Betaflight PC background coordinate grid
    drawBackgroundGrid(minX, maxX, minY, maxY)

    -- Top tags
    T.text(x + 7, y + 5, "DRONE 3D", T.BF_ORANGE, T.FL_SML)
    local liveOk = hasTelem and (srcTag == "MSP" or srcTag == "TEL")
    local tagCol = liveOk and T.COL_OK or T.COL_AMBER
    local tagTxt = liveOk and ("LIVE " .. srcTag) or (hasTelem and "SYNC..." or "NO LINK")
    T.fill(x + w - 66, y + 9, 5, 5, tagCol)
    T.text(x + w - 6, y + 5, tagTxt, tagCol, bit32.bor(T.FL_SML, T.FL_RIGHT))

    -- 2. 3D Quadcopter (slightly lifted above the 3 bottom-right gauges)
    local cx = x + math.floor(w / 2)
    local cy = minY + math.floor((maxY - minY) * 0.42)
    local scaleBase = math.min(w - 16, (maxY - minY)) * 0.43

    local proj = makeProjector(cx, cy, scaleBase, rollDeg, pitchDeg, yawDeg, minX + 1, maxX - 1, minY + 1, maxY - 1)
    local spin = (getTime() % 100) * 0.06

    local armLen = 0.78
    local propR  = 0.36
    local arms = {
        { id = 1, mx = -armLen, my =  armLen, front = true  }, -- Front Left (GREEN)
        { id = 2, mx =  armLen, my =  armLen, front = true  }, -- Front Right (GREEN)
        { id = 3, mx = -armLen, my = -armLen, front = false }, -- Rear Left (RED)
        { id = 4, mx =  armLen, my = -armLen, front = false }, -- Rear Right (RED)
    }

    local drawItems = {}
    for i = 1, 4 do
        local a = arms[i]
        local pEnd = proj(a.mx, a.my, 0)
        drawItems[#drawItems + 1] = { kind = "arm", arm = a, pEnd = pEnd, depth = pEnd[3] }
    end
    local pCenter = proj(0, 0, 0)
    drawItems[#drawItems + 1] = { kind = "body", depth = pCenter[3] }

    table.sort(drawItems, function(a, b) return a.depth > b.depth end)

    local pOrigin = proj(0, 0, 0)
    for i = 1, #drawItems do
        local it = drawItems[i]
        if it.kind == "arm" then
            local a = it.arm
            local armCol  = a.front and T.TXT_MUTED or T.TXT_MAIN
            local ringCol = a.front and T.COL_OK or T.COL_ROLL
            local hubCol  = T.COL_CYAN
            local pRoot = proj(a.mx * 0.24, a.my * 0.24, 0)
            drawThickLine(pRoot[1], pRoot[2], it.pEnd[1], it.pEnd[2], armCol)
            drawPropAndMotor(proj, a.mx, a.my, 0, propR, ringCol, hubCol, a.front and spin or -spin, not a.front)
        else
            local bw, bl, bh = 0.25, 0.44, 0.08
            local bFL = proj(-bw,  bl, -bh)
            local bFR = proj( bw,  bl, -bh)
            local bRR = proj( bw, -bl, -bh)
            local bRL = proj(-bw, -bl, -bh)
            fillQuad(bFL, bFR, bRR, bRL, T.BG_TRACK)

            local tFL = proj(-bw,  bl, bh)
            local tFR = proj( bw,  bl, bh)
            local tRR = proj( bw, -bl, bh)
            local tRL = proj(-bw, -bl, bh)
            fillQuad(tFL, tFR, tRR, tRL, T.BG_CARD_ALT)

            lcd.drawLine(tFL[1], tFL[2], tFR[1], tFR[2], T.FL_SOLID, T.TXT_MAIN)
            lcd.drawLine(tFR[1], tFR[2], tRR[1], tRR[2], T.FL_SOLID, T.TXT_MUTED)
            lcd.drawLine(tRR[1], tRR[2], tRL[1], tRL[2], T.FL_SOLID, T.TXT_MUTED)
            lcd.drawLine(tRL[1], tRL[2], tFL[1], tFL[2], T.FL_SOLID, T.TXT_MUTED)

            local nTip = proj(0, bl + 0.34, bh + 0.02)
            local nL   = proj(-0.20, bl - 0.04, bh + 0.02)
            local nR   = proj( 0.20, bl - 0.04, bh + 0.02)
            fillTri(nTip[1], nTip[2], nL[1], nL[2], nR[1], nR[2], T.COL_OK)
            lcd.drawLine(nTip[1], nTip[2], nL[1], nL[2], T.FL_SOLID, T.TXT_MAIN)
            lcd.drawLine(nTip[1], nTip[2], nR[1], nR[2], T.FL_SOLID, T.TXT_MAIN)

            T.fill(pOrigin[1] - 2, pOrigin[2] - 2, 5, 5, T.COL_OK)
        end
    end

    -- 3. Three mini flight instruments in bottom-right corner (if viewport fits them)
    if w >= 120 and (maxY - minY) >= 56 then
        local r = GAUGE_R
        local gy = maxY - r - 2
        local gap = 4
        local g3x = maxX - r - 3
        local g2x = g3x - (2 * r + gap)
        local g1x = g2x - (2 * r + gap)
        drawHorizonGauge(g1x, gy, r, rollDeg, pitchDeg)
        drawCompassGauge(g2x, gy, r, yawDeg)
        drawAltimeterGauge(g3x, gy, r, readAltitudeMeters())
    end

    -- 4. Bottom live R / P / Y telemetry bar inside viewport
    local by = y + h - 17
    T.fill(x + 1, by, w - 2, 16, T.BG_HEADER)
    local rStr = string.format("R:%+.0f", rollDeg or 0)
    local pStr = string.format("P:%+.0f", pitchDeg or 0)
    local yNorm = math.floor(((yawDeg or 0) % 360) + 0.5) % 360
    local yStr = string.format("Y:%d", yNorm)
    local colW = math.floor((w - 8) / 3)
    T.text(x + 6,              by + 2, rStr, T.COL_ROLL,  T.FL_SML)
    T.text(x + 4 + colW + 4,   by + 2, pStr, T.COL_PITCH, T.FL_SML)
    T.text(x + w - 6,          by + 2, yStr, T.COL_YAW,   bit32.bor(T.FL_SML, T.FL_RIGHT))
end

return Drone3D
