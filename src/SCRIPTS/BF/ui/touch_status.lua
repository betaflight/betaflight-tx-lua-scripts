-- Touch UI dashboard telemetry, sequential MSP polling, and dirty tracking.
-- Loaded only by ui/touch_cfg.lua so monochrome (128x64) and LVGL radios do not
-- pay its memory cost.

local Controller = ...
local status = Controller.status

local Status = {}

local MSP_FC_VERSION = 3
local MSP_ATTITUDE   = 108
local MSP_STATUS_EX  = 150

-- Wait for a reply or timeout before issuing another dashboard MSP request so
-- multi-frame replies (e.g. MSP_STATUS_EX over S.Port or GHST) are never cut off.
local POLL_TIMEOUT = 80
local pendingCmd = nil
local pendingTS = 0

-- Live FC status (MSP_STATUS_EX)
Status.fcStatus = {
    loaded = false,
    cycleTime = 0,
    i2cErrors = 0,
    sensors = 0,
    armed = false,
    pidProfile = 1,
    pidProfileCount = 3,
    cpuLoad = 0,
    rateProfile = 1,
    lastPollTS = 0,
    lastRxTS = 0,
}

-- Exact FC firmware version (MSP_FC_VERSION)
Status.fcVersion = {
    loaded = false,
    major = 0,
    minor = 0,
    patch = 0,
    str = nil,
    lastPollTS = 0,
}

-- Live 3D attitude (MSP_ATTITUDE)
Status.attitude = {
    roll = 0,
    pitch = 0,
    yaw = 0,
    yawOffset = 0,
    loaded = false,
    lastPollTS = 0,
    lastRxTS = 0,
}

local attSensorCache = nil
local boardInfoCache = nil
local boardInfoChecked = false

-- Clean snapshots for unsaved-changes tracking and VTX-safe Reset
local cleanValues = {}
local cleanPageRef = nil
local cleanPageSnap = nil

-- ============================================================================
-- Page snapshot & unsaved-changes tracking
-- ============================================================================

function Status.snapshotPageState(Page)
    if not Page then
        return nil
    end
    local snap = {
        page = Page,
        values = nil,
        fieldValues = {},
        prevBandVal = Page.prevBandVal,
        prevChanVal = Page.prevChanVal,
        prevFreqVal = Page.prevFreqVal,
        lastFreqUpdTS = Page.lastFreqUpdTS,
        freqModCounter = Page.freqModCounter,
    }
    if Page.values then
        snap.values = {}
        for k, v in pairs(Page.values) do
            snap.values[k] = v
        end
    end
    if Page.fields then
        for i = 1, #Page.fields do
            snap.fieldValues[i] = Page.fields[i].value
        end
    end
    return snap
end

function Status.restorePageState(snap)
    local Page = Controller.Page
    if not snap or not Page or Page ~= snap.page then
        return
    end
    if snap.values and Page.values then
        for k in pairs(Page.values) do
            Page.values[k] = nil
        end
        for k, v in pairs(snap.values) do
            Page.values[k] = v
        end
    end
    if Page.fields then
        for i = 1, #Page.fields do
            if snap.fieldValues[i] ~= nil then
                Page.fields[i].value = snap.fieldValues[i]
            end
        end
    end
    if snap.prevBandVal ~= nil then Page.prevBandVal = snap.prevBandVal end
    if snap.prevChanVal ~= nil then Page.prevChanVal = snap.prevChanVal end
    if snap.prevFreqVal ~= nil then Page.prevFreqVal = snap.prevFreqVal end
    if snap.lastFreqUpdTS ~= nil then Page.lastFreqUpdTS = snap.lastFreqUpdTS end
    if snap.freqModCounter ~= nil then Page.freqModCounter = snap.freqModCounter end
end

local function clearDirtyTracking()
    cleanValues = {}
    cleanPageRef = nil
    cleanPageSnap = nil
end

function Status.snapshotClean(Page)
    Page = Page or Controller.Page
    cleanValues = {}
    cleanPageRef = Page
    cleanPageSnap = nil
    if not Page or not Page.fields then
        return
    end
    for i = 1, #Page.fields do
        cleanValues[i] = Page.fields[i].value
    end
    cleanPageSnap = Status.snapshotPageState(Page)
end

-- Restores the loaded values of the open page
function Status.discardChanges()
    Status.restorePageState(cleanPageSnap)
end

