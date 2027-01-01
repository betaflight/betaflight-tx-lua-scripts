-- Rate formulas of the firmware (fc/rc.c), shared by the Rates page and the
-- curves of the Touch UI. Load it only for the Rates page.

local RateCalc = {}

--- Rate limit of an axis, from the values of MSP_RC_TUNING.
--- @param values table  reply bytes
--- @param axis number   1 = roll, 2 = pitch, 3 = yaw
--- @return number|nil   deg/s, nil if the reply does not contain it
function RateCalc.limit(values, axis)
    local lo = values and values[15 + axis * 2]
    local hi = values and values[16 + axis * 2]
    return lo and hi and lo + hi * 256
end

--- Rotation rate in deg/s for a stick position from 0 to 1.
--- a, b and c are the three columns of the Rates page, as displayed.
function RateCalc.degS(rateType, stick, a, b, c, limit)
    local s = math.min(math.max(stick, 0), 1)
    local rate
    if rateType == "ACTUAL" then
        local expof = s * ((s ^ 5) * c + s * (1 - c))
        local movement = math.max(b - a, 0)
        rate = a * s + movement * expof
    elseif rateType == "QUICK" then
        local rcRate = math.max(a, 0.01)
        local maxRate = math.max(b, rcRate * 200)
        local superFactor = 1 - (rcRate * 200 / maxRate)
        local expo = (s ^ 3) * c + s * (1 - c)
        local denom = math.max(1 - (expo * superFactor), 0.01)
        rate = (s * rcRate * 200) / denom
    elseif rateType == "KISS" then
        local kissRpy = 1 - (s * math.min(b, 0.99))
        local kissExpo = ((s ^ 3) * c + s * (1 - c)) * a
        rate = (200 * kissExpo) / math.max(kissRpy, 0.01)
    elseif rateType == "RF" then
        local expo = c / 100
        local acro = b / 100
        rate = (1 + expo * (s * s - 1)) * s * a * (1 + s * acro)
    else
        local rcRate = a
        if rcRate > 2.0 then
            rcRate = rcRate + 14.54 * (rcRate - 2.0)
        end
        rate = 200 * rcRate * s * ((s ^ 3) * c + (1 - c))
        if b > 0 then
            rate = rate / math.max(1 - (s * b), 0.01)
        end
    end
    return limit and math.min(rate, limit) or rate
end

return RateCalc
