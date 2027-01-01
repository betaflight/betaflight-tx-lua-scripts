local i = 1

-- Small screens only use ui/lcd.lua. The other UI files are for colour radios,
-- and a monochrome radio does not have enough memory to compile the largest one.
local function isUnusedUi(script)
    return LCD_W < 320 and string.find(script, "/ui/", 1, true) and not string.find(script, "/ui/lcd.lua", 1, true)
end

local function compile()
    local script = assert(loadScript("COMPILE/scripts.lua", "t"))(i)
    collectgarbage()
    i = i + 1
    if script then
        lcd.clear()
        lcd.drawText(2, 2, "Compiling...", SMLSIZE)
        lcd.drawText(2, 22, script, SMLSIZE)
        if not isUnusedUi(script) then
            assert(loadScript(script, 'c'))
        end
        collectgarbage()
        return 0
    end
    local file = assert(io.open("COMPILE/scripts_compiled.lua", "w"))
    assert(io.write(file, "return true"))
    io.close(file)
    assert(loadScript("COMPILE/scripts_compiled.lua", "c"))
    return 1
end

return compile