function Status.getCleanValue(f)
    local Page = Controller.Page
    if not Page or Page ~= cleanPageRef or not Page.fields then
        return nil
    end
    for i = 1, #Page.fields do
        if Page.fields[i] == f then
            return cleanValues[i]
        end
    end
    return nil
end

-- Restores a field to its loaded value. On VTX Band/Channel/Frequency, restores
-- the coupled band/channel/frequency slots and prev* trackers together so a
-- multi-step frequency change resets cleanly to the loaded channel.
function Status.resetField(f)
    local Page = Controller.Page
    if not Page or Page ~= cleanPageRef or not Controller.isFieldEditable(f) then
        return
    end
    if Page.title == "VTX" and cleanPageSnap and Page.fields and Page.values then
        local isFreqGroup = (f == Page.fields[1] or f == Page.fields[2] or f == Page.fields[6])
        if isFreqGroup then
            if cleanPageSnap.values then
                Page.values[2] = cleanPageSnap.values[2]
                Page.values[3] = cleanPageSnap.values[3]
                Page.values[6] = cleanPageSnap.values[6]
            end
            if Page.fields[1] and cleanPageSnap.fieldValues[1] ~= nil then
                Page.fields[1].value = cleanPageSnap.fieldValues[1]
            end
            if Page.fields[2] and cleanPageSnap.fieldValues[2] ~= nil then
                Page.fields[2].value = cleanPageSnap.fieldValues[2]
            end
            if Page.fields[6] and cleanPageSnap.fieldValues[6] ~= nil then
                Page.fields[6].value = cleanPageSnap.fieldValues[6]
            end
            if cleanPageSnap.prevBandVal ~= nil then Page.prevBandVal = cleanPageSnap.prevBandVal end
            if cleanPageSnap.prevChanVal ~= nil then Page.prevChanVal = cleanPageSnap.prevChanVal end
            if cleanPageSnap.prevFreqVal ~= nil then Page.prevFreqVal = cleanPageSnap.prevFreqVal end
            if cleanPageSnap.lastFreqUpdTS ~= nil then Page.lastFreqUpdTS = cleanPageSnap.lastFreqUpdTS end
            if cleanPageSnap.freqModCounter ~= nil then Page.freqModCounter = cleanPageSnap.freqModCounter end
            Controller.postEdit(f)
            return
        end
    end
    local clean = Status.getCleanValue(f)
    if clean ~= nil then
        Controller.setFieldValue(f, clean)
        Controller.postEdit(f)
    end
end

function Status.isFieldDirty(f)
    local Page = Controller.Page
    if not Page or Page ~= cleanPageRef or not Page.values or not Page.write then
        return false
    end
    if Page.title == "OSD Elements" and Page.fields[1] == f then
        return false
    end
    if f.ro or not f.vals then
        return false
    end
    for i = 1, #Page.fields do
        if Page.fields[i] == f then
            return cleanValues[i] ~= nil and f.value ~= cleanValues[i]
        end
    end
    return false
end

function Status.dirtyCount()
    local Page = Controller.Page
    if not Page or Page ~= cleanPageRef or not Page.values or not Page.write then
        return 0
    end
    local count = 0
    local startIdx = (Page.title == "OSD Elements") and 2 or 1
    for i = startIdx, #Page.fields do
        local f = Page.fields[i]
        if not f.ro and f.vals and cleanValues[i] ~= nil and f.value ~= cleanValues[i] then
            count = count + 1
        end
    end
    return count
end

function Status.isPageDirty()
    return Status.dirtyCount() > 0
end

-- ============================================================================
-- Firmware version, board info & live attitude
-- ============================================================================

function Status.firmwareVersionText()
    local fv = Status.fcVersion
    if fv.loaded and fv.str then
        return fv.str
    end
    local v = apiVersion or 0
    if v >= 1.49 then return "2026.12" end
    if v >= 1.48 then return "2026.6" end
    if v >= 1.47 then return "2025.12" end
    if v >= 1.46 then return "4.5" end
    if v >= 1.45 then return "4.4" end
    if v >= 1.44 then return "4.3" end
    if v >= 1.43 then return "4.2" end
    return nil
end

function Status.firmwareLabel()
    local ver = Status.firmwareVersionText()
    if ver then
        return "Betaflight " .. ver
    end
    local v = apiVersion or 0
    if v > 0 then
        return string.format("API %.2f", v)
    end
    return "Betaflight"
end

function Status.firmwareShort()
    local ver = Status.firmwareVersionText()
    if ver then
        return "BF " .. ver
    end
    return string.format("API %.2f", apiVersion or 0)
end

