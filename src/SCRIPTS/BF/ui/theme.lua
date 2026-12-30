-- Betaflight Configurator dark theme & LCD drawing helpers (multi-resolution colour LCD)
local gfx = assert(loadScript("ui/gfx.lua"))()
gfx.load()
local lcd = gfx

local function rgb(r, g, b)
    if lcd and lcd.RGB then
        return lcd.RGB(r, g, b)
    end
    return 0
end

local T = { gfx = gfx }

-- EdgeTX font flags (NEVER add two font size/weight flags together:
-- in EdgeTX SMLSIZE + BOLD == MIDSIZE because fonts are a 3-bit index!)
T.FL_STD    = 0
T.FL_SML    = SMLSIZE or 0
T.FL_MID    = MIDSIZE or 0
T.FL_BOLD   = BOLD or 0
T.FL_RIGHT  = RIGHT or 0
T.FL_CENTER = CENTER or 0
T.FL_SOLID  = SOLID or 0
T.FL_DOTTED = DOTTED or 0

-- Betaflight Configurator 10.x dark surfaces
T.BG_APP       = rgb(16, 20, 26)
T.BG_HEADER    = rgb(24, 30, 39)
T.BG_SIDEBAR   = rgb(20, 25, 33)
T.BG_SUBBAR    = rgb(22, 28, 37)
T.BG_CARD      = rgb(30, 37, 49)
T.BG_CARD_ALT  = rgb(39, 48, 63)
T.BG_BTN       = rgb(42, 52, 68)
T.BG_BTN_ACT   = rgb(54, 67, 87)
T.BG_PLOT      = rgb(12, 16, 22)
T.BG_TRACK     = rgb(46, 56, 72)
T.BORDER       = rgb(56, 68, 88)
T.BORDER_HI    = rgb(88, 104, 130)
T.GRID_LINE    = rgb(34, 43, 57)

-- Texts
T.TXT_MAIN     = rgb(240, 244, 250)
T.TXT_MUTED    = rgb(150, 165, 188)
T.TXT_DARK     = rgb(14, 18, 24)

-- Betaflight semantic colors
T.BF_ORANGE    = rgb(255, 187, 0)
T.COL_ROLL     = rgb(239, 68, 68)   -- Red
T.COL_PITCH    = rgb(34, 197, 94)   -- Green
T.COL_YAW      = rgb(59, 130, 246)  -- Blue
T.COL_CYAN     = rgb(6, 182, 212)   -- Gyro / P / Rates
T.COL_AMBER    = rgb(245, 158, 11)  -- D-Term / I / Unsaved
T.COL_PURPLE   = rgb(168, 85, 247)  -- Notch / D / VTX
T.COL_OK       = rgb(34, 197, 94)   -- OK / Connected / ON
T.COL_ERR      = rgb(239, 68, 68)   -- Error / Armed / Offline
T.COL_SLATE    = rgb(148, 163, 184) -- Tools / Neutral

-- Logical canvas geometry (gfx.lua scales so W >= 480 and H >= 320)
T.W            = gfx.W
T.H            = gfx.H
T.HEADER_H     = 38
T.SIDEBAR_W    = 106
T.FOOTER_H     = 44
T.CONTENT_X    = T.SIDEBAR_W
T.CONTENT_W    = T.W - T.SIDEBAR_W
T.PAD_L        = 8
T.PAD_R        = 14
T.CARD_W       = T.CONTENT_W - T.PAD_L - T.PAD_R

function T.axisColor(name)
    local up = string.upper(tostring(name or ""))
    if string.find(up, "ROLL", 1, true) then return T.COL_ROLL end
    if string.find(up, "PITCH", 1, true) then return T.COL_PITCH end
    if string.find(up, "YAW", 1, true) then return T.COL_YAW end
    if string.find(up, "THROTTLE", 1, true) then return T.BF_ORANGE end
    if string.find(up, "VELOCITY", 1, true) then return T.COL_CYAN end
    return T.COL_CYAN
end

