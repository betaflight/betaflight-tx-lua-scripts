local template = assert(loadScript(radio.template))()
local margin = template.margin
local indent = template.indent
local lineSpacing = template.lineSpacing
local tableSpacing = template.tableSpacing
local sp = template.listSpacing.field
local yMinLim = radio.yMinLimit
local x = margin
local y = yMinLim - lineSpacing
local inc = { x = function(val) x = x + val return x end, y = function(val) y = y + val return y end }
local labels = {}
local fields = {}

-- Monochrome radios get a fourth column with the rate at full stick. Older
-- firmware does not send the rates type, so the formula is not known there.
local showMaxRate = apiVersion >= 1.43 and not radio.highRes
local cols = { tableSpacing.col, tableSpacing.col, tableSpacing.col, tableSpacing.col }
if showMaxRate and LCD_W < 160 then
    cols = { 24, 28, 29, 24 }
end

if apiVersion >= 1.16 then
    y = yMinLim - tableSpacing.header

    labels[#labels + 1] = { t = "",      x = x, y = inc.y(tableSpacing.header) }
    labels[#labels + 1] = { t = "",      x = x, y = inc.y(tableSpacing.header) }
    labels[#labels + 1] = { t = "ROLL",  x = x, y = inc.y(tableSpacing.row) }
    labels[#labels + 1] = { t = "PITCH", x = x, y = inc.y(tableSpacing.row) }
    labels[#labels + 1] = { t = "YAW",   x = x, y = inc.y(tableSpacing.row) }

    x = x + cols[1]
    y = yMinLim - tableSpacing.header

    labels[#labels + 1] = { t = "RC",    x = x, y = inc.y(tableSpacing.header) }
    labels[#labels + 1] = { t = "Rate",  x = x, y = inc.y(tableSpacing.header) }
    if apiVersion >= 1.37 then
        fields[#fields + 1] = {          x = x, y = inc.y(tableSpacing.row), min = 0, max = 255, vals = { 1 }, scale = 100 }
        fields[#fields + 1] = {          x = x, y = inc.y(tableSpacing.row), min = 0, max = 255, vals = { 13 }, scale = 100 }
    else
        fields[#fields + 1] = {          x = x, y = inc.y(tableSpacing.row*1.5), min = 0, max = 255, vals = { 1 }, scale = 100 }
        inc.y(tableSpacing.row*0.5)
    end
    fields[#fields + 1] = {              x = x, y = inc.y(tableSpacing.row), min = 0, max = 255, vals = { 12 }, scale = 100 }

    x = x + cols[2]
    y = yMinLim - tableSpacing.header

    labels[#labels + 1] = { t = "Super", x = x, y = inc.y(tableSpacing.header) }
    labels[#labels + 1] = { t = "Rate",  x = x, y = inc.y(tableSpacing.header) }
    fields[#fields + 1] = {              x = x, y = inc.y(tableSpacing.row), min = 0, max = 100, vals = { 3 }, scale = 100 }
    fields[#fields + 1] = {              x = x, y = inc.y(tableSpacing.row), min = 0, max = 100, vals = { 4 }, scale = 100 }
    fields[#fields + 1] = {              x = x, y = inc.y(tableSpacing.row), min = 0, max = 255, vals = { 5 }, scale = 100 }

    x = x + cols[3]
    y = yMinLim - tableSpacing.header

    labels[#labels + 1] = { t = "RC",    x = x, y = inc.y(tableSpacing.header) }
    labels[#labels + 1] = { t = "Expo",  x = x, y = inc.y(tableSpacing.header) }
    if apiVersion >= 1.37 then
        fields[#fields + 1] = {          x = x, y = inc.y(tableSpacing.row), min = 0, max = 100, vals = { 2 }, scale = 100 }
        fields[#fields + 1] = {          x = x, y = inc.y(tableSpacing.row), min = 0, max = 100, vals = { 14 }, scale = 100 }
    else
        fields[#fields + 1] = {          x = x, y = inc.y(tableSpacing.row*1.5), min = 0, max = 100, vals = { 2 }, scale = 100 }
        inc.y(tableSpacing.row*0.5)
    end    
    fields[#fields + 1] = {              x = x, y = inc.y(tableSpacing.row), min = 0, max = 100, vals = { 11 }, scale = 100 }
    
    x = margin
    inc.y(lineSpacing*0.4)
end

if apiVersion >= 1.43 then
    fields[#fields + 1] = { t = "Rates Type",     x = x,          y = inc.y(lineSpacing), sp = x + sp, min = 0, max = 4, vals = { 23 }, table = { [0] = "BF", "RF", "KISS", "ACTUAL", "QUICK"}, postEdit = function(self) self.updateRatesType(self, true) end }
end

if apiVersion >= 1.16 then
    labels[#labels + 1] = { t = "Throttle",       x = x,          y = inc.y(lineSpacing) }
    fields[#fields + 1] = { t = "Mid",            x = x + indent, y = inc.y(lineSpacing), sp = x + sp, min = 0, max = 100, vals = { 7 }, scale = 100 }
    if apiVersion >= 1.47 then
        fields[#fields + 1] = { t = "Hover Point", x = x + indent, y = inc.y(lineSpacing), sp = x + sp, min = 0, max = 100, vals = { 24 }, scale = 100 }
    end
    fields[#fields + 1] = { t = "Expo",           x = x + indent, y = inc.y(lineSpacing), sp = x + sp, min = 0, max = 100, vals = { 8 }, scale = 100 }
    if apiVersion >= 1.41 then
        fields[#fields + 1] = { t = "Limit Type", x = x + indent, y = inc.y(lineSpacing), sp = x + sp, min = 0, max = 2, vals = { 15 }, table = { [0] = "OFF", "SCALE", "CLIP" } }
        fields[#fields + 1] = { t = "Limit %",    x = x + indent, y = inc.y(lineSpacing), sp = x + sp, min = 25, max = 100, vals = { 16 } }
    end
end

if apiVersion >= 1.16 and apiVersion <= 1.44 then
    labels[#labels + 1] = { t = "TPA",            x = x,          y = inc.y(lineSpacing) }
    fields[#fields + 1] = { t = "Rate",           x = x + indent, y = inc.y(lineSpacing), sp = x + sp, min = 0, max = 100, vals = { 6 } , scale = 100 }
    fields[#fields + 1] = { t = "Breakpoint",     x = x + indent, y = inc.y(lineSpacing), sp = x + sp, min = 1000, max = 2000, vals = { 9, 10 } }
end

if showMaxRate then
    local calc = assert(loadScript("rate_calc.lua"))()
    local maxRates = {}

    x = margin + cols[1] + cols[2] + cols[3] + cols[4]
    y = yMinLim - tableSpacing.header

    labels[#labels + 1] = { t = "Max",            x = x,          y = inc.y(tableSpacing.header) }
    labels[#labels + 1] = { t = "dps",            x = x,          y = inc.y(tableSpacing.header) }
    for axis = 1, 3 do
        maxRates[axis] = { t = "",                x = x,          y = inc.y(tableSpacing.row) }
        labels[#labels + 1] = maxRates[axis]
    end

    -- upd runs on every redraw, so the column follows the value being edited
    fields[1].upd = function(self)
        for axis = 1, 3 do
            local a, b, c = self.fields[axis].value, self.fields[axis + 3].value, self.fields[axis + 6].value
            if self.ratesType and a and b and c then
                maxRates[axis].t = math.floor(calc.degS(self.ratesType, 1, a, b, c, calc.limit(self.values, axis)) + 0.5)
            end
        end
    end
end

return {
    read        = 111, -- MSP_RC_TUNING
    write       = 204, -- MSP_SET_RC_TUNING
    title       = "Rates",
    reboot      = false,
    eepromWrite = true,
    minBytes    = 12,
    labels      = labels,
    fields      = fields,
    ratesType,
    getRatesType = function(self)
        for i = 1, #self.fields do
            if self.fields[i].vals and self.fields[i].vals[1] == 23 then
                return self.fields[i].table[self.fields[i].value]
            end
        end
    end,
    updateRatesType = function(self, applyDefaults)
        local ratesTable = assert(loadScript("RATETABLES/"..self.getRatesType(self)..".lua"))()
        for i = 1, #ratesTable.labels do
            self.labels[i].t = ratesTable.labels[i]
        end
        for i = 1, #ratesTable.fields do
            for k, v in pairs(ratesTable.fields[i]) do
                self.fields[i][k] = v
            end
        end
        if applyDefaults and self.ratesType ~= self.getRatesType(self) then
            for i = 1, #ratesTable.defaults do
                local f = self.fields[i]
                f.value = ratesTable.defaults[i]
                for idx=1, #f.vals do
                    self.values[f.vals[idx]] = bit32.rshift(math.floor(f.value*(f.scale or 1) + 0.5), (idx-1)*8)
                end
            end
        else
            for i = 1, 9 do
                local f = self.fields[i]
                f.value = 0
                for idx=1, #f.vals do
                    local raw_val = self.values[f.vals[idx]] or 0
                    raw_val = bit32.lshift(raw_val, (idx-1)*8)
                    f.value = bit32.bor(f.value, raw_val)
                end
                f.value = f.value/(f.scale or 1)
            end
        end
        self.ratesType = self.getRatesType(self)
    end,
    postLoad = function(self)
        if apiVersion >= 1.43 then
            self.updateRatesType(self)
        end
    end,     
}