function Status.getBoardInfo()
    if boardInfoChecked or not mcuId then
        return boardInfoCache
    end
    boardInfoChecked = true
    local chunk = loadScript("BOARD_INFO/" .. tostring(mcuId) .. ".lua")
    if chunk then
        local ok, data = pcall(chunk)
        if ok and type(data) == "table" then
            boardInfoCache = data
        end
    end
    return boardInfoCache
end

function Status.resetYawOffset()
    local _, _, rawYaw = Status.getAttitude(true)
    Status.attitude.yawOffset = rawYaw or 0
end

local function readTelemAttitude()
    if not getFieldInfo or not getValue then
        return nil
    end
    if attSensorCache == nil then
        local rInfo = getFieldInfo("Roll")
        local pInfo = getFieldInfo("Ptch")
        local yInfo = getFieldInfo("Yaw")
        attSensorCache = {
            r = rInfo and rInfo.id or false,
            p = pInfo and pInfo.id or false,
            y = yInfo and yInfo.id or false,
        }
    end
    if not attSensorCache.r or not attSensorCache.p then
        return nil
    end
    local rv = getValue(attSensorCache.r)
    local pv = getValue(attSensorCache.p)
    local yv = attSensorCache.y and getValue(attSensorCache.y) or 0
    if type(rv) ~= "number" or type(pv) ~= "number" then
        return nil
    end
    -- EdgeTX CRSF attitude sensors are in radians
    return rv * 57.29578, pv * 57.29578, (type(yv) == "number" and yv * 57.29578 or 0)
end

-- Returns rollDeg, pitchDeg, yawDeg, sourceTag ("MSP" | "TEL" | "WAIT")
function Status.getAttitude(rawYawMode)
    local att = Status.attitude
    local off = rawYawMode and 0 or (att.yawOffset or 0)
    if att.loaded and (getTime() - att.lastRxTS) < 200 then
        return att.roll, att.pitch, att.yaw - off, "MSP"
    end
    if Controller.hasTelemetry() then
        local tr, tp, ty = readTelemAttitude()
        if tr ~= nil then
            return tr, tp, ty - off, "TEL"
        end
    end
    return att.roll, att.pitch, att.yaw - off, att.loaded and "MSP" or "WAIT"
end

-- True when MSP_STATUS_EX has been received recently over an active link
function Status.isStatusFresh()
    local st = Status.fcStatus
    if not Controller.hasTelemetry() or not st.loaded or not st.lastRxTS or st.lastRxTS <= 0 then
        return false
    end
    return (getTime() - st.lastRxTS) < 400
end

-- True only when FC status is fresh, telemetry is active, and craft is disarmed
function Status.isArmedKnownSafe()
    return Status.isStatusFresh() and not Status.fcStatus.armed
end

-- Drops any in-flight dashboard/armed poll so a page read or save starts immediately
function Status.cancelPendingPoll()
    if pendingCmd ~= nil then
        pendingCmd = nil
        mspClearTxQ()
    end
end

-- ============================================================================
-- Sequential MSP polling (waits for reply or timeout before next request)
-- ============================================================================

local function canSendPoll(now)
    if Controller.isBusy() or not Controller.hasTelemetry() then
        return false
    end
    if pendingCmd ~= nil then
        if (now - pendingTS) < POLL_TIMEOUT then
            return false
        end
        pendingCmd = nil
    end
    return true
end

local function sendPoll(cmd, now)
    pendingCmd = cmd
    pendingTS = now
    protocol.mspRead(cmd)
end

function Status.pollArmedStatus()
    if Controller.state ~= status.mainMenu and Controller.state ~= status.pages and Controller.state ~= status.confirm then
        return
    end
    local now = getTime()
    if not canSendPoll(now) then
        return
    end
    local st = Status.fcStatus
    if st.lastPollTS == 0 or (now - st.lastPollTS) >= 150 then
        st.lastPollTS = now
        sendPoll(MSP_STATUS_EX, now)
    end
end

function Status.pollDashboardStatus()
    if Controller.state ~= status.mainMenu or Controller.Page ~= nil then
        return
    end
    local now = getTime()
    if not canSendPoll(now) then
        return
    end
    local fv = Status.fcVersion
    local st = Status.fcStatus
    local att = Status.attitude
    if not fv.loaded and (fv.lastPollTS == 0 or (now - fv.lastPollTS) >= 60) then
        fv.lastPollTS = now
        sendPoll(MSP_FC_VERSION, now)
    elseif st.lastPollTS == 0 or (now - st.lastPollTS) >= 150 then
        st.lastPollTS = now
        sendPoll(MSP_STATUS_EX, now)
    elseif att.lastPollTS == 0 or (now - att.lastPollTS) >= 12 then
        att.lastPollTS = now
        sendPoll(MSP_ATTITUDE, now)
    end
