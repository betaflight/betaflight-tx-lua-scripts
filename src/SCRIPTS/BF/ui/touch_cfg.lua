-- Betaflight Configurator-Style Touch + Rotary UI (multi-resolution colour LCD)
-- Live 3D Drone (Gyro/Acc check) + Inline Draggable Sliders for PIDs & Filters
local loader = assert(loadScript("loader.lua"))()

local Controller = loader("controller.lua")
local Status     = loader("ui/touch_status.lua", Controller)
local T          = loader("ui/theme.lua")
local Graphs     = loader("ui/graphs_lcd.lua")
local Drone3D    = loader("ui/drone3d.lua")
local status     = Controller.status

local UI = {}

-- UI state
local activeCat = "dash"
local sliderScope = "pid"    -- "pid" | "filter" when viewing Simplified Tuning
local scrollY = 0
local maxScroll = 0
local hitBoxes = {}          -- Interactive targets registered each frame
local focusIdx = 0           -- Rotary wheel focus index (0 = touch mode)
local menuOpen = false
local editField = nil        -- Active bottom precision editor field
local editMeta = nil         -- { title, color, mode = "num" | "choice" }
local editOrigVal = nil      -- Value before opening editor
local editSnapshot = nil     -- Full page + VTX prev* snapshot taken when editor opens
local choicePage = 1         -- Current page in multi-page choice picker

-- Optional radio stick navigation (OFF by default; uses Pitch/Roll only, never Yaw or Throttle)
local stickNavEnabled = false
local function loadStickNavPref()
    local f = io.open("/SCRIPTS/BF/sticknav.cfg", "r")
    local v = f and io.read(f, 1)
    if f then io.close(f) end
    stickNavEnabled = (v == "1")
end
local function saveStickNavPref(enabled)
    stickNavEnabled = enabled and true or false
    local f = io.open("/SCRIPTS/BF/sticknav.cfg", "w")
    if f then
        io.write(f, stickNavEnabled and "1" or "0")
        io.close(f)
    end
end
loadStickNavPref()
local STICK_TH      = 550    -- Activation threshold (out of +-1024)
local STICK_REL     = 240    -- Center release hysteresis
local STICK_FAST    = 880    -- Full deflection for faster numeric repeat
local STICK_DELAY   = 28     -- Initial repeat delay (280 ms)
local STICK_REPEAT  = 11     -- Repeat cadence (110 ms)
local STICK_FAST_RP = 5      -- Fast repeat in numeric editor (50 ms)
local stickIds      = nil
local stickInitTS   = nil
local stickAxes     = {
    ele = { dir = 0, nextTS = 0, locked = false },
    ail = { dir = 0, nextTS = 0, locked = false },
    rud = { dir = 0, nextTS = 0, locked = false },
}

local function lockAllSticks()
    stickAxes.ele.locked = true
    stickAxes.ail.locked = true
    stickAxes.rud.locked = true
end

local stickBlockedByThr = false
local wasConfirmState = false

local function readStick(name)
    if stickIds == nil then
        stickIds = {}
        if getFieldInfo then
            local axes = { "ele", "ail", "rud", "thr" }
            for i = 1, 4 do
                local info = getFieldInfo(axes[i])
                stickIds[axes[i]] = info and info.id or false
            end
        end
    end
    local id = stickIds[name]
    local ok, v
    if id and id ~= false then
        ok, v = pcall(getValue, id)
    else
        ok, v = pcall(getValue, name)
    end
    return (ok and type(v) == "number") and v or 0
end

local function pollStickAxis(name, allowRepeat, fastRepeat)
    local st = stickAxes[name]
    local val = readStick(name)
    local absV = math.abs(val)
    if absV < STICK_REL then
        st.dir = 0
        st.nextTS = 0
        st.locked = false
        return 0
    end
    if st.locked then
        return 0
    end
    local dir = (val > STICK_TH) and 1 or ((val < -STICK_TH) and -1 or 0)
    if dir == 0 then
        return 0
    end
    local now = getTime()
    if st.dir ~= dir then
        st.dir = dir
        if allowRepeat then
            st.nextTS = now + STICK_DELAY
        else
            st.locked = true
        end
        return dir
    elseif allowRepeat and now >= st.nextTS then
        local fast = fastRepeat and (absV >= STICK_FAST)
        st.nextTS = now + (fast and STICK_FAST_RP or STICK_REPEAT)
        return dir
    end
    return 0
end
local pendingNav = nil       -- Callback waiting for unsaved-changes confirmation
local pendingConfirm = nil   -- { title, label, detail, color, okText, onOk, onCancel }
local shouldExit = false

-- Touch tracking + active inline slider drag state
local dragActive = false
local dragStartX = 0
local dragStartY = 0
local dragLastY = 0
local dragMoved = false
local tapHandled = false
local lastTouchX = 0
local lastTouchY = 0
local activeSlider = nil     -- { field, x, w, minV, maxV, isInline, title, color, unit }
local activeSliderOrigVal = nil
local activeSliderSnap = nil
local contentClipTop = 38
local contentClipBottom = 320

-- Cached rows for current page
local cachedPageRef = nil
local cachedRows = nil

-- ============================================================================
-- Helpers & field classification
-- ============================================================================

local function isEmptyRange(f)
    return (f.max or 255) < (f.min or 0)
end

local function isDenseTable(f)
    if not f.table or (f.scale or 1) ~= 1 or isEmptyRange(f) then
        return false
    end
    for i = f.min or 0, f.max or 255 do
        if f.table[i] == nil then
            return false
        end
    end
    return true
end

local function isToggle(f)
    return isDenseTable(f) and (f.min or 0) == 0 and f.max == 1
end

local function isNumericSliderField(f)
    return f ~= nil and not f.ro and f.vals ~= nil and not isEmptyRange(f) and not isDenseTable(f)
end

local function decimalsOf(scale)
    local d = 0
    while scale > 1 do
        scale = scale / 10
        d = d + 1
    end
    return d
end

local function formatValForField(f, v)
    if v == nil then return "---" end
    if f.table and f.table[v] ~= nil then
        return tostring(f.table[v])
    end
    local scale = f.scale or 1
    if scale > 1 then
        return string.format("%." .. decimalsOf(scale) .. "f", v)
    end
    if type(v) == "number" then
        return tostring(math.floor(v + 0.5))
    end
    return tostring(v)
end

local function formatFieldValue(f)
    return formatValForField(f, f.value)
end

local function pageReady(Page)
    return Page ~= nil and (Page.read == nil or Page.values ~= nil)
end

local function readBatteryText()
    if not getValue then return "---" end
    local ok, v = pcall(getValue, "RxBt")
    if ok and type(v) == "number" and v > 0.5 then
        return string.format("%.2fV", v)
    end
    ok, v = pcall(getValue, "VFAS")
    if ok and type(v) == "number" and v > 0.5 then
        return string.format("%.2fV", v)
    end
    return "---"
end

-- Practical slider bounds (keeps 0..16000 Hz filter cutoffs super smooth in 0..1000 Hz)
local function sliderBounds(f)
    local scale = f.scale or 1
    local minV = (f.min or 0) / scale
    local maxV = (f.max or 255) / scale
    local curV = f.value or minV
    if maxV > 2000 and curV <= 1000 then
        maxV = 1000
    end
    return minV, maxV
end

local function applySliderAtX(s, tx)
    local r = (tx - s.x) / math.max(s.w, 1)
    if r < 0 then r = 0 elseif r > 1 then r = 1 end
    local rawVal = s.minV + r * (s.maxV - s.minV)
    -- Snap filter Hz cutoffs to 5 Hz increments for crisp tuning
    if s.snap and s.snap > 1 then
        rawVal = math.floor(rawVal / s.snap + 0.5) * s.snap
    end
    Controller.setFieldValue(s.field, rawVal)
end

local function addHit(x, y, w, h, fn, layer, focusable, sliderCfg)
    hitBoxes[#hitBoxes + 1] = {
        x = x, y = y, w = w, h = h,
        fn = fn,
        layer = layer or 1,
        focusable = (focusable ~= false),
        sliderCfg = sliderCfg,
    }
end

local function findHit(tx, ty, minLayer)
    local best = nil
    local floor = minLayer or 1
    for i = #hitBoxes, 1, -1 do
        local b = hitBoxes[i]
        if b.layer >= floor and tx >= b.x and tx <= (b.x + b.w) and ty >= b.y and ty <= (b.y + b.h) then
            if not best or b.layer > best.layer then
                best = b
            end
        end
    end
    return best
end

local function dispatchTap(tx, ty, minLayer)
    local best = findHit(tx, ty, minLayer)
    if best and best.fn then
        focusIdx = 0
        best.fn(tx, ty)
        return true, best
    end
    return false, nil
end

local function focusOrder(b)
    if b.layer >= 4 then return 0 end
    if b.layer == 2 and b.x < T.SIDEBAR_W then return 1 end
    if b.layer == 2 and b.y < T.H - T.FOOTER_H then return 2 end
    if b.layer == 1 then return 3 end
    return 4
end