function T.termColor(name)
    local up = string.upper(tostring(name or ""))
    if up == "P" or string.find(up, "RC", 1, true) or string.find(up, "CNTR", 1, true) then
        return T.COL_CYAN
    elseif up == "I" or string.find(up, "SUPER", 1, true) or string.find(up, "MAX", 1, true) then
        return T.COL_AMBER
    elseif string.find(up, "FF", 1, true) then
        return T.COL_OK
    elseif string.find(up, "D", 1, true) or string.find(up, "EXPO", 1, true) or string.find(up, "CURVE", 1, true) then
        return T.COL_PURPLE
    end
    return T.BF_ORANGE
end

function T.sectionColor(title)
    local up = string.upper(tostring(title or ""))
    if string.find(up, "GYRO", 1, true) and string.find(up, "NOTCH", 1, true) then return T.COL_PURPLE end
    if string.find(up, "GYRO", 1, true) or string.find(up, "RPM", 1, true) then return T.COL_CYAN end
    if string.find(up, "D TERM", 1, true) or string.find(up, "DTERM", 1, true) or string.find(up, "FILTER", 1, true) then return T.COL_AMBER end
    if string.find(up, "NOTCH", 1, true) or string.find(up, "VTX", 1, true) or string.find(up, "OSD", 1, true) then return T.COL_PURPLE end
    if string.find(up, "YAW", 1, true) or string.find(up, "GPS", 1, true) or string.find(up, "RX", 1, true) then return T.COL_YAW end
    if string.find(up, "THROTTLE", 1, true) or string.find(up, "MOTOR", 1, true) or string.find(up, "PWM", 1, true) then return T.BF_ORANGE end
    if string.find(up, "FAILSAFE", 1, true) then return T.COL_ERR end
    if string.find(up, "BATT", 1, true) or string.find(up, "FEEDFORWARD", 1, true) or string.find(up, "PROFILE", 1, true) then return T.COL_OK end
    return T.COL_CYAN
end

local function fontPx(fontFlag)
    return gfx.fontH(fontFlag)
end

function T.fill(x, y, w, h, col)
    if w > 0 and h > 0 then
        lcd.drawFilledRectangle(x, y, w, h, col)
    end
end

function T.frame(x, y, w, h, col, thick)
    if w <= 0 or h <= 0 then return end
    lcd.drawRectangle(x, y, w, h, col)
    if thick and thick >= 2 and w > 2 and h > 2 then
        lcd.drawRectangle(x + 1, y + 1, w - 2, h - 2, col)
    end
end

function T.text(x, y, str, col, flags)
    lcd.drawText(x, y, tostring(str or ""), bit32.bor(col, flags or 0))
end

function T.card(x, y, w, h, accentCol, borderCol)
    T.fill(x, y, w, h, T.BG_CARD)
    T.frame(x, y, w, h, borderCol or T.BORDER, 1)
    if accentCol then
        T.fill(x, y + 1, 4, h - 2, accentCol)
    end
end

function T.badge(x, y, w, h, label, bgCol, txtCol, fontFlag)
    local f = fontFlag or T.FL_SML
    T.fill(x, y, w, h, bgCol)
    local ty = y + math.floor((h - fontPx(f)) / 2)
    T.text(x + math.floor(w / 2), ty, label, txtCol or T.TXT_DARK, bit32.bor(T.FL_CENTER, f))
end

function T.button(x, y, w, h, label, bgCol, borderCol, txtCol, accentCol, fontFlag, focused)
    local f = fontFlag or T.FL_BOLD
    T.fill(x, y, w, h, bgCol or T.BG_BTN)
    T.frame(x, y, w, h, focused and T.BF_ORANGE or (borderCol or T.BORDER_HI), focused and 2 or 1)
    if accentCol then
        T.fill(x + 1, y + 1, 4, h - 2, accentCol)
    end
    local ty = y + math.floor((h - fontPx(f)) / 2)
    local cx = accentCol and (x + 4 + math.floor((w - 4) / 2)) or (x + math.floor(w / 2))
    T.text(cx, ty, label, txtCol or T.TXT_MAIN, bit32.bor(T.FL_CENTER, f))
end

function T.bar(x, y, w, h, ratio, col)
    T.fill(x, y, w, h, T.BG_TRACK)
    if ratio < 0 then ratio = 0 elseif ratio > 1 then ratio = 1 end
    local fw = math.floor(w * ratio + 0.5)
    if fw < 2 and ratio > 0 then fw = 2 end
    if fw > 0 then
        T.fill(x, y, fw, h, col)
    end
end

return T