end

-- ============================================================================
-- MSP reply parsers & Controller hook registration
-- ============================================================================

local function parseFcVersion(rx_buf)
    if #rx_buf < 3 then return end
    local fv = Status.fcVersion
    local maj = rx_buf[1] or 0
    local min = rx_buf[2] or 0
    local pat = rx_buf[3] or 0
    -- Betaflight CalVer (2025.12+, 2026.x+) encodes major as (year - 2000)
    if maj >= 25 then
        maj = maj + 2000
    end
    fv.major  = maj
    fv.minor  = min
    fv.patch  = pat
    fv.str    = string.format("%d.%d.%d", maj, min, pat)
    fv.loaded = true
end

local function readS16(buf, idx)
    local v = bit32.bor(buf[idx] or 0, bit32.lshift(buf[idx + 1] or 0, 8))
    if v >= 32768 then v = v - 65536 end
    return v
end

local function parseAttitude(rx_buf)
    if #rx_buf < 6 then return end
    local att = Status.attitude
    att.roll     = readS16(rx_buf, 1) / 10.0
    att.pitch    = readS16(rx_buf, 3) / 10.0
    att.yaw      = readS16(rx_buf, 5)
    att.loaded   = true
    att.lastRxTS = getTime()
end

local function parseStatusEx(rx_buf)
    if #rx_buf < 15 then return end
    local st = Status.fcStatus
    st.cycleTime       = bit32.bor(rx_buf[1] or 0, bit32.lshift(rx_buf[2] or 0, 8))
    st.i2cErrors       = bit32.bor(rx_buf[3] or 0, bit32.lshift(rx_buf[4] or 0, 8))
    st.sensors         = bit32.bor(rx_buf[5] or 0, bit32.lshift(rx_buf[6] or 0, 8))
    st.armed           = bit32.btest(rx_buf[7] or 0, 1)
    st.pidProfile      = (rx_buf[11] or 0) + 1
    st.cpuLoad         = bit32.bor(rx_buf[12] or 0, bit32.lshift(rx_buf[13] or 0, 8))
    st.pidProfileCount = rx_buf[14] or 3
    st.rateProfile     = (rx_buf[15] or 0) + 1
    st.loaded          = true
    st.lastRxTS        = getTime()
end

Controller.setMspListener(function(cmd, rx_buf, err)
    if pendingCmd ~= nil and cmd == pendingCmd then
        pendingCmd = nil
    end
    if cmd == MSP_FC_VERSION then
        if rx_buf and not err then
            parseFcVersion(rx_buf)
        end
        return true
    end
    if cmd == MSP_ATTITUDE then
        if rx_buf and not err then
            parseAttitude(rx_buf)
        end
        return true
    end
    if cmd == MSP_STATUS_EX then
        if rx_buf and not err then
            parseStatusEx(rx_buf)
        end
        -- Let Profiles page (read == MSP_STATUS_EX) receive its initial load,
        -- but never let a background status poll overwrite loaded/unsaved values.
        local Page = Controller.Page
        if Page and Page.read == MSP_STATUS_EX and Page.values == nil then
            return false
        end
        return true
    end
    return false
end)

Controller.setEventListener(function(ev, Page)
    if ev == "reload" or ev == "refreshValues" then
        clearDirtyTracking()
        Status.cancelPendingPoll()
    elseif ev == "reboot" then
        Status.fcVersion.loaded = false
        Status.fcVersion.str = nil
        Status.fcVersion.lastPollTS = 0
        Status.fcStatus.loaded = false
        Status.fcStatus.lastRxTS = 0
        Status.fcStatus.lastPollTS = 0
        pendingCmd = nil
    elseif ev == "confirmAccept" then
        boardInfoChecked = false
        boardInfoCache = nil
        pendingCmd = nil
    elseif ev == "pageLoaded" and Page then
        -- Initialize derived tables (e.g. pwm.lua kHz tables, vtx.lua powerTable)
        if Page.fields and Page.values then
            for i = 1, #Page.fields do
                local f = Page.fields[i]
                if f.upd then
                    f.upd(Page)
                end
            end
        end
        Status.snapshotClean(Page)
    end
end)

return Status