local function focusableList()
    local minL = 1
    if menuOpen then
        minL = 9
    elseif pendingConfirm then
        minL = 6
    elseif pendingNav or Controller.state == status.confirm then
        minL = 5
    elseif editField then
        minL = 4
    end
    local list = {}
    for i = 1, #hitBoxes do
        local b = hitBoxes[i]
        if b.focusable and b.layer >= minL and not b.sliderCfg then
            list[#list + 1] = b
        end
    end
    if minL == 1 and #list > 1 then
        table.sort(list, function(a, b)
            local oa, ob = focusOrder(a), focusOrder(b)
            if oa ~= ob then return oa < ob end
            if a.y ~= b.y then return a.y < b.y end
            return a.x < b.x
        end)
    end
    return list
end

-- ============================================================================
-- Categories & Navigation (Betaflight Configurator PC structure)
-- ============================================================================

local CATEGORY_DEFS = {
    { id = "dash",     label = "Setup 3D", color = T.BF_ORANGE },
    { id = "pids",     label = "PIDs",     color = T.COL_ROLL  },
    { id = "rates",    label = "Rates",    color = T.COL_CYAN  },
    { id = "filters",  label = "Filters",  color = T.COL_AMBER },
    { id = "profiles", label = "Profiles",  color = T.COL_OK    },
    { id = "vtx",      label = "VTX/OSD",  color = T.COL_PURPLE },
    { id = "sys",      label = "System",  color = T.COL_YAW   },
    { id = "tools",    label = "Tools",   color = T.COL_SLATE },
}

local SHORT_TITLES = {
    ["PIDs 1"]             = "PID 1",
    ["PIDs 2"]             = "PID 2",
    ["Advanced PIDs"]      = "Adv",
    ["Simplified Tuning"]  = "Sliders",
    ["Filters 1"]          = "Filt. 1",
    ["Filters 2"]          = "Filt. 2",
    ["VTX Settings"]       = "VTX",
    ["OSD Elements"]       = "OSD",
    ["System / Motor"]     = "Motor",
    ["Battery"]            = "Batt",
    ["Receiver"]           = "RX",
    ["Failsafe"]           = "Failsafe",
    ["GPS Rescue"]         = "GPS",
    ["GPS PIDs"]           = "GPS PID",
    ["Trim Accelerometer"] = "Acc",
    ["Blackbox"]           = "BBox",
    ["Profiles"]           = "Profiles",
    ["Rates"]              = "Rates",
}

local function findPageByTitle(title)
    if not Controller.PageFiles then return nil end
    for i = 1, #Controller.PageFiles do
        if Controller.PageFiles[i].title == title then
            return i
        end
    end
    return nil
end

local function categoryOfTitle(title)
    if title == "Simplified Tuning" then
        return (sliderScope == "filter") and "filters" or "pids"
    elseif title == "PIDs 1" or title == "PIDs 2" or title == "Advanced PIDs" then
        return "pids"
    elseif title == "Rates" then
        return "rates"
    elseif title == "Filters 1" or title == "Filters 2" then
        return "filters"
    elseif title == "Profiles" then
        return "profiles"
    elseif title == "VTX Settings" or title == "OSD Elements" then
        return "vtx"
    end
    return "sys"
end

-- Orders sub-tabs like Betaflight PC: Sliders first on PIDs and Filtres!
local function pagesInCategory(catId)
    local out = {}
    if not Controller.PageFiles then return out end

    if catId == "pids" then
        local order = { "Simplified Tuning", "PIDs 1", "PIDs 2", "Advanced PIDs" }
        for k = 1, #order do
            local idx = findPageByTitle(order[k])
            if idx then
                out[#out + 1] = {
                    index = idx,
                    title = order[k],
                    short = SHORT_TITLES[order[k]] or order[k],
                    scope = (order[k] == "Simplified Tuning") and "pid" or nil,
                }
            end
        end
        return out
    elseif catId == "filters" then
        local order = { "Simplified Tuning", "Filters 1", "Filters 2" }
        for k = 1, #order do
            local idx = findPageByTitle(order[k])
            if idx then
                out[#out + 1] = {
                    index = idx,
                    title = order[k],
                    short = SHORT_TITLES[order[k]] or order[k],
                    scope = (order[k] == "Simplified Tuning") and "filter" or nil,
                }
            end
        end
        return out
    end

    for i = 1, #Controller.PageFiles do
        local p = Controller.PageFiles[i]
        if p.title ~= "Simplified Tuning" and categoryOfTitle(p.title) == catId then
            out[#out + 1] = { index = i, title = p.title, short = SHORT_TITLES[p.title] or p.title }
        end
    end
    return out
end

local function activeCategories()
    local out = {}
    for i = 1, #CATEGORY_DEFS do
        local d = CATEGORY_DEFS[i]
        if d.id == "dash" or d.id == "tools" or #pagesInCategory(d.id) > 0 then
            out[#out + 1] = d
        end
    end
    return out
end

local function syncCategoryFromPage()
    if Controller.state == status.pages and Controller.PageFiles and Controller.PageFiles[Controller.currentPage] then
        activeCat = categoryOfTitle(Controller.PageFiles[Controller.currentPage].title)
    end
end

local function openConfirm(opts)
    pendingConfirm = opts
    -- Default focus = 1 (Annuler) so an accidental double-tap never confirms
    focusIdx = 1
    lockAllSticks()
end

local function cancelPendingConfirm()
    local pc = pendingConfirm
    pendingConfirm = nil
    focusIdx = 0
    lockAllSticks()
    if pc and pc.onCancel then
        pc.onCancel()
    end
end

local function acceptPendingConfirm()
    local pc = pendingConfirm
    pendingConfirm = nil
    focusIdx = 0
    lockAllSticks()
    if pc and pc.onOk then
        pc.onOk()
    end
end

local function isOsdSelectorField(f)
    local Page = Controller.Page
    return Page ~= nil and Page.title == "OSD Elements" and Page.fields and Page.fields[1] == f
end

local snapshotPageState = Status.snapshotPageState
local restorePageState  = Status.restorePageState

local function postEditField(f)
    if f then
        Controller.postEdit(f)
    end
    -- Invalidate cached row/column headers (e.g. Rates Type changing BF -> ACTUAL)
    cachedPageRef = nil
end

local function confirmFieldChange(f, title, oldVal, newVal, accentCol, unitSuffix, oldSnap, newSnap)
    if not f or oldVal == newVal then return end
    if isOsdSelectorField(f) then
        Controller.setFieldValue(f, newVal)
        Status.snapshotClean(Controller.Page)
        postEditField(f)
        return
    end
    local suf = unitSuffix or ""
    local oldStr = formatValForField(f, oldVal) .. suf
    local newStr = formatValForField(f, newVal) .. suf
    -- Keep page at pre-edit state until user explicitly confirms
    if oldSnap then
        restorePageState(oldSnap)
    elseif f.value ~= oldVal and oldVal ~= nil then
        Controller.setFieldValue(f, oldVal)
    end
    openConfirm({
        title  = "CONFIRM CHANGE",
        label  = title or f.t or "Setting",
        detail = oldStr .. "  -->  " .. newStr,
        color  = accentCol or T.COL_AMBER,
        okText = "CONFIRM",
        onOk   = function()
            if newSnap then
                restorePageState(newSnap)
            else
                Controller.setFieldValue(f, newVal)
            end
            postEditField(f)
        end,
        onCancel = function()
            if oldSnap then
                restorePageState(oldSnap)
                postEditField(f)
            elseif oldVal ~= nil then
                Controller.setFieldValue(f, oldVal)
                postEditField(f)
            end
        end,
    })
end

local function closeEditor(cancelRestore)
    if editField then
        if cancelRestore then
            if editSnapshot then
                restorePageState(editSnapshot)
                -- pos_osd.lua stores the selected element in the global `address`;
                -- re-running setFieldValue invokes updateItems() to keep it in sync.
                if isOsdSelectorField(editField) and editOrigVal ~= nil then
                    Controller.setFieldValue(editField, editOrigVal)
                    Status.snapshotClean(Controller.Page)
                end
            elseif editOrigVal ~= nil then
                Controller.setFieldValue(editField, editOrigVal)
                if isOsdSelectorField(editField) then
                    Status.snapshotClean(Controller.Page)
                end
            end
        elseif isOsdSelectorField(editField) then
            Status.snapshotClean(Controller.Page)
        end
        postEditField(editField)
    end
    editField = nil
    editMeta = nil
    editOrigVal = nil
    editSnapshot = nil
    choicePage = 1
    focusIdx = 0
    lockAllSticks()
end

local function commitNumericEditor()
    if not editField then return end
    local f = editField
    local origVal = editOrigVal
    local origSnap = editSnapshot
    local newVal = f.value
    local newSnap = snapshotPageState(Controller.Page)
    local title = (editMeta and editMeta.title) or f.t or "Setting"
    local col = (editMeta and editMeta.color) or T.COL_AMBER
    if origVal ~= nil and newVal ~= origVal and not isOsdSelectorField(f) then
        closeEditor(true)
        confirmFieldChange(f, title, origVal, newVal, col, nil, origSnap, newSnap)
    else
        closeEditor(false)
    end
end

local function performNav(fn)
    if Controller.saving then return end
    closeEditor()
    if Controller.state == status.pages and Status.isPageDirty() then
        pendingNav = fn
        focusIdx = 0
        return
    end
    fn()
end

local function openPageIndex(idx, scopeOverride, catOverride)
    performNav(function()
        if scopeOverride then
            sliderScope = scopeOverride
        end
        local samePage = (Controller.state == status.pages and Controller.currentPage == idx and Controller.Page ~= nil)
        Controller.currentPage = idx
        if not samePage then
            Controller.reload()
            Controller.openPage()
        end
        if catOverride then
            activeCat = catOverride
        else
            syncCategoryFromPage()
        end
        scrollY = 0
        focusIdx = 0
        cachedPageRef = nil
    end)
end

local function selectCategory(catId)
    if catId == "dash" or catId == "tools" then
        performNav(function()
            activeCat = catId
            Controller.exitPage()
            scrollY = 0
            focusIdx = 0
            cachedPageRef = nil
        end)
        return
    end
    local pages = pagesInCategory(catId)
    if #pages == 0 then return end
    local target = pages[1]
    if Controller.state == status.pages and activeCat == catId then
        for i = 1, #pages do
            if pages[i].index == Controller.currentPage then
                target = pages[i]
                break
            end
        end
    end
    openPageIndex(target.index, target.scope, catId)
end

local function stepCategory(delta)
    local cats = activeCategories()
    if #cats == 0 then return end
    local cur = 1
    for i = 1, #cats do
        if cats[i].id == activeCat then cur = i break end
    end
    local nxt = ((cur - 1 + delta) % #cats) + 1
    selectCategory(cats[nxt].id)
end

-- ============================================================================
-- Page row grouping (from PAGES/*.lua coordinates)
-- ============================================================================

local function byX(a, b)
    return (a.x or 0) < (b.x or 0)
end

local function rowTitle(row)
    if #row.fields == 1 and row.fields[1].t then
        return row.fields[1].t
    end
    for i = 1, #row.labels do
        local l = row.labels[i]
        if l.t and l.t ~= "" then
            return l.t
        end
    end
    return ""
end

local function headsAGrid(row)
    return #row.fields == 0 and #row.labels > 1
end

local function headerRow(rows, from, to, target)
    local texts = {}
    for i = from, to do
        local labels = rows[i].labels
        for k = 1, #labels do
            local l = labels[k]
            local col = 0
            for c = 1, #target.fields do
                if target.fields[c].x == l.x then
                    col = c
                    break
                end
            end
            if l.t and l.t ~= "" then
                texts[col] = texts[col] and (texts[col] .. " " .. l.t) or l.t
            end
        end
    end
    return { y = rows[from].y, labels = {}, fields = {}, texts = texts }
end

local function getPageRows(Page)
    if cachedPageRef == Page and cachedRows then
        return cachedRows
    end
    local byY, ys = {}, {}
    local function slot(y)
        if not byY[y] then
            byY[y] = { y = y, labels = {}, fields = {} }
            ys[#ys + 1] = y
        end
        return byY[y]
    end
    for i = 1, #Page.labels do
        local l = Page.labels[i]
        local row = slot(l.y)
        row.labels[#row.labels + 1] = l
    end
    for i = 1, #Page.fields do
        local f = Page.fields[i]
        local row = slot(f.y)
        row.fields[#row.fields + 1] = f
    end
    table.sort(ys)

    local rows = {}
    for i = 1, #ys do
        local row = byY[ys[i]]
        table.sort(row.labels, byX)
        table.sort(row.fields, byX)
        rows[#rows + 1] = row
    end

    local out = {}
    local i = 1
    while i <= #rows do
        local j = i
        while j <= #rows and headsAGrid(rows[j]) do
            j = j + 1
        end
        if j > i and rows[j] and #rows[j].fields > 1 then
            out[#out + 1] = headerRow(rows, i, j - 1, rows[j])
            i = j
        else
            out[#out + 1] = rows[i]
            i = i + 1
        end
    end
    cachedPageRef = Page
    cachedRows = out
    return out
end

-- ============================================================================
-- Opening precision editor when a value pill is tapped
-- ============================================================================

local function activateField(f, title, accentCol)
    if not Controller.isFieldEditable(f) then return end
    if isToggle(f) then
        local oldSnap = snapshotPageState(Controller.Page)
        local ov = f.value or 0
        local nv = (ov == 1) and 0 or 1
        confirmFieldChange(f, title or f.t or "Option", ov, nv, accentCol, nil, oldSnap, nil)
        return
    end
    editField = f
    editOrigVal = f.value
    editSnapshot = snapshotPageState(Controller.Page)
    choicePage = 1
    editMeta = {
        title = title or f.t or "Setting",
        color = accentCol or T.BF_ORANGE,
        mode = isDenseTable(f) and "choice" or "num",
    }
    if editMeta.mode == "choice" and f.table then
        local base = f.min or 0
        local totalOpts = (f.max or base) - base + 1
        local cols = (totalOpts <= 4) and 2 or 3
        local maxRows = math.max(1, math.floor((math.min(T.H - T.HEADER_H - 16, 260) - 74 + 6) / 40))
        local perPage = cols * maxRows
        local selIdx = (f.value or base) - base + 1
        if selIdx >= 1 and perPage > 0 then
            choicePage = math.floor((selIdx - 1) / perPage) + 1
        end
    end
    focusIdx = (editMeta.mode == "choice") and 1 or 0
    lockAllSticks()
    local Page = Controller.Page
    if Page and (Page.title == "Rates" or Page.title == "Filters (1/2)" or Page.title == "Filters (2/2)") then
        scrollY = 0
    end
end

-- ============================================================================
-- Inline Draggable Slider Widget (Betaflight Configurator PC Style)
-- ============================================================================

local function drawInlineSliderTrack(tx, ty, tw, th, f, fillCol, centerMark, editable, snapStep, sliderTitle, unitSuffix)
    local minV, maxV = sliderBounds(f)
    local curV = f.value or minV
    local ratio = (maxV > minV) and ((curV - minV) / (maxV - minV)) or 0
    if ratio < 0 then ratio = 0 elseif ratio > 1 then ratio = 1 end

    -- Track rail centered vertically inside touchable area
    local railH = 8
    local railY = ty + math.floor((th - railH) / 2)
    T.fill(tx, railY, tw, railH, T.BG_TRACK)
    T.frame(tx, railY, tw, railH, T.BORDER, 1)

    -- Center 1.00 reference tick for Betaflight multiplier sliders
    if centerMark and minV < centerMark and maxV > centerMark then
        local mr = (centerMark - minV) / (maxV - minV)
        local mx = tx + math.floor(tw * mr + 0.5)
        T.fill(mx, railY - 3, 2, railH + 6, T.TXT_MUTED)
    end

    -- Filled bar
    local fillW = math.floor(tw * ratio + 0.5)
    if fillW > 1 then
        T.fill(tx + 1, railY + 1, math.max(1, fillW - 1), railH - 2, editable and fillCol or T.TXT_MUTED)
    end

    -- Draggable handle thumb
    local knobW = 10
    local knobH = 16
    local kx = tx + math.floor((tw - knobW) * ratio + 0.5)
    local ky = ty + math.floor((th - knobH) / 2)
    T.fill(kx, ky, knobW, knobH, editable and T.TXT_MAIN or T.TXT_MUTED)
    T.frame(kx, ky, knobW, knobH, editable and fillCol or T.BORDER, 1)

    if editable then
        local cfg = {
            field = f, x = tx, w = tw, minV = minV, maxV = maxV, snap = snapStep,
            isInline = true, title = sliderTitle or f.t or "Setting", color = fillCol, unit = unitSuffix,
        }
        addHit(tx, ty - 2, tw, th + 4, function(px)
            applySliderAtX(cfg, px)
        end, 1, false, cfg)
    end
end

-- Full PC-style Slider Card (used for Simplified PID/Filter Sliders & Filters 1/2)
local function drawSliderCard(x, y, cw, title, f, accentCol, opts)
    opts = opts or {}
    local hasHints = (opts.leftHint ~= nil or opts.rightHint ~= nil)
    local ch = hasHints and 62 or 52
    local dirty = Status.isFieldDirty(f)
    local editable = Controller.isFieldEditable(f) and (not opts.dimmed)
    local effCol = opts.warnHigh and (f.value or 0) > opts.warnHigh and T.COL_ERR or accentCol
    local barCol = dirty and T.COL_AMBER or effCol

    T.card(x, y, cw, ch, barCol, dirty and T.COL_AMBER or T.BORDER)

    -- Top row: Title + live value pill
    if dirty then
        T.fill(x + 9, y + 8, 5, 5, T.COL_AMBER)
    end
    local tx = dirty and (x + 17) or (x + 10)
    T.text(tx, y + 4, title, dirty and T.COL_AMBER or (editable and T.TXT_MAIN or T.TXT_MUTED), T.FL_SML)

    local valW = 62
    local valX = x + cw - valW - 8
    T.fill(valX, y + 3, valW, 18, dirty and T.BG_BTN_ACT or T.BG_CARD_ALT)
    T.frame(valX, y + 3, valW, 18, dirty and T.COL_AMBER or effCol, 1)
    T.text(valX + math.floor(valW / 2), y + 5, formatFieldValue(f) .. (opts.unit or ""), editable and T.TXT_MAIN or T.TXT_MUTED, bit32.bor(T.FL_SML, T.FL_CENTER))
    if editable then
        addHit(valX - 2, y + 1, valW + 4, 22, function()
            activateField(f, title, effCol)
        end, 1)
    end

    -- Middle row: [-]  [====|====]  [+]
    local sy = y + 24
    local sh = 22
    local btnW = 28
    local bxL = x + 10
    local bxR = x + cw - btnW - 8
    local trackX = bxL + btnW + 6
    local trackW = bxR - trackX - 6

    T.button(bxL, sy, btnW, sh, "-", T.BG_BTN, T.BORDER_HI, editable and T.TXT_MAIN or T.TXT_MUTED, nil, T.FL_BOLD)
    T.button(bxR, sy, btnW, sh, "+", T.BG_BTN, T.BORDER_HI, editable and T.TXT_MAIN or T.TXT_MUTED, nil, T.FL_BOLD)
    if editable then
        local stepInc = opts.stepInc or 1
        local unitSuf = opts.unit or ""
        addHit(bxL, sy, btnW, sh, function()
            local oldSnap = snapshotPageState(Controller.Page)
            local ov = f.value
            Controller.incFieldValue(f, -stepInc)
            local nv = f.value
            local newSnap = snapshotPageState(Controller.Page)
            confirmFieldChange(f, title, ov, nv, effCol, unitSuf, oldSnap, newSnap)
        end, 1, false)
        addHit(bxR, sy, btnW, sh, function()
            local oldSnap = snapshotPageState(Controller.Page)
            local ov = f.value
            Controller.incFieldValue(f, stepInc)
            local nv = f.value
            local newSnap = snapshotPageState(Controller.Page)
            confirmFieldChange(f, title, ov, nv, effCol, unitSuf, oldSnap, newSnap)
        end, 1, false)
    end

    drawInlineSliderTrack(trackX, sy, trackW, sh, f, effCol, opts.centerMark, editable, opts.snap, title, opts.unit)

    -- Optional Betaflight PC guide labels under track
    if hasHints then
        local hy = y + 48
        if opts.leftHint then
            T.text(trackX, hy, opts.leftHint, T.TXT_MUTED, T.FL_SML)
        end
        if opts.centerHint then
            T.text(trackX + math.floor(trackW / 2), hy, opts.centerHint, T.TXT_MUTED, bit32.bor(T.FL_SML, T.FL_CENTER))
        end
        if opts.rightHint then
            T.text(trackX + trackW, hy, opts.rightHint, T.TXT_MUTED, bit32.bor(T.FL_SML, T.FL_RIGHT))
        end
    end

    return ch
end

-- ============================================================================
-- Setup / Tableau de bord (Live 3D Drone + Status + Quick Jumps)
-- ============================================================================

local function drawDashboard(x, topY, bottomY)
    local cw = T.CARD_W
    local y = topY + 4 - scrollY
    local st = Status.fcStatus
    local board = Status.getBoardInfo()
    local telem = Controller.hasTelemetry()

    -- 1. Top Row (156px): Live 3D Quadcopter (Left) + Status & Setup Controls (Right)
    local topH = 156
    if y + topH > topY and y < bottomY then
        local droneW = 214
        local rollDeg, pitchDeg, yawDeg, attSrc = Status.getAttitude(false)
        Drone3D.draw(x, y, droneW, topH, rollDeg, pitchDeg, yawDeg, attSrc, telem)

        do
            local rx = x + droneW + 6
            local rw = cw - droneW - 6
            local stCol = (not telem or st.armed) and T.COL_ERR or T.COL_OK

            T.card(rx, y, rw, topH, stCol)

            -- Armed / Disarmed / Offline badge
            local stTxt = "OFFLINE"
            if telem then
                if not st.loaded then stTxt = "SYNC..."
                else stTxt = st.armed and "ARMED" or "DISARMED" end
            end
            T.badge(rx + 8, y + 4, rw - 14, 17, stTxt, stCol, T.TXT_DARK, T.FL_SML)

            -- Compact 2x2 metrics (CPU, PID/R, RSSI, BATT)
            local mw = math.floor((rw - 18) / 2)
            local mItems = {
                { lbl = "CPU",  col = T.COL_CYAN,  val = st.loaded and (st.cpuLoad .. "%") or "---" },
                { lbl = "PROF", col = T.COL_OK,    val = st.loaded and ("P" .. st.pidProfile .. "/R" .. st.rateProfile) or "---" },
                { lbl = "RSSI", col = T.COL_YAW,   val = telem and tostring(getRSSI()) or "0" },
                { lbl = "BATT", col = T.COL_AMBER, val = readBatteryText() },
            }
            for idx = 1, 4 do
                local mr = math.floor((idx - 1) / 2)
                local mc = (idx - 1) % 2
                local mx = rx + 8 + mc * (mw + 4)
                local my = y + 24 + mr * 28
                T.fill(mx, my, mw, 25, T.BG_CARD_ALT)
                T.text(mx + math.floor(mw / 2), my + 0,  mItems[idx].lbl, mItems[idx].col, bit32.bor(T.FL_SML, T.FL_CENTER))
                T.text(mx + math.floor(mw / 2), my + 12, mItems[idx].val, T.TXT_MAIN,      bit32.bor(T.FL_SML, T.FL_CENTER))
            end

            -- Compact Sensor Pills (G / A / GPS / VTX)
            local sw = math.floor((rw - 14 - 9) / 4)
            local hasGyro = (not st.loaded) or bit32.btest(st.sensors, 32)
            local hasAcc  = st.loaded and bit32.btest(st.sensors, 1)
            local hasGps  = (features and features.gps) or (st.loaded and bit32.btest(st.sensors, 8))
            local hasVtx  = features and features.vtx
            local pills = { { "G", hasGyro }, { "A", hasAcc }, { "GPS", hasGps }, { "VTX", hasVtx } }
            for i = 1, 4 do
                local px = rx + 8 + (i - 1) * (sw + 3)
                T.badge(px, y + 81, sw, 15, pills[i][1], pills[i][2] and T.COL_OK or T.BG_TRACK, pills[i][2] and T.TXT_DARK or T.TXT_MUTED, T.FL_SML)
            end

            -- Setup Action Buttons right beside 3D Drone (24px tall each!)
            T.button(rx + 8, y + 100, rw - 14, 24, "Reset Z axis", T.BG_BTN, T.COL_CYAN, T.TXT_MAIN, nil, T.FL_SML)
            addHit(rx + 8, y + 100, rw - 14, 24, function()
                Status.resetYawOffset()
            end, 1)

            T.button(rx + 8, y + 128, rw - 14, 24, "Calibrate Acc", T.BG_BTN, T.BF_ORANGE, T.TXT_MAIN, nil, T.FL_SML)
            addHit(rx + 8, y + 128, rw - 14, 24, function()
                if not Controller.saving then
                    Controller.confirm("CONFIRM/acc_cal.lua")
                    focusIdx = 1
                    lockAllSticks()
                end
            end, 1, false)
        end
    end
    y = y + topH + 4

    -- 2. Quick Jump Buttons (2x2 Betaflight PC style)
    local bw = math.floor((cw - 6) / 2)
    local bh = 33
    local pidSlidersIdx = findPageByTitle("Simplified Tuning")
    local pid1Idx = findPageByTitle("PIDs 1")

    local shortcuts = {
        {
            lbl = "PID sliders", col = T.BF_ORANGE,
            fn = function()
                if pidSlidersIdx then openPageIndex(pidSlidersIdx, "pid", "pids")
                else selectCategory("pids") end
            end,
        },
        {
            lbl = "Filter sliders", col = T.COL_AMBER,
            fn = function()
                if pidSlidersIdx then openPageIndex(pidSlidersIdx, "filter", "filters")
                else selectCategory("filters") end
            end,
        },
        {
            lbl = "PIDs (R/P/Y)", col = T.COL_ROLL,
            fn = function()
                if pid1Idx then openPageIndex(pid1Idx, nil, "pids")
                else selectCategory("pids") end
            end,
        },
        {
            lbl = "Rate curve", col = T.COL_CYAN,
            fn = function() selectCategory("rates") end,
        },
    }
    for r = 0, 1 do
        if y + bh > topY and y < bottomY then
            for c = 0, 1 do
                local sc = shortcuts[r * 2 + c + 1]
                local bx = x + c * (bw + 6)
                T.button(bx, y, bw, bh, sc.lbl, T.BG_CARD_ALT, T.BORDER_HI, T.TXT_MAIN, sc.col, T.FL_BOLD)
                addHit(bx, y, bw, bh, sc.fn, 1)
            end
        end
        y = y + bh + 4
    end

    -- 3. Full-height Bottom Firmware / Board / Cycle Info Card (fills remaining height)
    local availH = (bottomY - 3) - (y + scrollY)
    local fh = math.max(40, availH)
    if y + fh > topY and y < bottomY then
        T.card(x, y, cw, fh, T.COL_CYAN, T.BORDER_HI)

        -- Top row (large BOLD): Board Name (left) + Betaflight Firmware Version (right)
        local topTextY = y + 2
        local hasBoard = (board and board.boardName and board.boardName ~= "")
        local leftMain = hasBoard and board.boardName or Status.firmwareLabel()
        local rightMain = hasBoard and Status.firmwareShort() or string.format("API %.2f", apiVersion or 0)
        local maxLeftChars = 18
        if #leftMain > maxLeftChars then
            leftMain = string.sub(leftMain, 1, maxLeftChars)
        end
        T.text(x + 10, topTextY, leftMain, hasBoard and T.TXT_MAIN or T.BF_ORANGE, T.FL_BOLD)
        T.text(x + cw - 8, topTextY, rightMain, hasBoard and T.BF_ORANGE or T.COL_CYAN, bit32.bor(T.FL_BOLD, T.FL_RIGHT))

        -- Bottom sub-bar: API | Gyro & Cycle time | I2C status spread across full width
        local subY = y + 22
        local subH = fh - 23
        if subH >= 14 then
            T.fill(x + 5, subY, cw - 6, subH, T.BG_CARD_ALT)
            local subTextY = subY + math.floor((subH - 13) / 2)

            local apiTxt = string.format("API %.2f", apiVersion or 0)
            T.text(x + 10, subTextY, apiTxt, T.COL_CYAN, T.FL_SML)

            local midTxt = "Cycle: ---"
            if st.loaded and st.cycleTime > 0 then
                if board and board.gyroSampleRateHz and board.gyroSampleRateHz > 0 then
                    midTxt = string.format("%.0fkHz | %dus", board.gyroSampleRateHz / 1000, st.cycleTime)
                else
                    midTxt = string.format("Cycle: %dus", st.cycleTime)
                end
            elseif board and board.gyroSampleRateHz and board.gyroSampleRateHz > 0 then
                midTxt = string.format("Gyro: %.0fkHz", board.gyroSampleRateHz / 1000)
            end
            T.text(x + math.floor(cw / 2) + 4, subTextY, midTxt, T.TXT_MAIN, bit32.bor(T.FL_SML, T.FL_CENTER))

            local i2cErr = st.loaded and (st.i2cErrors or 0) or 0
            local i2cCol = (not st.loaded) and T.TXT_MUTED or ((i2cErr == 0) and T.COL_OK or T.COL_ERR)
            local i2cTxt = st.loaded and ("I2C: " .. tostring(i2cErr)) or "I2C: ---"
            T.text(x + cw - 8, subTextY, i2cTxt, i2cCol, bit32.bor(T.FL_SML, T.FL_RIGHT))
        end

        -- Tap card to jump straight to full FC Info & Maintenance (Outils)
        addHit(x, y, cw, fh, function() selectCategory("tools") end, 1)
    end
    y = y + fh + 3

    local totalH = (y + scrollY) - topY
    maxScroll = math.max(0, totalH - (bottomY - topY))
    if scrollY > maxScroll then scrollY = maxScroll end
end

-- ============================================================================
-- Simplified Tuning: Betaflight Configurator PC PID & Filter Sliders View
-- ============================================================================

local function drawSimplifiedSliders(x, topY, bottomY, Page)
    local cw = T.CARD_W
    local y = topY + 6 - scrollY
    local f = Page.fields
    if not f or #f < 13 then return end

    if sliderScope == "filter" then
        -- FILTER SLIDERS VIEW (fits cleanly on screen!)
        local gyroOn = (f[10].value or 0) == 1
        local dOn    = (f[12].value or 0) == 1

        -- Gyro Filter Multiplier Header + Toggle
        local gh = 30
        if y + gh > topY and y < bottomY then
            T.card(x, y, cw, gh, T.COL_CYAN)
            T.text(x + 10, y + 8, "GYRO FILTER SLIDER", T.COL_CYAN, T.FL_SML)
            local tw = 64
            local tx = x + cw - tw - 8
            T.badge(tx, y + 5, tw, 20, gyroOn and "ACTIVE" or "OFF", gyroOn and T.COL_OK or T.BG_TRACK, gyroOn and T.TXT_DARK or T.TXT_MUTED, T.FL_SML)
            if Controller.isFieldEditable(f[10]) then
                addHit(x, y, cw, gh, function()
                    confirmFieldChange(f[10], "Gyro Filter Slider", gyroOn and 1 or 0, gyroOn and 0 or 1, T.COL_CYAN)
                end, 1)
            end
        end
        y = y + gh + 4

        -- Gyro Multiplier Slider
        local sh1 = 62
        if y + sh1 > topY and y < bottomY then
            drawSliderCard(x, y, cw, "Gyro Filter Multiplier", f[11], T.COL_CYAN, {
                centerMark = 1.0,
                leftHint = "<< More filter",
                centerHint = "1.00",
                rightHint = "Less filter >>",
                warnHigh = 1.45,
                dimmed = not gyroOn,
            })
        end
        y = y + sh1 + 8

        -- D-Term Filter Multiplier Header + Toggle
        if y + gh > topY and y < bottomY then
            T.card(x, y, cw, gh, T.COL_AMBER)
            T.text(x + 10, y + 8, "D-TERM FILTER SLIDER", T.COL_AMBER, T.FL_SML)
            local tw = 64
            local tx = x + cw - tw - 8
            T.badge(tx, y + 5, tw, 20, dOn and "ACTIVE" or "OFF", dOn and T.COL_OK or T.BG_TRACK, dOn and T.TXT_DARK or T.TXT_MUTED, T.FL_SML)
            if Controller.isFieldEditable(f[12]) then
                addHit(x, y, cw, gh, function()
                    confirmFieldChange(f[12], "D-Term Filter Slider", dOn and 1 or 0, dOn and 0 or 1, T.COL_AMBER)
                end, 1)
            end
        end
        y = y + gh + 4

        -- D-Term Multiplier Slider
        if y + sh1 > topY and y < bottomY then
            drawSliderCard(x, y, cw, "D-Term Filter Multiplier", f[13], T.COL_AMBER, {
                centerMark = 1.0,
                leftHint = "<< More filter",
                centerHint = "1.00",
                rightHint = "Less filter >>",
                warnHigh = 1.45,
                dimmed = not dOn,
            })
        end
        y = y + sh1 + 8

        -- Link to detailed filter curves
        local f1Idx = findPageByTitle("Filters 1")
        if f1Idx and y + 34 > topY and y < bottomY then
            T.button(x, y, cw, 34, "Open curves & detailed filters (Filt. 1)", T.BG_CARD_ALT, T.COL_CYAN, T.TXT_MAIN, T.COL_CYAN, T.FL_SML)
            addHit(x, y, cw, 34, function() openPageIndex(f1Idx, nil, "filters") end, 1)
        end
        y = y + 38
    else
        -- PID SLIDERS VIEW (Betaflight Configurator PC order: Mode -> Master -> Sliders)
        local modeVal = f[1].value or 0
        local modeDirty = Status.isFieldDirty(f[1])
        local pidsEnabled = (modeVal > 0)

        -- Segmented Mode Card: OFF | RP | RPY
        local mh = 42
        if y + mh > topY and y < bottomY then
            T.card(x, y, cw, mh, modeDirty and T.COL_AMBER or T.BF_ORANGE, modeDirty and T.COL_AMBER or T.BORDER)
            T.text(x + 10, y + 13, "Slider mode", modeDirty and T.COL_AMBER or T.TXT_MAIN, T.FL_SML)
            local segNames = { "OFF", "RP", "RPY" }
            local segW = 62
            local segGap = 5
            local startX = x + cw - (segW * 3 + segGap * 2) - 8
            for idx = 0, 2 do
                local sx = startX + idx * (segW + segGap)
                local active = (modeVal == idx)
                local bg = active and ((idx == 0) and T.COL_ERR or T.COL_OK) or T.BG_BTN
                T.button(sx, y + 7, segW, 28, segNames[idx + 1], bg, active and bg or T.BORDER_HI, active and T.TXT_DARK or T.TXT_MUTED, nil, T.FL_BOLD)
                if Controller.isFieldEditable(f[1]) then
                    addHit(sx, y + 7, segW, 28, function()
                        if idx ~= modeVal then
                            confirmFieldChange(f[1], "PID slider mode", modeVal, idx, T.BF_ORANGE)
                        end
                    end, 1)
                end
            end
        end
        y = y + mh + 6

        -- Master Multiplier first (Hero BF Orange slider!)
        local pidSliders = {
            { field = f[9], title = "Master Multiplier",   col = T.BF_ORANGE,  l = "Soft",     c = "1.00", r = "Aggressive", warn = 1.45 },
            { field = f[2], title = "Damping (D Gains)",   col = T.COL_PURPLE, l = "Less D",  c = "1.00", r = "More D",   warn = 1.50 },
            { field = f[3], title = "Tracking (P&I)",      col = T.COL_CYAN,   l = "Loose",   c = "1.00", r = "Locked",   warn = 1.50 },
            { field = f[4], title = "Stick Resp. (FF)",    col = T.COL_OK,     l = "Smooth",   c = "1.00", r = "Snappy",      warn = 1.60 },
            { field = f[5], title = "Dynamic D (D Max)",   col = T.COL_PURPLE, l = "Min",      c = "1.00", r = "Max",      warn = 1.50 },
            { field = f[6], title = "Drift / Wobble (I)",  col = T.COL_AMBER,  l = "Less I",  c = "1.00", r = "More I",   warn = 1.50 },
            { field = f[7], title = "Pitch:Roll D",        col = T.COL_ROLL,   l = "Roll",     c = "1.00", r = "Pitch",    warn = 1.60 },
            { field = f[8], title = "Pitch:Roll P,I&FF",   col = T.COL_PITCH,  l = "Roll",     c = "1.00", r = "Pitch",    warn = 1.60 },
        }

        for i = 1, #pidSliders do
            local s = pidSliders[i]
            local sh = 62
            if y + sh > topY and y < bottomY then
                drawSliderCard(x, y, cw, s.title, s.field, s.col, {
                    centerMark = 1.0,
                    leftHint = s.l,
                    centerHint = s.c,
                    rightHint = s.r,
                    warnHigh = s.warn,
                    dimmed = not pidsEnabled,
                })
            end
            y = y + sh + 5
        end
    end

    local totalH = (y + scrollY) - topY + 6
    maxScroll = math.max(0, totalH - (bottomY - topY))
    if scrollY > maxScroll then scrollY = maxScroll end
end

-- ============================================================================
-- Tools Page & Axis Cards (with Direct Inline PID Sliders!)
-- ============================================================================

local function drawTools(x, topY, bottomY)
    local cw = T.CARD_W
    local y = topY + 6 - scrollY
    local st = Status.fcStatus
    local board = Status.getBoardInfo()

    -- 1. Flight Controller Info Card (Firmware version, API, Board, Gyro, MCU)
    local ih = 78
    if y + ih > topY and y < bottomY then
        T.card(x, y, cw, ih, T.COL_CYAN)
        T.text(x + 10, y + 5, "FC INFORMATION", T.COL_CYAN, T.FL_SML)
        T.badge(x + cw - 72, y + 4, 64, 16, string.format("API %.2f", apiVersion or 0), T.BG_CARD_ALT, T.TXT_MAIN, T.FL_SML)

        -- Exact Betaflight firmware version (prominent BF Orange)
        T.text(x + 10, y + 22, "Firmware:", T.TXT_MUTED, T.FL_SML)
        T.text(x + 84, y + 20, Status.firmwareLabel(), T.BF_ORANGE, T.FL_BOLD)

        -- Board name + Gyro sample rate
        local bName = (board and board.boardName and board.boardName ~= "") and board.boardName or "Not downloaded"
        if board and board.gyroSampleRateHz and board.gyroSampleRateHz > 0 then
            bName = bName .. string.format(" (%.1fkHz)", board.gyroSampleRateHz / 1000)
        end
        T.text(x + 10, y + 42, "Board:", T.TXT_MUTED, T.FL_SML)
        T.text(x + 62, y + 42, bName, T.TXT_MAIN, T.FL_SML)

        -- Cycle time, I2C errors & MCU ID
        local detail = ""
        if st.loaded and st.cycleTime > 0 then
            detail = string.format("Cycle: %dus | I2C: %d", st.cycleTime, st.i2cErrors)
        end
        if mcuId and mcuId ~= "" then
            local shortId = string.sub(mcuId, -8)
            detail = (detail ~= "") and (detail .. " | MCU: " .. shortId) or ("MCU: " .. mcuId)
        end
        if detail == "" then detail = "Waiting for FC data..." end
        T.text(x + 10, y + 59, detail, T.TXT_MUTED, T.FL_SML)
    end
    y = y + ih + 6

    -- 2. Maintenance Actions
    if y + 18 > topY and y < bottomY then
        T.fill(x, y + 2, 4, 13, T.BF_ORANGE)
        T.text(x + 10, y + 2, "CONTROLLER MAINTENANCE", T.BF_ORANGE, T.FL_SML)
    end
    y = y + 20

    local actions = Controller.fcActions()
    for i = 1, #actions do
        local act = actions[i]
        local bh = 36
        if y + bh > topY and y < bottomY then
            local acCol = (i == 1) and T.COL_ERR or T.BF_ORANGE
            T.button(x, y, cw, bh, act.title or act.t, T.BG_CARD, T.BORDER_HI, T.TXT_MAIN, acCol, T.FL_BOLD)
            addHit(x, y, cw, bh, function()
                if not Controller.saving then
                    if act.t == "reboot" then
                        openConfirm({
                            title  = "CONFIRM REBOOT",
                            label  = "Reboot the flight controller?",
                            detail = "MSP link will drop for ~3s",
                            color  = T.COL_ERR,
                            okText = "REBOOT",
                            onOk   = function() act.f() end,
                        })
                    else
                        act.f()
                    end
                end
            end, 1)
        end
        y = y + bh + 5
    end

    local totalH = (y + scrollY) - topY
    maxScroll = math.max(0, totalH - (bottomY - topY))
    if scrollY > maxScroll then scrollY = maxScroll end
end

-- PID Axis Card with Direct Draggable Horizontal Sliders (P / I / D or FF / D Max)
local function drawPidSliderAxisCard(x, y, cw, axisName, colHeaders, fields)
    local axisCol = T.axisColor(axisName)
    local rowH = 26
    local ch = 26 + #fields * rowH + 4

    local axisDirty = false
    for k = 1, #fields do
        if Status.isFieldDirty(fields[k]) then axisDirty = true break end
    end

    T.card(x, y, cw, ch, axisCol, axisDirty and T.COL_AMBER or T.BORDER)
    T.badge(x + 10, y + 4, 60, 17, axisName, axisCol, T.TXT_DARK, T.FL_SML)
    if axisDirty then
        T.fill(x + cw - 72, y + 9, 5, 5, T.COL_AMBER)
        T.text(x + cw - 8, y + 5, "MODIFIED", T.COL_AMBER, bit32.bor(T.FL_SML, T.FL_RIGHT))
    end

    for c = 1, #fields do
        local f = fields[c]
        local ry = y + 25 + (c - 1) * rowH
        local hdr = (colHeaders and colHeaders[c]) or ("#" .. c)
        if hdr == "D Max" then hdr = "DMx" elseif hdr == "D Min" then hdr = "DMn" end
        local termCol = T.termColor(hdr)
        local dirty = Status.isFieldDirty(f)
        local editable = Controller.isFieldEditable(f)

        -- Term label
        T.text(x + 10, ry + 5, hdr, dirty and T.COL_AMBER or termCol, T.FL_SML)

        -- [-] [======|===] [+] [VAL]
        local bxL = x + 38
        local btnW = 24
        local valW = 46
        local valX = x + cw - valW - 8
        local bxR = valX - btnW - 5
        local trackX = bxL + btnW + 4
        local trackW = bxR - trackX - 4

        T.button(bxL, ry + 1, btnW, 21, "-", T.BG_BTN, T.BORDER_HI, T.TXT_MAIN, nil, T.FL_BOLD)
        T.button(bxR, ry + 1, btnW, 21, "+", T.BG_BTN, T.BORDER_HI, T.TXT_MAIN, nil, T.FL_BOLD)
        local sliderLbl = axisName .. " - " .. hdr
        if editable then
            addHit(bxL, ry + 1, btnW, 21, function()
                local oldSnap = snapshotPageState(Controller.Page)
                local ov = f.value
                Controller.incFieldValue(f, -1)
                local newSnap = snapshotPageState(Controller.Page)
                confirmFieldChange(f, sliderLbl, ov, f.value, axisCol, nil, oldSnap, newSnap)
            end, 1, false)
            addHit(bxR, ry + 1, btnW, 21, function()
                local oldSnap = snapshotPageState(Controller.Page)
                local ov = f.value
                Controller.incFieldValue(f, 1)
                local newSnap = snapshotPageState(Controller.Page)
                confirmFieldChange(f, sliderLbl, ov, f.value, axisCol, nil, oldSnap, newSnap)
            end, 1, false)
        end

        drawInlineSliderTrack(trackX, ry + 1, trackW, 21, f, dirty and T.COL_AMBER or termCol, nil, editable, nil, sliderLbl)

        -- Value pill (tap for bottom precision editor / rotary)
        local selected = (editField == f)
        T.fill(valX, ry + 1, valW, 21, selected and T.BG_BTN_ACT or T.BG_CARD_ALT)
        T.frame(valX, ry + 1, valW, 21, selected and T.BF_ORANGE or (dirty and T.COL_AMBER or T.BORDER), 1)
        T.text(valX + math.floor(valW / 2), ry + 4, formatFieldValue(f), T.TXT_MAIN, bit32.bor(T.FL_SML, T.FL_CENTER))
        if editable then
            local lbl = axisName .. " - " .. hdr
            addHit(valX, ry, valW, 23, function() activateField(f, lbl, axisCol) end, 1)
        end
    end

    return ch
end

-- Compact Axis Card for Rates (3 cells side-by-side)
local function drawAxisCard(x, y, cw, axisName, colHeaders, fields)
    local axisCol = T.axisColor(axisName)
    local ch = 76

    local axisDirty = false
    for k = 1, #fields do
        if Status.isFieldDirty(fields[k]) then axisDirty = true break end
    end

    T.card(x, y, cw, ch, axisCol, axisDirty and T.COL_AMBER or T.BORDER)
    T.badge(x + 10, y + 5, 62, 17, axisName, axisCol, T.TXT_DARK, T.FL_SML)
    if axisDirty then
        T.fill(x + cw - 72, y + 10, 6, 6, T.COL_AMBER)
        T.text(x + cw - 8, y + 6, "MODIFIED", T.COL_AMBER, bit32.bor(T.FL_SML, T.FL_RIGHT))
    end

    local cols = #fields
    local innerX = x + 10
    local innerW = cw - 18
    local gap = 6
    local colW = math.floor((innerW - gap * (cols - 1)) / cols)

    for c = 1, cols do
        local f = fields[c]
        local cx = innerX + (c - 1) * (colW + gap)
        local hdr = (colHeaders and colHeaders[c]) or ("#" .. c)
        local termCol = T.termColor(hdr)
        local dirty = Status.isFieldDirty(f)
        local selected = (editField == f)

        local cellY = y + 26
        local cellH = 42
        local bgCol = selected and T.BG_BTN_ACT or T.BG_CARD_ALT
        local bdCol = selected and T.BF_ORANGE or (dirty and T.COL_AMBER or T.BORDER)
        T.fill(cx, cellY, colW, cellH, bgCol)
        T.frame(cx, cellY, colW, cellH, bdCol, (selected or dirty) and 2 or 1)

        if dirty then T.fill(cx + 4, cellY + 5, 5, 5, T.COL_AMBER) end
        T.text(cx + math.floor(colW / 2), cellY + 3, hdr, dirty and T.COL_AMBER or termCol, bit32.bor(T.FL_SML, T.FL_CENTER))
        T.text(cx + math.floor(colW / 2), cellY + 19, formatFieldValue(f), T.TXT_MAIN, bit32.bor(T.FL_BOLD, T.FL_CENTER))

        if Controller.isFieldEditable(f) then
            local lbl = axisName .. " - " .. hdr
            addHit(cx, cellY, colW, cellH, function() activateField(f, lbl, axisCol) end, 1)
        end
    end

    return ch
end

local function drawSettingCard(x, y, cw, title, f, accentCol)
    local ch = 42
    local dirty = Status.isFieldDirty(f)
    local selected = (editField == f)
    local barCol = dirty and T.COL_AMBER or accentCol
    local bdCol = selected and T.BF_ORANGE or (dirty and T.COL_AMBER or T.BORDER)

    T.card(x, y, cw, ch, barCol, bdCol)
    if selected then T.frame(x, y, cw, ch, T.BF_ORANGE, 2) end

    if dirty then T.fill(x + 9, y + 18, 6, 6, T.COL_AMBER) end
    local tx = dirty and (x + 19) or (x + 11)
    T.text(tx, y + 12, title, dirty and T.COL_AMBER or T.TXT_MAIN, T.FL_STD)

    local vw = 116
    local vx = x + cw - vw - 8
    local vy = y + 5
    local vh = 32

    if isToggle(f) then
        local isOn = (f.value == 1)
        local bg = isOn and T.COL_OK or T.BG_TRACK
        T.fill(vx + 22, vy + 2, vw - 22, vh - 4, bg)
        T.frame(vx + 22, vy + 2, vw - 22, vh - 4, isOn and T.COL_OK or T.BORDER_HI, 1)
        T.text(vx + 22 + math.floor((vw - 22) / 2), vy + 7, formatFieldValue(f), isOn and T.TXT_DARK or T.TXT_MUTED, bit32.bor(T.FL_BOLD, T.FL_CENTER))
    elseif f.ro or not f.vals or isEmptyRange(f) then
        T.text(x + cw - 12, y + 12, formatFieldValue(f), T.TXT_MUTED, bit32.bor(T.FL_BOLD, T.FL_RIGHT))
    else
        T.fill(vx, vy, vw, vh, selected and T.BG_BTN_ACT or T.BG_BTN)
        T.frame(vx, vy, vw, vh, selected and T.BF_ORANGE or (dirty and T.COL_AMBER or T.BORDER_HI), 1)
        T.text(vx + math.floor(vw / 2), vy + 7, formatFieldValue(f), T.TXT_MAIN, bit32.bor(T.FL_BOLD, T.FL_CENTER))
    end

    if Controller.isFieldEditable(f) then
        addHit(x, y, cw, ch, function() activateField(f, title, accentCol) end, 1)
    end

    return ch
end

local function drawSettingsPage(x, topY, bottomY)
    local Page = Controller.Page
    local cw = T.CARD_W
    local y = topY + 6 - scrollY

    if not Page or not pageReady(Page) then
        T.card(x, topY + 24, cw, 68, T.BF_ORANGE)
        T.text(x + math.floor(cw / 2), topY + 38, "Reading FC settings...", T.BF_ORANGE, bit32.bor(T.FL_BOLD, T.FL_CENTER))
        T.text(x + math.floor(cw / 2), topY + 62, "MSP communication in progress",   T.TXT_MUTED, bit32.bor(T.FL_SML, T.FL_CENTER))
        maxScroll = 0
        return
    end

    -- Dedicated Betaflight PC Sliders view for Simplified Tuning
    if Page.title == "Simplified Tuning" then
        drawSimplifiedSliders(x, topY, bottomY, Page)
        return
    end

    -- Live Graphs on Rates, Filters 1, Filters 2
    if Page.title == "Rates" then
        local gh = 126
        if y + gh > topY and y < bottomY then
            Graphs.drawRates(x, y, cw, gh, Page)
        end
        y = y + gh + 6
    elseif Page.title == "Filters (1/2)" then
        local gh = 126
        if y + gh > topY and y < bottomY then
            Graphs.drawFilters1(x, y, cw, gh, Page)
        end
        y = y + gh + 6
    elseif Page.title == "Filters (2/2)" then
        local gh = 116
        if y + gh > topY and y < bottomY then
            Graphs.drawFilters2(x, y, cw, gh, Page)
        end
        y = y + gh + 6
    end

    local rows = getPageRows(Page)
    local isPidPage = (Page.title == "PIDs (1/2)" or Page.title == "PIDs (2/2)" or Page.title == "GPS Rescue / PIDs")
    local isFilterPage = (Page.title == "Filters (1/2)" or Page.title == "Filters (2/2)")
    local colHeaders = nil
    local curAccent = T.sectionColor(Page.title)

    for i = 1, #rows do
        local row = rows[i]
        if row.texts then
            colHeaders = row.texts
        elseif #row.fields == 0 then
            local parts = {}
            for k = 1, #row.labels do
                if row.labels[k].t and row.labels[k].t ~= "" then
                    parts[#parts + 1] = row.labels[k].t
                end
            end
            if #parts > 0 then
                local sec = table.concat(parts, " ")
                curAccent = T.sectionColor(sec)
                local sh = 22
                if y + sh > topY and y < bottomY then
                    T.fill(x, y + 4, 4, 14, curAccent)
                    T.text(x + 10, y + 4, string.upper(sec), curAccent, T.FL_SML)
                end
                y = y + sh + 2
            end
            colHeaders = nil
        elseif #row.fields > 1 then
            local axisName = rowTitle(row)
            if axisName == "" then axisName = "AXIS" end
            if isPidPage then
                local ch = 26 + #row.fields * 26 + 4
                if y + ch > topY and y < bottomY then
                    drawPidSliderAxisCard(x, y, cw, axisName, colHeaders, row.fields)
                end
                y = y + ch + 6
            else
                local ch = 76
                if y + ch > topY and y < bottomY then
                    drawAxisCard(x, y, cw, axisName, colHeaders, row.fields)
                end
                y = y + ch + 6
            end
        else
            local f = row.fields[1]
            local rTitle = rowTitle(row)
            if isFilterPage and isNumericSliderField(f) then
                local isHz = (rTitle == "Cutoff" or rTitle == "Min Cutoff" or rTitle == "Max Cutoff" or rTitle == "Center" or rTitle == "Min Frequency" or rTitle == "Max Frequency")
                local ch = 52
                if y + ch > topY and y < bottomY then
                    drawSliderCard(x, y, cw, rTitle, f, curAccent, {
                        unit = isHz and "Hz" or "",
                        stepInc = isHz and 5 or 1,
                        snap = isHz and 5 or 1,
                    })
                end
                y = y + ch + 5
            else
                local ch = 42
                if y + ch > topY and y < bottomY then
                    drawSettingCard(x, y, cw, rTitle, f, curAccent)
                end
                y = y + ch + 5
            end
        end
    end

    local pActs = Controller.pageActions()
    if #pActs > 0 then
        y = y + 4
        for i = 1, #pActs do
            local act = pActs[i]
            local bh = 40
            if y + bh > topY and y < bottomY then
                T.button(x, y, cw, bh, act.title or act.t, T.BG_CARD_ALT, T.COL_ERR, T.TXT_MAIN, T.COL_ERR, T.FL_BOLD)
                addHit(x, y, cw, bh, function()
                    if not Controller.saving then act.f() end
                end, 1)
            end
            y = y + bh + 6
        end
    end

    local totalH = (y + scrollY) - topY + 6
    maxScroll = math.max(0, totalH - (bottomY - topY))
    if scrollY > maxScroll then scrollY = maxScroll end
end

-- ============================================================================
-- Chrome: Header, Sidebar, Sub-tabs, Footer
-- ============================================================================

local function hasLvglSupport()
    if lvgl == nil then return false end
    local _, _, major, minor, rev, osname = getVersion()
    if osname ~= "EdgeTX" or not major then return false end
    if major > 2 then return true end
    if major == 2 and minor > 12 then return true end
    if major == 2 and minor == 12 and (rev or 0) >= 1 then return true end
    if major == 2 and minor == 11 and (rev or 0) >= 7 then return true end
    return false
end

local function saveUiPref(mode)
    local f = io.open("/SCRIPTS/BF/ui.cfg", "w")
    if f then
        io.write(f, mode)
        io.close(f)
    end
end

local function drawSettingsMenu()
    hitBoxes = {}
    local hasLvgl = hasLvglSupport()
    local w = math.min(280, T.W - 24)
    local h = hasLvgl and 196 or 158
    local x, y = math.floor((T.W - w) / 2), math.floor((T.H - h) / 2)

    -- Backdrop tap closes Settings; modal body absorbs misses inside the card
    addHit(0, 0, T.W, T.H, function() menuOpen = false; focusIdx = 0 end, 8, false)
    addHit(x, y, w, h, function() end, 8, false)

    T.card(x, y, w, h, T.BF_ORANGE, T.BORDER_HI)
    T.text(x + 12, y + 10, "Settings", T.TXT_MAIN, T.FL_BOLD)

    local rowY = y + 36
    local langLbl = (T.gfx.lang == "fr") and "Language: Francais" or "Language: English"
    T.button(x + 12, rowY, w - 24, 32, langLbl, T.BG_BTN, T.BORDER_HI, T.TXT_MAIN, T.COL_CYAN, T.FL_SML)
    addHit(x + 12, rowY, w - 24, 32, function()
        T.gfx.save(T.gfx.lang == "fr" and "en" or "fr")
    end, 9)
    rowY = rowY + 38

    local stLbl = stickNavEnabled and "Stick nav: ON" or "Stick nav: OFF"
    T.button(x + 12, rowY, w - 24, 32, stLbl, stickNavEnabled and T.BG_BTN_ACT or T.BG_BTN, T.BORDER_HI, T.TXT_MAIN, stickNavEnabled and T.COL_AMBER or T.COL_SLATE, T.FL_SML)
    addHit(x + 12, rowY, w - 24, 32, function()
        saveStickNavPref(not stickNavEnabled)
        stickBlockedByThr = false
        lockAllSticks()
    end, 9)
    rowY = rowY + 38

    if hasLvgl then
        T.button(x + 12, rowY, w - 24, 32, "UI: Use LVGL (reopen)", T.BG_BTN, T.BORDER_HI, T.TXT_MAIN, T.COL_OK, T.FL_SML)
        addHit(x + 12, rowY, w - 24, 32, function()
            saveUiPref("lvgl")
            menuOpen = false
            shouldExit = true
        end, 9)
        rowY = rowY + 38
    end

    T.button(x + 12, rowY, w - 24, 28, "Close", T.BG_CARD, T.BORDER_HI, T.TXT_MAIN, nil, T.FL_SML)
    addHit(x + 12, rowY, w - 24, 28, function() menuOpen = false; focusIdx = 0 end, 9)
end

local function drawHeader()
    T.fill(0, 0, T.W, T.HEADER_H - 2, T.BG_HEADER)
    T.fill(0, T.HEADER_H - 2, T.W, 2, T.BF_ORANGE)

    T.badge(6, 6, 30, 24, "BF", T.BF_ORANGE, T.TXT_DARK, T.FL_BOLD)

    local title = "BETAFLIGHT"
    if activeCat == "tools" then
        title = "FC TOOLS"
    elseif Controller.state == status.pages and Controller.Page and Controller.Page.title then
        if Controller.Page.title == "Simplified Tuning" then
            title = (sliderScope == "filter") and "Filter sliders" or "PID sliders"
        else
            title = Controller.Page.title
        end
    end

    local sub = string.format("%s | API %.2f", Status.firmwareShort(), apiVersion or 0)
    if Controller.saving then
        sub = Controller.retrying() and "Retrying..." or "Saving to EEPROM..."
    elseif not Controller.hasTelemetry() then
        sub = "No telemetry"
    elseif stickBlockedByThr then
        sub = "Lower throttle (sticks locked)"
    elseif Controller.state == status.pages and not pageReady(Controller.Page) then
        sub = "Loading MSP..."
    elseif Status.fcStatus.loaded then
        sub = string.format("%s | P%d / R%d", Status.firmwareShort(), Status.fcStatus.pidProfile, Status.fcStatus.rateProfile)
    end

    T.text(42, 2,  title, T.TXT_MAIN,  T.FL_BOLD)
    T.text(42, 20, sub,   T.TXT_MUTED, T.FL_SML)

    local dirtyN = (Controller.state == status.pages) and Status.dirtyCount() or 0
    if dirtyN > 0 then
        local dx = T.W - 262
        T.badge(dx, 7, 84, 22, "* " .. dirtyN .. " MOD", T.COL_AMBER, T.TXT_DARK, T.FL_SML)
    end

    local telem = Controller.hasTelemetry()
    local telW = 86
    local telX = T.W - telW - 48
    T.badge(telX, 6, telW, 24, telem and ("OK " .. getRSSI()) or "NO LINK", telem and T.COL_OK or T.COL_ERR, T.TXT_DARK, T.FL_BOLD)

    T.button(telX - 34, 6, 28, 24, "...", T.BG_BTN, T.BORDER, T.TXT_MUTED, nil, T.FL_SML)
    addHit(telX - 34, 6, 28, 24, function() menuOpen = true; focusIdx = 0 end, 2)

    local ex = T.W - 42
    T.button(ex, 4, 36, 28, "X", T.BG_BTN, T.BORDER_HI, T.TXT_MAIN, nil, T.FL_BOLD)
    addHit(ex, 4, 36, 28, function()
        if pendingConfirm then
            cancelPendingConfirm()
        elseif pendingNav then
            pendingNav = nil
        elseif editField then
            closeEditor(true)
        elseif Controller.state == status.pages then
            selectCategory("dash")
        else
            shouldExit = true
        end
    end, 2, false)
end

local function drawSidebar()
    local cats = activeCategories()
    local sideH = T.H - T.HEADER_H
    T.fill(0, T.HEADER_H, T.SIDEBAR_W, sideH, T.BG_SIDEBAR)
    T.fill(T.SIDEBAR_W - 1, T.HEADER_H, 1, sideH, T.BORDER)

    local n = #cats
    local padTop = 4
    local gap = 3
    local btnH = math.min(34, math.floor((sideH - padTop * 2 - gap * (n - 1)) / n))

    for i = 1, n do
        local cat = cats[i]
        local by = T.HEADER_H + padTop + (i - 1) * (btnH + gap)
        local isAct = (activeCat == cat.id)
        local bg = isAct and T.BG_BTN_ACT or T.BG_CARD
        local bd = isAct and cat.color or T.BORDER
        T.fill(4, by, T.SIDEBAR_W - 9, btnH, bg)
        T.frame(4, by, T.SIDEBAR_W - 9, btnH, bd, 1)
        T.fill(4, by + 1, 4, btnH - 2, isAct and cat.color or T.BG_TRACK)
        T.text(13, by + math.floor((btnH - 17) / 2), cat.label, isAct and T.TXT_MAIN or T.TXT_MUTED, isAct and T.FL_BOLD or T.FL_STD)
        addHit(2, by, T.SIDEBAR_W - 4, btnH, function() selectCategory(cat.id) end, 2)
    end
end

local function drawSubTabs(topY)
    if Controller.state ~= status.pages then return 0 end
    local pages = pagesInCategory(activeCat)
    if #pages <= 1 then return 0 end

    local rowsCount = (#pages > 4) and 2 or 1
    local rowH = (rowsCount == 2) and 26 or 32
    local barH = rowsCount * rowH + 4

    T.fill(T.CONTENT_X, topY, T.CONTENT_W, barH, T.BG_SUBBAR)
    T.fill(T.CONTENT_X, topY + barH - 1, T.CONTENT_W, 1, T.BORDER)

    local perRow = math.ceil(#pages / rowsCount)
    local gap = 4
    local tabW = math.floor((T.CONTENT_W - 12 - gap * (perRow - 1)) / perRow)

    local catCol = T.BF_ORANGE
    for i = 1, #CATEGORY_DEFS do
        if CATEGORY_DEFS[i].id == activeCat then catCol = CATEGORY_DEFS[i].color break end
    end

    for i = 1, #pages do
        local p = pages[i]
        local r = math.floor((i - 1) / perRow)
        local c = (i - 1) % perRow
        local tx = T.CONTENT_X + 6 + c * (tabW + gap)
        local ty = topY + 2 + r * rowH
        local th = rowH - 3
        local isAct = (Controller.currentPage == p.index) and (p.scope == nil or p.scope == sliderScope)

        T.fill(tx, ty, tabW, th, isAct and T.BG_BTN_ACT or T.BG_CARD)
        T.frame(tx, ty, tabW, th, isAct and catCol or T.BORDER, 1)
        if isAct then T.fill(tx + 1, ty + th - 3, tabW - 2, 2, catCol) end
        T.text(tx + math.floor(tabW / 2), ty + math.floor((th - 13) / 2), p.short, isAct and T.TXT_MAIN or T.TXT_MUTED, bit32.bor(T.FL_SML, T.FL_CENTER))
        addHit(tx, ty, tabW, th, function()
            if not isAct then
                openPageIndex(p.index, p.scope, activeCat)
            end
        end, 2)
    end

    return barH
end

local function drawFooter()
    local fy = T.H - T.FOOTER_H
    local dirtyN = Status.dirtyCount()
    local dirty = dirtyN > 0

    T.fill(T.CONTENT_X, fy, T.CONTENT_W, T.FOOTER_H, T.BG_HEADER)
    T.fill(T.CONTENT_X, fy, T.CONTENT_W, 2, dirty and T.COL_AMBER or T.BORDER)

    local rx = T.CONTENT_X + 6
    local rw = 94
    local bh = 34
    local by = fy + 5

    T.button(rx, by, rw, bh, "Reload", T.BG_BTN, T.BORDER_HI, T.TXT_MAIN, nil, T.FL_SML)
    addHit(rx, by, rw, bh, function()
        if not Controller.saving then
            closeEditor(true)
            local dn = Status.dirtyCount()
            if dn > 0 then
                openConfirm({
                    title  = "DISCARD CHANGES",
                    label  = string.format("Discard %d change(s)?", dn),
                    detail = "Reload from controller",
                    color  = T.COL_ERR,
                    okText = "RELOAD",
                    onOk   = function() Controller.reload() end,
                })
            else
                Controller.reload()
            end
        end
    end, 2)

    local nextX = rx + rw + 6
    if maxScroll > 0 then
        T.button(nextX, by, 30, bh, "^", T.BG_BTN, T.BORDER_HI, T.TXT_MAIN, nil, T.FL_BOLD)
        addHit(nextX, by, 30, bh, function() scrollY = math.max(0, scrollY - 80) end, 2, false)
        nextX = nextX + 34
        T.button(nextX, by, 30, bh, "v", T.BG_BTN, T.BORDER_HI, T.TXT_MAIN, nil, T.FL_BOLD)
        addHit(nextX, by, 30, bh, function() scrollY = math.min(maxScroll, scrollY + 80) end, 2, false)
        nextX = nextX + 36
    end

    local sw = (T.W - 8) - nextX
    local saveBg, saveBd, saveTxtCol, saveLbl
    if Controller.saving then
        saveBg, saveBd, saveTxtCol = T.COL_CYAN, T.COL_CYAN, T.TXT_DARK
        saveLbl = Controller.retrying() and "Retrying..." or "Saving..."
    elseif dirty then
        saveBg, saveBd, saveTxtCol = T.COL_AMBER, T.BF_ORANGE, T.TXT_DARK
        saveLbl = string.format("* SAVE (%d)", dirtyN)
    else
        saveBg, saveBd, saveTxtCol = T.BG_BTN, T.COL_OK, T.TXT_MAIN
        saveLbl = "Save"
    end

    T.button(nextX, by, sw, bh, saveLbl, saveBg, saveBd, saveTxtCol, nil, T.FL_BOLD)
    addHit(nextX, by, sw, bh, function()
        if Controller.Page and Controller.Page.write and not Controller.saving then
            closeEditor(true)
            local dn = Status.dirtyCount()
            local pTitle = (Controller.Page and Controller.Page.title) or "Page"
            openConfirm({
                title  = "CONFIRM SAVE",
                label  = (dn > 0) and string.format("Save %d change(s)?", dn) or ("Save " .. pTitle .. " ?"),
                detail = "Writing EEPROM to FC (" .. pTitle .. ")",
                color  = T.COL_AMBER,
                okText = "SAVE",
                onOk   = function() Controller.savePage() end,
            })
        end
    end, 2)
end

local function drawScrollbar(topY, bottomY)
    if maxScroll <= 0 then return end
    local trackH = bottomY - topY - 8
    if trackH < 20 then return end
    local sx = T.W - 7
    local sy = topY + 4
    T.fill(sx, sy, 4, trackH, T.BG_TRACK)
    local thumbH = math.max(18, math.floor(trackH * ((bottomY - topY) / (bottomY - topY + maxScroll))))
    local thumbY = sy + math.floor((trackH - thumbH) * (scrollY / maxScroll))
    T.fill(sx, thumbY, 4, thumbH, T.BF_ORANGE)
end

-- ============================================================================
-- Overlays: Numeric Touch Tuner, Choice Picker, Unsaved Prompt, Init, Confirm
-- ============================================================================

local function smartBigStep(f)
    local scale = f.scale or 1
    local mult = math.abs(f.mult or 1)
    local span = (f.max or 255) - (f.min or 0)
    local rawStep
    if span >= 2000 then
        rawStep = math.max(100, 10 * mult)
    elseif span >= 500 then
        rawStep = math.max(50, 5 * mult)
    elseif span >= 100 then
        rawStep = 10 * mult
    elseif span >= 30 then
        rawStep = 5 * mult
    else
        rawStep = 2 * mult
    end
    rawStep = math.max(mult, math.floor(rawStep / mult + 0.5) * mult)
    return rawStep / scale
end

local function drawNumericEditor()
    local f = editField
    local ey = T.H - 134
    local eh = 134
    local ex = T.CONTENT_X + 2
    local ew = T.CONTENT_W - 4
    local col = (editMeta and editMeta.color) or T.BF_ORANGE

    -- Full-screen backdrop cancels cleanly; editor body absorbs misses inside the card
    addHit(0, T.HEADER_H, T.W, T.H - T.HEADER_H, function() closeEditor(true) end, 3, false)
    addHit(ex, ey, ew, eh, function() end, 3, false)

    T.fill(ex, ey, ew, eh, T.BG_HEADER)
    T.frame(ex, ey, ew, eh, col, 2)
    T.fill(ex, ey, ew, 3, col)

    local scale = f.scale or 1
    local minV = (f.min or 0) / scale
    local maxV = (f.max or 255) / scale
    local curV = f.value or minV
    local bigStep = smartBigStep(f)
    if (f.mult or 1) < 0 then bigStep = -bigStep end

    T.text(ex + 10, ey + 9, (editMeta and editMeta.title) or "Editing", col, T.FL_SML)
    T.text(ex + ew - 10, ey + 5, formatFieldValue(f), T.TXT_MAIN, bit32.bor(T.FL_MID, T.FL_RIGHT))

    local slX, slY, slW, slH = ex + 10, ey + 34, ew - 20, 18
    local ratio = (maxV > minV) and ((curV - minV) / (maxV - minV)) or 0
    T.bar(slX, slY, slW, slH, ratio, col)
    T.frame(slX, slY, slW, slH, T.BORDER_HI, 1)
    T.text(slX + 4, slY + 2, tostring(minV), T.TXT_MAIN, T.FL_SML)
    T.text(slX + slW - 4, slY + 2, tostring(maxV), T.TXT_MAIN, bit32.bor(T.FL_SML, T.FL_RIGHT))
    local edCfg = { field = f, x = slX, w = slW, minV = minV, maxV = maxV }
    addHit(slX, slY - 4, slW, slH + 8, function(tx) applySliderAtX(edCfg, tx) end, 4, false, edCfg)

    local by, bh, gap = ey + 58, 36, 5
    local bw = math.floor((ew - 20 - gap * 4) / 5)
    local absBig = math.abs(bigStep)
    local lblBig
    if scale > 1 then
        lblBig = string.format("%." .. decimalsOf(scale) .. "f", absBig)
    else
        lblBig = tostring(math.floor(absBig + 0.5))
    end

    local btns = {
        { txt = "-" .. lblBig, bg = T.BG_BTN, fn = function() Controller.setFieldValue(f, (f.value or 0) - bigStep) end },
        { txt = "-",           bg = T.BG_BTN, fn = function() Controller.incFieldValue(f, -1) end },
        { txt = "Reset",       bg = T.BG_CARD, fn = function() Status.resetField(f); cachedPageRef = nil end },
        { txt = "+",           bg = T.BG_BTN, fn = function() Controller.incFieldValue(f, 1) end },
        { txt = "+" .. lblBig, bg = T.BG_BTN, fn = function() Controller.setFieldValue(f, (f.value or 0) + bigStep) end },
    }
    for i = 1, 5 do
        local bx = ex + 10 + (i - 1) * (bw + gap)
        T.button(bx, by, bw, bh, btns[i].txt, btns[i].bg, T.BORDER_HI, T.TXT_MAIN, nil, T.FL_BOLD)
        addHit(bx, by, bw, bh, btns[i].fn, 4)
    end

    local okW = math.floor((ew - 26) / 2)
    T.button(ex + 10, ey + 98, okW, 30, "Cancel", T.BG_CARD, T.BORDER_HI, T.TXT_MAIN, nil, T.FL_SML)
    addHit(ex + 10, ey + 98, okW, 30, function() closeEditor(true) end, 4)

    T.button(ex + 16 + okW, ey + 98, okW, 30, "APPLY", col, col, T.TXT_DARK, nil, T.FL_BOLD)
    addHit(ex + 16 + okW, ey + 98, okW, 30, function() commitNumericEditor() end, 4)
end

local function drawChoiceEditor()
    local f = editField
    local base = f.min or 0
    local opts = {}
    for i = base, f.max or 255 do
        opts[#opts + 1] = { val = i, label = tostring(f.table[i]) }
    end

    local cols = (#opts <= 4) and 2 or 3
    local rows = math.ceil(#opts / cols)
    local btnH, gap = 34, 6
    local mw = math.min(350, T.CONTENT_W - 12)
    local mh = math.min(T.H - T.HEADER_H - 16, 44 + rows * (btnH + gap) + 38)
    local mx = T.CONTENT_X + math.floor((T.CONTENT_W - mw) / 2)
    local my = T.HEADER_H + math.floor((T.H - T.HEADER_H - mh) / 2)
    local col = (editMeta and editMeta.color) or T.BF_ORANGE

    local availH = (mh - 36 - 38)
    local maxRows = math.max(1, math.floor((availH + gap) / (btnH + gap)))
    local perPage = cols * maxRows
    local totalPages = math.max(1, math.ceil(#opts / perPage))
    if choicePage < 1 then choicePage = 1 elseif choicePage > totalPages then choicePage = totalPages end

    local startIdx = (choicePage - 1) * perPage + 1
    local endIdx = math.min(#opts, startIdx + perPage - 1)

    addHit(0, T.HEADER_H, T.W, T.H - T.HEADER_H, function() closeEditor(true) end, 3, false)
    addHit(mx, my, mw, mh, function() end, 3, false)

    T.fill(mx, my, mw, mh, T.BG_HEADER)
    T.frame(mx, my, mw, mh, col, 2)
    T.fill(mx, my, mw, 3, col)
    local hdrTitle = (editMeta and editMeta.title) or "Select"
    if totalPages > 1 then
        hdrTitle = hdrTitle .. " (" .. choicePage .. "/" .. totalPages .. ")"
    end
    T.text(mx + math.floor(mw / 2), my + 10, hdrTitle, col, bit32.bor(T.FL_BOLD, T.FL_CENTER))

    local bw = math.floor((mw - 20 - gap * (cols - 1)) / cols)
    for i = startIdx, endIdx do
        local o = opts[i]
        local slot = i - startIdx
        local r = math.floor(slot / cols)
        local c = slot % cols
        local bx = mx + 10 + c * (bw + gap)
        local by = my + 36 + r * (btnH + gap)
        local isSel = (f.value == o.val)
        T.button(bx, by, bw, btnH, o.label, isSel and col or T.BG_BTN, isSel and col or T.BORDER_HI, isSel and T.TXT_DARK or T.TXT_MAIN, nil, T.FL_SML)
        addHit(bx, by, bw, btnH, function()
            local ov = f.value
            local oldSnap = editSnapshot or snapshotPageState(Controller.Page)
            local title = (editMeta and editMeta.title) or f.t or "Choice"
            local cCol = col
            closeEditor(false)
            if o.val ~= ov then
                confirmFieldChange(f, title, ov, o.val, cCol, nil, oldSnap, nil)
            end
        end, 4)
    end

    local botY = my + mh - 34
    if totalPages > 1 then
        local navW = 46
        local closeW = mw - 20 - navW * 2 - 12
        T.button(mx + 10, botY, navW, 28, "<", T.BG_BTN, T.BORDER_HI, T.TXT_MAIN, nil, T.FL_BOLD)
        addHit(mx + 10, botY, navW, 28, function()
            choicePage = (choicePage <= 1) and totalPages or (choicePage - 1)
            focusIdx = 1
        end, 4)

        T.button(mx + 10 + navW + 6, botY, closeW, 28, "Close", T.BG_CARD, T.BORDER_HI, T.TXT_MAIN, nil, T.FL_SML)
        addHit(mx + 10 + navW + 6, botY, closeW, 28, function() closeEditor(true) end, 4)

        T.button(mx + mw - 10 - navW, botY, navW, 28, ">", T.BG_BTN, T.BORDER_HI, T.TXT_MAIN, nil, T.FL_BOLD)
        addHit(mx + mw - 10 - navW, botY, navW, 28, function()
            choicePage = (choicePage >= totalPages) and 1 or (choicePage + 1)
            focusIdx = 1
        end, 4)
    else
        T.button(mx + 10, botY, mw - 20, 28, "Close", T.BG_CARD, T.BORDER_HI, T.TXT_MAIN, nil, T.FL_SML)
        addHit(mx + 10, botY, mw - 20, 28, function() closeEditor(true) end, 4)
    end
end

local function drawUnsavedModal()
    local mw, mh = math.min(340, T.W - 24), 196
    local mx = math.floor((T.W - mw) / 2)
    local my = math.floor((T.H + T.HEADER_H - mh) / 2)

    -- Block taps outside and inside empty areas of the modal
    addHit(0, T.HEADER_H, T.W, T.H - T.HEADER_H, function() pendingNav = nil end, 4, false)
    addHit(mx, my, mw, mh, function() end, 4, false)

    T.fill(mx, my, mw, mh, T.BG_HEADER)
    T.frame(mx, my, mw, mh, T.COL_AMBER, 2)
    T.fill(mx, my, mw, 4, T.COL_AMBER)

    T.text(mx + math.floor(mw / 2), my + 12, "UNSAVED CHANGES", T.COL_AMBER, bit32.bor(T.FL_BOLD, T.FL_CENTER))
    T.text(mx + math.floor(mw / 2), my + 36, string.format("%d modified setting(s).", Status.dirtyCount()), T.TXT_MAIN, bit32.bor(T.FL_SML, T.FL_CENTER))

    T.button(mx + 16, my + 60, mw - 32, 38, "Save now", T.COL_AMBER, T.BF_ORANGE, T.TXT_DARK, nil, T.FL_BOLD)
    addHit(mx + 16, my + 60, mw - 32, 38, function()
        pendingNav = nil
        Controller.savePage()
    end, 5)

    T.button(mx + 16, my + 104, mw - 32, 36, "Discard and leave page", T.BG_CARD, T.COL_ERR, T.TXT_MAIN, T.COL_ERR, T.FL_BOLD)
    addHit(mx + 16, my + 104, mw - 32, 36, function()
        local fn = pendingNav
        pendingNav = nil
        Controller.reload()
        if fn then fn() end
    end, 5)

    T.button(mx + 16, my + 146, mw - 32, 34, "Cancel (stay)", T.BG_BTN, T.BORDER_HI, T.TXT_MAIN, nil, T.FL_BOLD)
    addHit(mx + 16, my + 146, mw - 32, 34, function() pendingNav = nil end, 5)
end

local function drawConfirmActionModal()
    local pc = pendingConfirm
    if not pc then return end

    local mw = math.min(358, T.W - 20)
    local mh = 158
    local mx = math.floor((T.W - mw) / 2)
    local my = math.floor((T.H + T.HEADER_H - mh) / 2)
    local col = pc.color or T.COL_AMBER

    -- Backdrop tap cancels safely; modal body absorbs misses inside the card
    addHit(0, T.HEADER_H, T.W, T.H - T.HEADER_H, cancelPendingConfirm, 5, false)
    addHit(mx, my, mw, mh, function() end, 5, false)

    T.fill(mx, my, mw, mh, T.BG_HEADER)
    T.frame(mx, my, mw, mh, col, 2)
    T.fill(mx, my, mw, 4, col)

    T.text(mx + math.floor(mw / 2), my + 11, pc.title or "CONFIRM CHANGE", col, bit32.bor(T.FL_BOLD, T.FL_CENTER))
    T.text(mx + math.floor(mw / 2), my + 36, pc.label or "", T.TXT_MAIN, bit32.bor(T.FL_BOLD, T.FL_CENTER))

    -- Highlighted Old --> New diff box
    T.fill(mx + 14, my + 60, mw - 28, 30, T.BG_CARD_ALT)
    T.frame(mx + 14, my + 60, mw - 28, 30, T.BORDER_HI, 1)
    T.text(mx + math.floor(mw / 2), my + 67, pc.detail or "", T.BF_ORANGE, bit32.bor(T.FL_SML, T.FL_CENTER))

    local bw = math.floor((mw - 36) / 2)
    local by = my + mh - 48
    -- Left = Annuler (focusIdx 1 by default for safety), Right = CONFIRMER (focusIdx 2)
    T.button(mx + 12, by, bw, 38, "Cancel", T.BG_BTN, T.BORDER_HI, T.TXT_MAIN, nil, T.FL_BOLD)
    addHit(mx + 12, by, bw, 38, cancelPendingConfirm, 6)

    T.button(mx + 24 + bw, by, bw, 38, pc.okText or "CONFIRM", T.COL_OK, T.COL_OK, T.TXT_DARK, nil, T.FL_BOLD)
    addHit(mx + 24 + bw, by, bw, 38, acceptPendingConfirm, 6)
end

local function drawInitScreen()
    T.fill(0, 0, T.W, T.H, T.BG_APP)
    drawHeader()
    local cw, ch = math.min(350, T.W - 28), 128
    local cx = math.floor((T.W - cw) / 2)
    local cy = math.floor((T.H + T.HEADER_H - ch) / 2)
    T.fill(cx, cy, cw, ch, T.BG_CARD)
    T.frame(cx, cy, cw, ch, T.BORDER_HI, 1)
    T.fill(cx, cy, cw, 4, T.BF_ORANGE)

    T.text(cx + math.floor(cw / 2), cy + 18, "CONNECTING TO CONTROLLER", T.BF_ORANGE, bit32.bor(T.FL_BOLD, T.FL_CENTER))
    T.text(cx + math.floor(cw / 2), cy + 52, Controller.initText(), T.TXT_MAIN, T.FL_CENTER)
    T.text(cx + math.floor(cw / 2), cy + 88, "CRSF / ELRS / S.Port link required", T.TXT_MUTED, bit32.bor(T.FL_SML, T.FL_CENTER))
end

local function drawConfirmScreen()
    T.fill(0, 0, T.W, T.H, T.BG_APP)
    drawHeader()
    local Page = Controller.Page
    local cw, ch = math.min(360, T.W - 24), 200
    local cx = math.floor((T.W - cw) / 2)
    local cy = math.floor((T.H + T.HEADER_H - ch) / 2)

    T.fill(cx, cy, cw, ch, T.BG_CARD)
    T.frame(cx, cy, cw, ch, T.BF_ORANGE, 2)
    T.fill(cx, cy, cw, 4, T.BF_ORANGE)

    T.text(cx + math.floor(cw / 2), cy + 12, (Page and Page.title) or "Confirmation", T.BF_ORANGE, bit32.bor(T.FL_BOLD, T.FL_CENTER))
    local ly = cy + 40
    if Page and Page.labels then
        for i = 1, #Page.labels do
            T.text(cx + math.floor(cw / 2), ly, Page.labels[i].t or "", T.TXT_MAIN, bit32.bor(T.FL_SML, T.FL_CENTER))
            ly = ly + 18
        end
    end

    -- Backdrop tap outside dialog cancels safely
    addHit(0, T.HEADER_H, T.W, T.H - T.HEADER_H, function()
        Controller.confirmCancel()
        focusIdx = 0
        lockAllSticks()
    end, 4, false)

    -- Left = Annuler (index 1, safe default), Right = Confirmer (index 2)
    local bw = math.floor((cw - 36) / 2)
    T.button(cx + 12, cy + ch - 52, bw, 40, "Cancel", T.BG_BTN, T.BORDER_HI, T.TXT_MAIN, nil, T.FL_BOLD)
    addHit(cx + 12, cy + ch - 52, bw, 40, function()
        Controller.confirmCancel()
        focusIdx = 0
        lockAllSticks()
    end, 5)

    T.button(cx + 24 + bw, cy + ch - 52, bw, 40, "Confirm", T.COL_OK, T.COL_OK, T.TXT_DARK, nil, T.FL_BOLD)
    addHit(cx + 24 + bw, cy + ch - 52, bw, 40, function()
        Controller.confirmAccept()
        focusIdx = 0
        lockAllSticks()
    end, 5)
end

local function drawFocusRing()
    if focusIdx <= 0 then return end
    local list = focusableList()
    if #list == 0 then focusIdx = 0 return end
    if focusIdx > #list then focusIdx = #list end
    local b = list[focusIdx]
    T.frame(b.x, b.y, b.w, b.h, T.BF_ORANGE, 2)
end

-- ============================================================================
-- Input handling: Instant Touch + Direct Slider Drag + Full Rotary Wheel
-- ============================================================================

local function finishActiveSlider()
    local sl = activeSlider
    if not sl then return end
    local origVal = activeSliderOrigVal
    local origSnap = activeSliderSnap
    activeSlider = nil
    activeSliderOrigVal = nil
    activeSliderSnap = nil
    dragActive = false
    if sl.isInline and origVal ~= nil and sl.field.value ~= origVal then
        local newVal = sl.field.value
        local newSnap = snapshotPageState(Controller.Page)
        confirmFieldChange(sl.field, sl.title, origVal, newVal, sl.color, sl.unit, origSnap, newSnap)
    else
        postEditField(sl.field)
    end
end

local function handleTouch(event, touchState)
    if event == 0 or event == nil then return end

    local tx, ty
    if event == EVT_TOUCH_BREAK then
        -- EdgeTX 2.11+ BREAK carries no coordinates; reuse the last FIRST/SLIDE position.
        tx, ty = lastTouchX, lastTouchY
    else
        tx = touchState and touchState.x or lastTouchX
        ty = touchState and touchState.y or lastTouchY
        if touchState and touchState.x and touchState.y then
            lastTouchX = touchState.x
            lastTouchY = touchState.y
        end
    end

    if event == EVT_TOUCH_FIRST then
        dragActive = true
        dragStartX = tx
        dragStartY = ty
        dragLastY = ty
        dragMoved = false
        tapHandled = false
        activeSlider = nil

        -- Check if finger landed directly on a draggable slider (only when no blocking modal is open)
        local modalFloor = menuOpen and 8 or (pendingConfirm and 5 or (pendingNav and 4 or (editField and 3 or 1)))
        local topHit = findHit(tx, ty, modalFloor)
        if topHit and topHit.sliderCfg and not pendingConfirm and not pendingNav and not menuOpen then
            activeSlider = topHit.sliderCfg
            activeSliderOrigVal = activeSlider.field.value
            activeSliderSnap = snapshotPageState(Controller.Page)
            applySliderAtX(activeSlider, tx)
            tapHandled = true
            return
        end

        -- Instant response on fixed chrome, modals, and non-scrollable screens
        local minL = menuOpen and 8 or ((maxScroll == 0 or pendingConfirm ~= nil or editField ~= nil or pendingNav ~= nil or Controller.state == status.confirm) and 1 or 2)
        if dispatchTap(tx, ty, minL) then
            tapHandled = true
        end

    elseif event == EVT_TOUCH_SLIDE then
        if activeSlider then
            applySliderAtX(activeSlider, tx)
            tapHandled = true
            return
        end

        if not tapHandled and touchState and touchState.y then
            if not dragActive then
                dragActive = true
                dragStartX = touchState.startX or tx
                dragStartY = touchState.startY or ty
                dragLastY = ty
            end
            local dy = ty - dragLastY
            dragLastY = ty
            if math.abs(ty - dragStartY) > 20 or math.abs(tx - dragStartX) > 20 then
                dragMoved = true
            end
            if not menuOpen and not pendingConfirm and not editField and not pendingNav and tx >= T.CONTENT_X and ty >= contentClipTop and ty <= contentClipBottom and maxScroll > 0 then
                scrollY = scrollY - dy
                if scrollY < 0 then scrollY = 0 end
                if scrollY > maxScroll then scrollY = maxScroll end
            end
        end

    elseif event == EVT_TOUCH_TAP or event == EVT_TOUCH_BREAK then
        -- Unified release rule across EdgeTX 2.8-2.10 (TAP or BREAK) and 2.11+ (BREAK then TAP):
        -- tapHandled & dragMoved reset only on EVT_TOUCH_FIRST so a press fires at most once.
        if activeSlider then
            finishActiveSlider()
            tapHandled = true
            return
        end

        if not tapHandled and not dragMoved then
            local minL = menuOpen and 8 or 1
            if dispatchTap(tx, ty, minL) then
                tapHandled = true
            end
        end
        if event == EVT_TOUCH_BREAK then
            dragActive = false
        end
    end
end

-- Shared focus movement helper for both Rotary Wheel and Radio Sticks
local function stepFocus(delta)
    local list = focusableList()
    if #list == 0 then
        if maxScroll > 0 then
            scrollY = math.max(0, math.min(maxScroll, scrollY + delta * 40))
        end
        return
    end

    if focusIdx <= 0 then
        if delta > 0 then
            -- Jump straight to the first content item (layer 1) if present
            local firstContent = 1
            for i = 1, #list do
                if list[i].layer == 1 then
                    firstContent = i
                    break
                end
            end
            focusIdx = firstContent
        else
            -- Flick Up from idle jumps to last item (e.g. Sauvegarder)
            focusIdx = #list
        end
    else
        local cur = list[focusIdx]
        -- If at edge of visible scrollable content and more cards exist off-screen, scroll to reveal them
        if cur and cur.layer == 1 and maxScroll > 0 then
            local nxtIdx = (delta > 0) and (focusIdx + 1) or (focusIdx - 1)
            local nxt = list[nxtIdx]
            if delta > 0 and scrollY < maxScroll and (not nxt or nxt.layer ~= 1) then
                scrollY = math.min(maxScroll, scrollY + 54)
                return
            elseif delta < 0 and scrollY > 0 and (not nxt or nxt.layer ~= 1) then
                scrollY = math.max(0, scrollY - 54)
                return
            end
        end

        if delta > 0 then
            focusIdx = (focusIdx % #list) + 1
        else
            focusIdx = (focusIdx <= 1) and #list or (focusIdx - 1)
        end
    end

    local b = list[focusIdx]
    if b and b.layer == 1 and maxScroll > 0 then
        if b.y + b.h > contentClipBottom - 16 then
            scrollY = math.min(maxScroll, scrollY + (b.y + b.h - contentClipBottom) + 22)
        elseif b.y < contentClipTop + 16 then
            scrollY = math.max(0, scrollY - (contentClipTop - b.y) - 22)
        end
    end
end

local function navPageStep(delta)
    if Controller.state == status.init then return end
    if Controller.state == status.pages and not Controller.saving then
        performNav(function()
            if delta < 0 then
                Controller.prevPage()
            else
                Controller.nextPage()
            end
            syncCategoryFromPage()
            scrollY = 0
            focusIdx = 0
            cachedPageRef = nil
            lockAllSticks()
        end)
    else
        stepCategory(delta)
        lockAllSticks()
    end
end

local function handleKeys(event)
    if event == 0 or event == nil then return end
    if event == EVT_TOUCH_FIRST or event == EVT_TOUCH_BREAK or event == EVT_TOUCH_SLIDE or event == EVT_TOUCH_TAP then
        return
    end

    if pendingConfirm then
        local list = focusableList()
        if event == EVT_VIRTUAL_EXIT then
            cancelPendingConfirm()
        elseif (event == EVT_VIRTUAL_NEXT or event == EVT_VIRTUAL_NEXT_REPT) and #list > 0 then
            focusIdx = (focusIdx % #list) + 1
        elseif (event == EVT_VIRTUAL_PREV or event == EVT_VIRTUAL_PREV_REPT) and #list > 0 then
            focusIdx = (focusIdx <= 1) and #list or (focusIdx - 1)
        elseif event == EVT_VIRTUAL_ENTER and focusIdx >= 1 and list[focusIdx] then
            list[focusIdx].fn()
        end
        return
    end

    if pendingNav then
        local list = focusableList()
        if event == EVT_VIRTUAL_EXIT then
            pendingNav = nil
            focusIdx = 0
        elseif (event == EVT_VIRTUAL_NEXT or event == EVT_VIRTUAL_NEXT_REPT) and #list > 0 then
            focusIdx = (focusIdx % #list) + 1
        elseif (event == EVT_VIRTUAL_PREV or event == EVT_VIRTUAL_PREV_REPT) and #list > 0 then
            focusIdx = (focusIdx <= 1) and #list or (focusIdx - 1)
        elseif event == EVT_VIRTUAL_ENTER and focusIdx >= 1 and list[focusIdx] then
            list[focusIdx].fn()
            focusIdx = 0
        end
        return
    end

    if editField then
        if editMeta and editMeta.mode == "choice" then
            local list = focusableList()
            if event == EVT_VIRTUAL_EXIT then
                closeEditor(true)
            elseif (event == EVT_VIRTUAL_NEXT or event == EVT_VIRTUAL_NEXT_REPT) and #list > 0 then
                focusIdx = (focusIdx % #list) + 1
            elseif (event == EVT_VIRTUAL_PREV or event == EVT_VIRTUAL_PREV_REPT) and #list > 0 then
                focusIdx = (focusIdx <= 1) and #list or (focusIdx - 1)
            elseif event == EVT_VIRTUAL_ENTER and focusIdx >= 1 and list[focusIdx] then
                list[focusIdx].fn()
            end
        else
            if event == EVT_VIRTUAL_EXIT then
                closeEditor(true)
            elseif event == EVT_VIRTUAL_ENTER then
                commitNumericEditor()
            elseif event == EVT_VIRTUAL_INC or event == EVT_VIRTUAL_INC_REPT or event == EVT_VIRTUAL_NEXT or event == EVT_VIRTUAL_NEXT_REPT then
                Controller.incFieldValue(editField, 1)
            elseif event == EVT_VIRTUAL_DEC or event == EVT_VIRTUAL_DEC_REPT or event == EVT_VIRTUAL_PREV or event == EVT_VIRTUAL_PREV_REPT then
                Controller.incFieldValue(editField, -1)
            end
        end
        return
    end

    if Controller.state == status.confirm then
        local list = focusableList()
        if event == EVT_VIRTUAL_ENTER then
            if focusIdx >= 1 and list[focusIdx] then
                list[focusIdx].fn()
            else
                focusIdx = 1
            end
        elseif event == EVT_VIRTUAL_EXIT then
            Controller.confirmCancel()
            focusIdx = 0
            lockAllSticks()
        elseif (event == EVT_VIRTUAL_NEXT or event == EVT_VIRTUAL_NEXT_REPT) and #list > 0 then
            focusIdx = (focusIdx % #list) + 1
        elseif (event == EVT_VIRTUAL_PREV or event == EVT_VIRTUAL_PREV_REPT) and #list > 0 then
            focusIdx = (focusIdx <= 1) and #list or (focusIdx - 1)
        end
        return
    end

    if event == EVT_VIRTUAL_EXIT then
        if focusIdx > 0 then
            focusIdx = 0
        elseif Controller.state == status.pages then
            selectCategory("dash")
        else
            shouldExit = true
        end
    elseif event == EVT_VIRTUAL_NEXT or event == EVT_VIRTUAL_NEXT_REPT then
        stepFocus(1)
    elseif event == EVT_VIRTUAL_PREV or event == EVT_VIRTUAL_PREV_REPT then
        stepFocus(-1)
    elseif event == EVT_VIRTUAL_ENTER then
        local list = focusableList()
        if focusIdx >= 1 and list[focusIdx] then
            list[focusIdx].fn()
        end
    elseif event == EVT_VIRTUAL_PREV_PAGE then
        navPageStep(-1)
        killEvents(event)
    elseif event == EVT_VIRTUAL_NEXT_PAGE then
        navPageStep(1)
    end
end

-- Optional Radio Stick Navigation (OFF by default; Pitch=Up/Down, Roll=Enter/Back or -/+ in editor; Yaw never used)
local function handleSticks()
    if not stickNavEnabled then
        stickBlockedByThr = false
        return
    end
    if Controller.state == status.init or Controller.saving or activeSlider then
        return
    end
    -- Safety guard 1: block sticks unless FC armed state is freshly known and disarmed
    if not Status.isArmedKnownSafe() then
        stickBlockedByThr = false
        lockAllSticks()
        return
    end
    local now = getTime()
    if not stickInitTS then
        stickInitTS = now
        lockAllSticks()
        return
    end
    if (now - stickInitTS) < 25 then
        return
    end

    -- Safety guard 2: throttle MUST be low (<= -600) to avoid triggering Betaflight's
    -- native High-Throttle stick commands (Acc Calibration & Acc Trim on the FC).
    local thrVal = readStick("thr")
    if thrVal > -600 then
        stickBlockedByThr = true
        lockAllSticks()
        return
    end
    stickBlockedByThr = false

    -- Safety guard 3: ignore any Yaw deflection (low throttle + yaw right can arm the FC
    -- if enable_stick_arming is on) and ignore simultaneous multi-axis stick combos.
    if math.abs(readStick("rud")) >= STICK_REL then
        lockAllSticks()
        return
    end
    local activeAxes = 0
    if math.abs(readStick("ele")) >= STICK_REL then activeAxes = activeAxes + 1 end
    if math.abs(readStick("ail")) >= STICK_REL then activeAxes = activeAxes + 1 end
    if activeAxes > 1 then
        lockAllSticks()
        return
    end

    -- 0. User Confirmation Modal (every parameter edit, save, reload, reboot)
    if pendingConfirm then
        local list = focusableList()
        local ele = pollStickAxis("ele", true, false)
        local ail = pollStickAxis("ail", false, false)
        if ele ~= 0 and #list > 0 then
            if ele < 0 then
                focusIdx = (focusIdx % #list) + 1
            else
                focusIdx = (focusIdx <= 1) and #list or (focusIdx - 1)
            end
        elseif ail > 0 then
            if focusIdx >= 1 and list[focusIdx] then
                list[focusIdx].fn()
            else
                cancelPendingConfirm()
            end
        elseif ail < 0 then
            cancelPendingConfirm()
        end
        return
    end

    -- 1. Unsaved-changes modal
    if pendingNav then
        local list = focusableList()
        local ele = pollStickAxis("ele", true, false)
        local ail = pollStickAxis("ail", false, false)
        if ele ~= 0 and #list > 0 then
            if ele < 0 then
                focusIdx = (focusIdx % #list) + 1
            else
                focusIdx = (focusIdx <= 1) and #list or (focusIdx - 1)
            end
        elseif ail > 0 then
            if focusIdx >= 1 and list[focusIdx] then
                list[focusIdx].fn()
                focusIdx = 0
                lockAllSticks()
            elseif #list > 0 then
                focusIdx = 1
            end
        elseif ail < 0 then
            pendingNav = nil
            focusIdx = 0
            lockAllSticks()
        end
        return
    end

    -- 2. Confirmation screen (e.g. Acc Cal, Blackbox Erase, Board Info)
    --    Safe behavior: focusIdx defaults to 1 (Cancel); NEVER auto-accepts!
    if Controller.state == status.confirm then
        local list = focusableList()
        local ele = pollStickAxis("ele", true, false)
        local ail = pollStickAxis("ail", false, false)
        if ele ~= 0 and #list > 0 then
            if ele < 0 then
                focusIdx = (focusIdx % #list) + 1
            else
                focusIdx = (focusIdx <= 1) and #list or (focusIdx - 1)
            end
        elseif ail > 0 then
            if focusIdx >= 1 and list[focusIdx] then
                list[focusIdx].fn()
            else
                Controller.confirmCancel()
                focusIdx = 0
                lockAllSticks()
            end
        elseif ail < 0 then
            Controller.confirmCancel()
            focusIdx = 0
            lockAllSticks()
        end
        return
    end

    -- 3. Active Field Editor (Choice Grid or Numeric Tuner)
    if editField then
        if editMeta and editMeta.mode == "choice" then
            local list = focusableList()
            local ele = pollStickAxis("ele", true, false)
            local ail = pollStickAxis("ail", false, false)
            if ele ~= 0 and #list > 0 then
                if ele < 0 then
                    focusIdx = (focusIdx % #list) + 1
                else
                    focusIdx = (focusIdx <= 1) and #list or (focusIdx - 1)
                end
            elseif ail > 0 then
                if focusIdx >= 1 and list[focusIdx] then
                    list[focusIdx].fn()
                    lockAllSticks()
                elseif #list > 0 then
                    focusIdx = 1
                end
            elseif ail < 0 then
                closeEditor(true)
            end
        else
            -- Numeric editor: Roll = fine -/+, Pitch = big -/+ (use ENTER/EXIT or touch for Apply/Cancel)
            local ail = pollStickAxis("ail", true, true)
            local ele = pollStickAxis("ele", true, false)
            if ail ~= 0 then
                Controller.incFieldValue(editField, ail)
            elseif ele ~= 0 then
                local bigStep = smartBigStep(editField)
                if (editField.mult or 1) < 0 then bigStep = -bigStep end
                Controller.setFieldValue(editField, (editField.value or 0) + ele * bigStep)
            end
        end
        return
    end

    -- 4. Normal Menu / Settings Navigation (Pitch + Roll only; Yaw is never used)
    local ele = pollStickAxis("ele", true, false)
    local ail = pollStickAxis("ail", false, false)

    if ele < 0 then
        stepFocus(1)
    elseif ele > 0 then
        stepFocus(-1)
    elseif ail > 0 then
        local list = focusableList()
        if focusIdx >= 1 and list[focusIdx] then
            list[focusIdx].fn()
            lockAllSticks()
        elseif #list > 0 then
            stepFocus(1)
        end
    elseif ail < 0 then
        if focusIdx > 0 then
            focusIdx = 0
        elseif Controller.state == status.pages then
            selectCategory("dash")
            lockAllSticks()
        end
    end
end

-- ============================================================================
-- Main Frame Loop
-- ============================================================================

function UI.render(event, touchState)
    touchState = T.gfx.touch(touchState)
    if menuOpen then
        lockAllSticks()
        if event == EVT_VIRTUAL_EXIT then
            menuOpen = false
            focusIdx = 0
        elseif event == EVT_VIRTUAL_NEXT or event == EVT_VIRTUAL_NEXT_REPT then
            local list = focusableList()
            if #list > 0 then focusIdx = (focusIdx % #list) + 1 end
        elseif event == EVT_VIRTUAL_PREV or event == EVT_VIRTUAL_PREV_REPT then
            local list = focusableList()
            if #list > 0 then focusIdx = (focusIdx <= 1) and #list or (focusIdx - 1) end
        elseif event == EVT_VIRTUAL_ENTER then
            local list = focusableList()
            if focusIdx >= 1 and list[focusIdx] then
                list[focusIdx].fn()
            else
                menuOpen = false
                focusIdx = 0
            end
        else
            handleTouch(event, touchState)
        end
    elseif not Controller.saving then
        handleTouch(event, touchState)
        handleKeys(event)
        handleSticks()
    end

    if Controller.state == status.init then
        if not Controller.initStep() then
            hitBoxes = {}
            drawInitScreen()
            return shouldExit and 2 or 0
        end
    elseif Controller.state == status.mainMenu then
        Status.pollDashboardStatus()
    elseif Controller.state == status.pages then
        if Controller.saving then
            Controller.tickSaving()
        end
        Controller.selectPage()
        if not Controller.saving then
            Controller.requestPageIfNeeded()
            Status.pollArmedStatus()
        end
    elseif Controller.state == status.confirm then
        Status.pollArmedStatus()
    end

    hitBoxes = {}

    local isConf = (Controller.state == status.confirm)
    if isConf and not wasConfirmState then
        focusIdx = 1
        lockAllSticks()
    end
    wasConfirmState = isConf

    if isConf then
        drawConfirmScreen()
    else
        T.fill(0, 0, T.W, T.H, T.BG_APP)

        local subBarH = 0
        if Controller.state == status.pages then
            local pages = pagesInCategory(activeCat)
            if #pages > 1 then
                subBarH = (#pages > 4) and 56 or 36
            end
        end
        local hasFooter = (Controller.state == status.pages)
        contentClipTop = T.HEADER_H + subBarH
        contentClipBottom = T.H - (hasFooter and T.FOOTER_H or 0)

        local cx = T.CONTENT_X + T.PAD_L
        if activeCat == "dash" then
            drawDashboard(cx, contentClipTop, contentClipBottom)
        elseif activeCat == "tools" then
            drawTools(cx, contentClipTop, contentClipBottom)
        else
            drawSettingsPage(cx, contentClipTop, contentClipBottom)
        end
        drawScrollbar(contentClipTop, contentClipBottom)

        drawSubTabs(T.HEADER_H)
        if hasFooter then
            drawFooter()
        end
        drawSidebar()
        drawHeader()

        if editField then
            if editMeta and editMeta.mode == "choice" then
                drawChoiceEditor()
            else
                drawNumericEditor()
            end
        end
        if pendingNav then
            drawUnsavedModal()
        end
        if pendingConfirm then
            drawConfirmActionModal()
        end
    end

    if menuOpen then drawSettingsMenu() end
    drawFocusRing()
    Controller.tick()

    if shouldExit then
        return 2
    end
    return 0
end

return UI
