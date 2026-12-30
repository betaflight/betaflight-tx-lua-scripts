local i = 1

local function compile()
    local script = assert(loadScript("COMPILE/scripts.lua", "t"))(i)
    collectgarbage()
    i = i + 1
    if script then
        lcd.clear()
        lcd.drawText(6, 6, "Betaflight - Compiling...", SMLSIZE)
        lcd.drawText(6, 26, script, SMLSIZE)
        assert(loadScript(script, "tc"))
        collectgarbage()
        return 0
    end
    local file = io.open("COMPILE/scripts_compiled.lua", "w")
    if file then
        io.write(file, "return true\n")
        io.close(file)
        assert(loadScript("COMPILE/scripts_compiled.lua", "tc"))
    end
    return 1
end

return compile
