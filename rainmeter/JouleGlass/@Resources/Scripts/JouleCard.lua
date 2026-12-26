-- ============================================================================
-- JouleCard.lua — Rainmeter engine for Joule Glass Card (Variant B)
-- Reads %LOCALAPPDATA%\Joule\status.json (falls back to state.json if needed).
-- Zero polling of hardware, zero external DLL dependencies.
-- ============================================================================

local MAX_SLOTS = 6
local CARD_W = 356
local PAD_X = 18
local ROW_W = 320
local ROW_H = 74
local ROW_GAP = 9
local ROWS_TOP = 62
local BAR_W = 294

local lastRaw = nil
local currentExe = ""
local statusPath = ""
local statePath = ""
local maxDevices = 6
local waitingRefresh = false

-- ----------------------------------------------------------------------------
-- Minimal RFC 8259 JSON parser (pure Lua 5.1, safe & dependency-free)
-- ----------------------------------------------------------------------------
local function parseJson(str)
    if type(str) ~= "string" or #str == 0 then return nil end
    -- Strip UTF-8 BOM if present
    if str:sub(1, 3) == "\239\187\191" then str = str:sub(4) end
    local pos = 1
    local len = #str

    local function skipWs()
        while pos <= len do
            local b = str:byte(pos)
            if b == 32 or b == 9 or b == 10 or b == 13 then
                pos = pos + 1
            else
                break
            end
        end
    end

    local parseValue

    local function parseString()
        pos = pos + 1 -- skip opening "
        local out = {}
        while pos <= len do
            local c = str:sub(pos, pos)
            if c == '"' then
                pos = pos + 1
                return table.concat(out)
            elseif c == '\\' then
                pos = pos + 1
                local esc = str:sub(pos, pos)
                if esc == '"' or esc == '\\' or esc == '/' then
                    out[#out + 1] = esc
                elseif esc == 'b' then out[#out + 1] = '\b'
                elseif esc == 'f' then out[#out + 1] = '\f'
                elseif esc == 'n' then out[#out + 1] = '\n'
                elseif esc == 'r' then out[#out + 1] = '\r'
                elseif esc == 't' then out[#out + 1] = '\t'
                elseif esc == 'u' then
                    local hex = str:sub(pos + 1, pos + 4)
                    local code = tonumber(hex, 16) or 32
                    pos = pos + 4
                    if code < 128 then
                        out[#out + 1] = string.char(code)
                    elseif code < 2048 then
                        out[#out + 1] = string.char(
                            192 + math.floor(code / 64),
                            128 + (code % 64)
                        )
                    else
                        out[#out + 1] = string.char(
                            224 + math.floor(code / 4096),
                            128 + (math.floor(code / 64) % 64),
                            128 + (code % 64)
                        )
                    end
                end
                pos = pos + 1
            else
                out[#out + 1] = c
                pos = pos + 1
            end
        end
        return table.concat(out)
    end

    local function parseNumber()
        local s = pos
        local _, e = str:find("^-?%d+%.?%d*[eE]?[+-]?%d*", pos)
        if not e then return nil end
        pos = e + 1
        return tonumber(str:sub(s, e))
    end

    local function parseArray()
        pos = pos + 1 -- skip [
        local arr = {}
        skipWs()
        if str:sub(pos, pos) == ']' then
            pos = pos + 1
            return arr
        end
        while pos <= len do
            skipWs()
            arr[#arr + 1] = parseValue()
            skipWs()
            local c = str:sub(pos, pos)
            if c == ',' then
                pos = pos + 1
            elseif c == ']' then
                pos = pos + 1
                return arr
            else
                return arr
            end
        end
        return arr
    end

    local function parseObject()
        pos = pos + 1 -- skip {
        local obj = {}
        skipWs()
        if str:sub(pos, pos) == '}' then
            pos = pos + 1
            return obj
        end
        while pos <= len do
            skipWs()
            if str:sub(pos, pos) ~= '"' then return obj end
            local k = parseString()
            skipWs()
            if str:sub(pos, pos) == ':' then pos = pos + 1 end
            skipWs()
            obj[k] = parseValue()
            skipWs()
            local c = str:sub(pos, pos)
            if c == ',' then
                pos = pos + 1
            elseif c == '}' then
                pos = pos + 1
                return obj
            else
                return obj
            end
        end
        return obj
    end

    parseValue = function()
        skipWs()
        local c = str:sub(pos, pos)
        if c == '"' then return parseString()
        elseif c == '{' then return parseObject()
        elseif c == '[' then return parseArray()
        elseif str:sub(pos, pos + 3) == 'true' then pos = pos + 4; return true
        elseif str:sub(pos, pos + 4) == 'false' then pos = pos + 5; return false
        elseif str:sub(pos, pos + 3) == 'null' then pos = pos + 4; return nil
        else return parseNumber()
        end
    end

    local ok, res = pcall(parseValue)
    if ok then return res else return nil end
end

-- ----------------------------------------------------------------------------
-- Helpers
-- ----------------------------------------------------------------------------
local function readFile(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local data = f:read("*a")
    f:close()
    return data
end

local function clamp(v, lo, hi)
    if v < lo then return lo end
    if v > hi then return hi end
    return v
end

local function validKind(k)
    if k == "mouse" or k == "keyboard" or k == "headset" or k == "gamepad" then
        return k
    end
    return "generic"
end

local function escapeRegex(s)
    return (s:gsub("([%(%)%.%+%-%*%?%[%]%^%$\\|{}])", "\\%1"))
end

-- Rainmeter's Lua 5.1 bridge converts Lua strings via the local ANSI codepage (CP1252).
-- Convert UTF-8 Latin-1 (U+0080..U+00FF) to single-byte ANSI and map symbols to UTF-16 INI variables.
local function toRmText(s)
    if type(s) ~= "string" then return "" end
    local out = {}
    local i = 1
    local n = #s
    while i <= n do
        local b1 = s:byte(i)
        if b1 < 128 then
            out[#out + 1] = string.char(b1)
            i = i + 1
        elseif b1 == 0xC2 or b1 == 0xC3 then
            local b2 = s:byte(i + 1) or 0x80
            local cp = ((b1 - 0xC0) * 64) + (b2 - 0x80)
            out[#out + 1] = string.char(cp)
            i = i + 2
        elseif b1 == 0xE2 and s:byte(i + 1) == 0x80 and s:byte(i + 2) == 0xA2 then
            out[#out + 1] = "#Bullet#"
            i = i + 3
        elseif b1 == 0xE2 and s:byte(i + 1) == 0x9A and s:byte(i + 2) == 0xA1 then
            out[#out + 1] = "#Bolt#"
            i = i + 3
        elseif b1 >= 0xE0 and b1 < 0xF0 then
            out[#out + 1] = "-"
            i = i + 3
        elseif b1 >= 0xF0 then
            out[#out + 1] = ""
            i = i + 4
        else
            i = i + 1
        end
    end
    return table.concat(out)
end

-- Fallback: convert legacy state.json (dictionary of cached readings) into snapshot shape
local function fromLegacyState(raw)
    local tbl = parseJson(raw)
    if type(tbl) ~= "table" then return nil end
    local list = {}
    for key, item in pairs(tbl) do
        if type(item) == "table" and item.displayName then
            local pct = tonumber(item.percent)
            local level = item.level or ""
            local charging = item.charging == true
            local vk = pct and "percent" or (level ~= "" and "band" or "cable")
            local bandCount = 0
            if level == "FULL" then bandCount = 3
            elseif level == "MEDIUM" then bandCount = 2
            elseif level == "LOW" then bandCount = 1 end
            list[#list + 1] = {
                key = key,
                name = tostring(item.displayName),
                kind = "generic",
                origin = charging and "Wired" or "Cached",
                valueKind = vk,
                percent = pct,
                bandCount = bandCount,
                bandLabel = level ~= "" and (level:sub(1, 1) .. level:sub(2):lower()) or "",
                isLive = false,
                isStale = true,
                isLow = (pct and pct < 20) or (level == "LOW" or level == "EMPTY"),
                isFull = false,
                charging = charging,
                chargeText = "",
                age = "cached",
                note = "",
            }
        end
    end
    table.sort(list, function(a, b)
        local pa = a.percent or (a.valueKind == "band" and (1000 + a.bandCount) or 2000)
        local pb = b.percent or (b.valueKind == "band" and (1000 + b.bandCount) or 2000)
        if pa ~= pb then return pa < pb end
        return tostring(a.name):lower() < tostring(b.name):lower()
    end)
    return {
        version = 0,
        updatedLocal = "--:--",
        connectedCount = #list,
        appExe = "",
        devices = list,
    }
end

-- ----------------------------------------------------------------------------
-- Rendering
-- ----------------------------------------------------------------------------
local function setCardHeight(h)
    SKIN:Bang("!SetVariable", "CardH", tostring(h))
    SKIN:Bang("!SetOption", "MeterCardBg", "Shape",
        string.format("Rectangle 1,1,%d,%d,28,28 | Fill Color #GlassBase# | StrokeWidth 0", CARD_W - 2, h - 2))
    SKIN:Bang("!SetOption", "MeterCardBg", "Shape2",
        string.format("Rectangle 1,1,%d,%d,28,28 | Fill LinearGradient GlassSheen | StrokeWidth 1.25 | Stroke LinearGradient GlassRim", CARD_W - 2, h - 2))
    SKIN:Bang("!SetOption", "MeterCardBg", "Shape3",
        string.format("Rectangle 24,2,%d,1.5,1,1 | Fill LinearGradient TopCatchlight | StrokeWidth 0", CARD_W - 48))
    SKIN:Bang("!SetOption", "MeterCardBg", "H", tostring(h))

    local footerY = h - 36
    SKIN:Bang("!SetOption", "MeterFooterLeft", "Y", tostring(footerY))
    SKIN:Bang("!SetOption", "MeterFooterRight", "Y", tostring(footerY))
end

local function hideSlot(i)
    SKIN:Bang("!SetOption", "MeterRowBg" .. i, "Y", "0")
    SKIN:Bang("!SetOption", "MeterRowIcon" .. i, "Y", "0")
    SKIN:Bang("!SetOption", "MeterRowName" .. i, "Y", "0")
    SKIN:Bang("!SetOption", "MeterRowSub" .. i, "Y", "0")
    SKIN:Bang("!SetOption", "MeterRowVal" .. i, "Y", "0")
    SKIN:Bang("!HideMeterGroup", "Row" .. i)
end

local function renderDeviceSlot(i, d, y)
    local rowBg = "MeterRowBg" .. i
    local rowIcon = "MeterRowIcon" .. i
    local rowName = "MeterRowName" .. i
    local rowSub = "MeterRowSub" .. i
    local rowVal = "MeterRowVal" .. i

    local isLow = d.isLow == true
    local isFull = d.isFull == true
    local isLive = d.isLive == true
    local isStale = d.isStale == true
    local vk = d.valueKind or "percent"

    -- Row container & icon tile
    local fillVar = isLow and "#RowLowFill#" or "#RowFill#"
    local strokeVar = isLow and "#RowLowStroke#" or "#RowStroke#"
    SKIN:Bang("!SetOption", rowBg, "Y", tostring(y))
    SKIN:Bang("!SetOption", rowBg, "Shape",
        string.format("Rectangle 0,0,%d,%d,18,18 | Fill Color %s | StrokeWidth 1 | Stroke Color %s",
            ROW_W, ROW_H, fillVar, strokeVar))
    SKIN:Bang("!SetOption", rowBg, "Shape2",
        "Rectangle 12,11,36,36,12,12 | Fill Color #TileFill# | StrokeWidth 1 | Stroke Color #TileStroke#")

    -- Progress bar / bands (at y=57 inside row, x=12, w=294, h=4)
    if vk == "band" then
        local segW = 94
        local segGap = 6
        local count = clamp(tonumber(d.bandCount) or 0, 0, 3)
        local activeGrad = isLow and "LowBarGrad" or (isStale and "StaleBarGrad" or "EmberBarGrad")
        for s = 1, 3 do
            local sx = 12 + (s - 1) * (segW + segGap)
            local shapeIdx = 2 + s
            if s <= count then
                SKIN:Bang("!SetOption", rowBg, "Shape" .. shapeIdx,
                    string.format("Rectangle %d,57,%d,4,2,2 | Fill LinearGradient %s | StrokeWidth 0", sx, segW, activeGrad))
            else
                SKIN:Bang("!SetOption", rowBg, "Shape" .. shapeIdx,
                    string.format("Rectangle %d,57,%d,4,2,2 | Fill Color 255,255,255,34 | StrokeWidth 0", sx, segW))
            end
        end
    elseif vk == "cable" then
        SKIN:Bang("!SetOption", rowBg, "Shape3",
            string.format("Rectangle 12,57,%d,4,2,2 | Fill LinearGradient TrackGrad | StrokeWidth 0", BAR_W))
        SKIN:Bang("!SetOption", rowBg, "Shape4",
            "Rectangle 12,57,0,0,0,0 | Fill Color 0,0,0,0 | StrokeWidth 0")
        SKIN:Bang("!SetOption", rowBg, "Shape5",
            "Rectangle 0,0,0,0,0,0 | Fill Color 0,0,0,0 | StrokeWidth 0")
    else
        local pct = clamp(tonumber(d.percent) or 0, 0, 100)
        local fillW = math.floor(BAR_W * (pct / 100) + 0.5)
        if pct > 0 and fillW < 10 then fillW = 10 end
        local barGrad = "EmberBarGrad"
        if isLow then barGrad = "LowBarGrad"
        elseif isFull then barGrad = "FullBarGrad"
        elseif isStale then barGrad = "StaleBarGrad" end

        SKIN:Bang("!SetOption", rowBg, "Shape3",
            string.format("Rectangle 12,57,%d,4,2,2 | Fill LinearGradient TrackGrad | StrokeWidth 0", BAR_W))
        SKIN:Bang("!SetOption", rowBg, "Shape4",
            string.format("Rectangle 12,57,%d,4,2,2 | Fill LinearGradient %s | StrokeWidth 0", fillW, barGrad))
        SKIN:Bang("!SetOption", rowBg, "Shape5",
            "Rectangle 0,0,0,0,0,0 | Fill Color 0,0,0,0 | StrokeWidth 0")
    end

    -- Icon
    local kind = validKind(d.kind)
    SKIN:Bang("!SetOption", rowIcon, "Y", tostring(y + 20))
    SKIN:Bang("!SetOption", rowIcon, "ImageName", "#@#Icons\\" .. kind .. ".png")
    SKIN:Bang("!SetOption", rowIcon, "ImageAlpha", isStale and "145" or "242")

    -- Device name
    SKIN:Bang("!SetOption", rowName, "Y", tostring(y + 11))
    SKIN:Bang("!SetOption", rowName, "Text", toRmText(tostring(d.name or "Device")))
    SKIN:Bang("!SetOption", rowName, "FontColor", isStale and "255,255,255,175" or "#TextPrimary#")

    -- Subline: Origin + UTF-16 INI glyph variable (#Bullet# / #Bolt#) + status
    local origin = (d.origin and d.origin ~= "") and toRmText(tostring(d.origin)) or "Wireless"
    local subText = origin
    local accentPattern = "^$"
    local accentColor = "#AccentEmber#"
    local accentTextPattern = "^$"
    local accentTextColor = "#TextSecondary#"

    if isLow then
        local detail = (d.note and d.note ~= "") and toRmText(d.note) or "low battery"
        subText = origin .. "  #Bullet#  " .. detail
        accentPattern = "#Bullet#"
        accentColor = "#AccentLow#"
        accentTextPattern = escapeRegex(detail)
        accentTextColor = "#AccentLow#"
    elseif isFull then
        local detail = (d.chargeText and d.chargeText ~= "") and toRmText(d.chargeText) or "fully charged"
        subText = origin .. "  #Bolt#  " .. detail
        accentPattern = "#Bolt#"
        accentColor = "#AccentFull#"
        accentTextPattern = escapeRegex(detail)
        accentTextColor = "#AccentFull#"
    elseif d.chargeText and d.chargeText ~= "" then
        local detail = toRmText(d.chargeText)
        subText = origin .. "  #Bolt#  " .. detail
        accentPattern = "#Bolt#"
        accentColor = "#AccentEmber#"
        accentTextPattern = escapeRegex(detail)
        accentTextColor = "#AccentEmber#"
    elseif isLive then
        subText = origin .. "  #Bullet#  live"
        accentPattern = "#Bullet#"
        accentColor = "#AccentEmber#"
        accentTextPattern = "live"
        accentTextColor = "255,255,255,195"
    elseif d.age and d.age ~= "" then
        local age = toRmText(d.age)
        subText = origin .. "  #Bullet#  " .. age
        accentPattern = "#Bullet#"
        accentColor = "255,255,255,115"
        accentTextPattern = escapeRegex(age)
        accentTextColor = "255,255,255,140"
    end

    SKIN:Bang("!SetOption", rowSub, "Y", tostring(y + 31))
    SKIN:Bang("!SetOption", rowSub, "Text", subText)
    SKIN:Bang("!SetOption", rowSub, "InlinePattern", accentPattern)
    SKIN:Bang("!SetOption", rowSub, "InlineSetting", "Color | " .. accentColor)
    SKIN:Bang("!SetOption", rowSub, "InlinePattern2", accentTextPattern)
    SKIN:Bang("!SetOption", rowSub, "InlineSetting2", "Color | " .. accentTextColor)

    -- Right-side value
    local valText = "--"
    local valColor = isStale and "255,255,255,155" or "#TextPrimary#"
    local valSize = "13.5"
    if vk == "percent" and d.percent ~= nil then
        valText = tostring(d.percent) .. "%"
        if isLow then valColor = "#AccentLow#"
        elseif isFull then valColor = "#AccentFull#" end
    elseif vk == "band" then
        valText = (d.bandLabel and d.bandLabel ~= "") and toRmText(tostring(d.bandLabel)) or "OK"
        valSize = "11.5"
        if isLow then valColor = "#AccentLow#" end
    else
        valText = "wired"
        valSize = "11"
        valColor = "255,255,255,190"
    end

    SKIN:Bang("!SetOption", rowVal, "Y", tostring(y + 29))
    SKIN:Bang("!SetOption", rowVal, "Text", valText)
    SKIN:Bang("!SetOption", rowVal, "FontSize", valSize)
    SKIN:Bang("!SetOption", rowVal, "FontColor", valColor)

    SKIN:Bang("!ShowMeterGroup", "Row" .. i)
end

local function updatePill(label, dotColor)
    local pillW = clamp(math.floor(#label * 6.0 + 34), 88, 128)
    local pillX = CARD_W - PAD_X - 30 - 8 - pillW
    SKIN:Bang("!SetOption", "MeterPillBg", "X", tostring(pillX))
    SKIN:Bang("!SetOption", "MeterPillBg", "Shape",
        string.format("Rectangle 0,0,%d,24,12,12 | Fill Color #PillFill# | StrokeWidth 1 | Stroke Color #PillStroke#", pillW))
    SKIN:Bang("!SetOption", "MeterPillBg", "Shape2",
        string.format("Ellipse 13,12,3,3 | Fill Color %s | StrokeWidth 0", dotColor))
    SKIN:Bang("!SetOption", "MeterPillText", "X", tostring(pillX + 22))
    SKIN:Bang("!SetOption", "MeterPillText", "Text", label)
end

local function renderEmpty(message, sub)
    for i = 1, MAX_SLOTS do hideSlot(i) end

    updatePill("0 connected", "255,255,255,110")

    -- Empty card message
    SKIN:Bang("!SetOption", "MeterEmptyBg", "Y", tostring(ROWS_TOP))
    SKIN:Bang("!SetOption", "MeterEmptyTitle", "Y", tostring(ROWS_TOP + 18))
    SKIN:Bang("!SetOption", "MeterEmptyTitle", "Text", message)
    SKIN:Bang("!SetOption", "MeterEmptySub", "Y", tostring(ROWS_TOP + 38))
    SKIN:Bang("!SetOption", "MeterEmptySub", "Text", sub)
    SKIN:Bang("!ShowMeterGroup", "EmptyState")

    setCardHeight(ROWS_TOP + 74 + 12 + 36)
    SKIN:Bang("!SetOption", "MeterFooterLeft", "Text", "Open Joule to start reading")
end

local function renderSnapshot(snap, isLegacy)
    if type(snap) ~= "table" or type(snap.devices) ~= "table" or #snap.devices == 0 then
        renderEmpty("No connected battery devices", "Turn on a device or click refresh")
        return
    end

    SKIN:Bang("!SetOption", "MeterEmptyBg", "Y", "0")
    SKIN:Bang("!SetOption", "MeterEmptyTitle", "Y", "0")
    SKIN:Bang("!SetOption", "MeterEmptySub", "Y", "0")
    SKIN:Bang("!HideMeterGroup", "EmptyState")

    local total = tonumber(snap.connectedCount) or #snap.devices
    local count = math.min(#snap.devices, maxDevices)

    -- Header pill (vector amber dot + clean ASCII count)
    local pillLabel = (total == 1) and "1 connected" or string.format("%d connected", total)
    if isLegacy then pillLabel = string.format("%d cached", total) end
    updatePill(pillLabel, "#AccentEmber#")

    -- Render device rows
    for i = 1, MAX_SLOTS do
        if i <= count then
            local rowY = ROWS_TOP + (i - 1) * (ROW_H + ROW_GAP)
            renderDeviceSlot(i, snap.devices[i], rowY)
        else
            hideSlot(i)
        end
    end

    -- Dynamic card height (4 rows -> 62 + 4*74 + 3*9 + 12 + 36 = 433..438px)
    local rowsHeight = count * ROW_H + (count - 1) * ROW_GAP
    local cardH = ROWS_TOP + rowsHeight + 14 + 38
    setCardHeight(cardH)

    -- Footer timestamp
    waitingRefresh = false
    if isLegacy then
        SKIN:Bang("!SetOption", "MeterFooterLeft", "Text", "Using cached state.json")
    elseif snap.updatedLocal and snap.updatedLocal ~= "" then
        SKIN:Bang("!SetOption", "MeterFooterLeft", "Text", "Last reading at " .. tostring(snap.updatedLocal))
    else
        SKIN:Bang("!SetOption", "MeterFooterLeft", "Text", "Live via Joule")
    end

    -- Remember Joule executable path for --refresh and Open Joule actions
    if snap.appExe and snap.appExe ~= "" then
        currentExe = tostring(snap.appExe)
    end
end

-- ----------------------------------------------------------------------------
-- Rainmeter Lifecycle Callbacks
-- ----------------------------------------------------------------------------
function Initialize()
    local localAppData = os.getenv("LOCALAPPDATA") or SKIN:ReplaceVariables("#%LOCALAPPDATA%#")
    local useTest = tonumber(SKIN:GetVariable("UseTestChannel", "0")) == 1
    local folder = useTest and "JouleTeste" or "Joule"
    statusPath = localAppData .. "\\" .. folder .. "\\status.json"
    statePath = localAppData .. "\\" .. folder .. "\\state.json"

    maxDevices = clamp(tonumber(SKIN:GetVariable("MaxDevices", "6")) or 6, 1, MAX_SLOTS)
    currentExe = SKIN:ReplaceVariables(SKIN:GetVariable("JouleExeFallback", ""))
    lastRaw = nil
end

function Update()
    local raw = readFile(statusPath)
    local isLegacy = false
    if not raw or #raw == 0 then
        raw = readFile(statePath)
        isLegacy = true
    end

    if not raw or #raw == 0 then
        if lastRaw ~= "__EMPTY__" then
            lastRaw = "__EMPTY__"
            renderEmpty("Waiting for Joule...", "Launch Joule to populate status.json")
            SKIN:Bang("!UpdateMeter", "*")
            SKIN:Bang("!Redraw")
            SKIN:Bang("!UpdateMeasure", "MeasureBlur")
        end
        return 0
    end

    if raw == lastRaw then
        return 0
    end
    lastRaw = raw

    local snap = isLegacy and fromLegacyState(raw) or parseJson(raw)
    renderSnapshot(snap, isLegacy)
    SKIN:Bang("!UpdateMeter", "*")
    SKIN:Bang("!Redraw")
    SKIN:Bang("!UpdateMeasure", "MeasureBlur")
    return snap and snap.connectedCount or 0
end

local function resolveExe()
    if currentExe and currentExe ~= "" then return currentExe end
    return SKIN:ReplaceVariables(SKIN:GetVariable("JouleExeFallback", ""))
end

function TriggerRefresh()
    local exe = resolveExe()
    if not exe or exe == "" then return end
    waitingRefresh = true
    SKIN:Bang("!SetOption", "MeterFooterLeft", "Text", "Reading...")
    SKIN:Bang("!UpdateMeter", "MeterFooterLeft")
    SKIN:Bang("!Redraw")
    SKIN:Bang('["' .. exe .. '" --refresh]')
end

function OpenJoule()
    local exe = resolveExe()
    if not exe or exe == "" then return end
    SKIN:Bang('["' .. exe .. '"]')
end
