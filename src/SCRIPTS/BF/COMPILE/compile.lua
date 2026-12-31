local i = 1

local function compile()
    local script = assert(loadScript("COMPILE/scripts.lua", "t"))(i)
    collectgarbage()
    i = i + 1
    if script then
        lcd.clear()
        lcd.drawText(2, 2, "Compiling...", SMLSIZE)
        lcd.drawText(2, 22, script, SMLSIZE)
        assert(loadScript(script, 'c'))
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
