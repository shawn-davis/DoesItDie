local _, ns = ...
local WHITE = "Interface\\Buttons\\WHITE8X8"
local SKULL = "Interface\\TargetingFrame\\UI-TargetingFrame-Skull"
local BITE = "Interface\\Icons\\Ability_Druid_FerociousBite"
local AMBER = { 1, 0.60, 0.12 }
local BLUE = { 0.30, 0.80, 1 }
local VIOLET = { 0.80, 0.58, 1 }
local header, tracks, cues, finisherBadge, finisherIcon
local previewUntil, previewMode

local function markerFor(health, reversed, color, below)
    local marker = CreateFrame("StatusBar", nil, health)
    if below then
        marker:SetPoint("TOPLEFT", health, "BOTTOMLEFT", 0, -3)
        marker:SetPoint("TOPRIGHT", health, "BOTTOMRIGHT", 0, -3)
        marker:SetHeight(6)
    else
        marker:SetAllPoints(health)
    end
    marker:SetFrameLevel(health:GetFrameLevel() + 1)
    marker:SetReverseFill(reversed)
    marker:SetStatusBarTexture(WHITE)
    marker:SetStatusBarColor(color[1], color[2], color[3], 0.80)
    marker:Hide()
    return marker
end

local function cueFor(x, color, size)
    size = size or 28
    local window = CreateFrame("Frame", nil, header)
    window:SetSize(size, size)
    window:SetPoint("BOTTOM", header, "CENTER", x, 10)
    window:SetFrameLevel(header:GetFrameLevel() + 12)
    window:SetClipsChildren(true)
    window:Hide()

    -- Protected health goes directly to the widget. The icon rides the
    -- fill edge into the clipped window as damage reaches lethal.
    local bar = CreateFrame("StatusBar", nil, window)
    bar:SetSize(10000, size)
    bar:SetPoint("RIGHT", window, "RIGHT")
    bar:SetStatusBarTexture(WHITE)
    bar:SetStatusBarColor(0, 0, 0, 0)
    local icon = bar:CreateTexture(nil, "OVERLAY")
    icon:SetSize(size, size)
    icon:SetPoint("RIGHT", bar:GetStatusBarTexture(), "RIGHT")
    icon:SetTexture(SKULL)
    icon:SetVertexColor(unpack(color))
    return { window = window, bar = bar }
end

-- IF Immersion 0.16 anchors the unnamed health holders by their inner
-- edges to the header's center. The cast bar uses a different anchor.
local function attach()
    if tracks then return true end
    local targetHeader = ImprovedForever.Interface.TargetHeader
    header = targetHeader and targetHeader.look
    if not header then return false end

    local bars = {}
    for _, holder in ipairs({ header:GetChildren() }) do
        local edge, parent, point, _, y = holder:GetPoint()
        if parent == header and point == "CENTER" and y == 0 and (edge == "LEFT" or edge == "RIGHT") then
            for _, bar in ipairs({ holder:GetChildren() }) do
                if bar:IsObjectType("StatusBar") then
                    if bars[edge] then return false end
                    bars[edge] = bar
                end
            end
        end
    end
    if not bars.LEFT or not bars.RIGHT then return false end

    tracks = {}
    for _, edge in ipairs({ "LEFT", "RIGHT" }) do
        local health = bars[edge]
        tracks[#tracks + 1] = {
            dot = markerFor(health, edge == "RIGHT", AMBER, false),
            finisher = markerFor(health, edge == "RIGHT", BLUE, true),
        }
    end
    cues = {
        dot = cueFor(-76, AMBER, 28 * 1.15),
        finisher = cueFor(108, BLUE),
        combined = cueFor(-108, VIOLET),
    }
    finisherBadge = CreateFrame("Frame", nil, header)
    finisherBadge:SetFrameLevel(header:GetFrameLevel() + 12)
    finisherBadge:SetSize(24, 24)
    finisherBadge:SetPoint("BOTTOM", header, "CENTER", 76, 10)
    local border = finisherBadge:CreateTexture(nil, "BACKGROUND")
    border:SetAllPoints()
    border:SetColorTexture(BLUE[1], BLUE[2], BLUE[3], 1)
    finisherIcon = finisherBadge:CreateTexture(nil, "ARTWORK")
    finisherIcon:SetPoint("TOPLEFT", 2, -2)
    finisherIcon:SetPoint("BOTTOMRIGHT", -2, 2)
    finisherBadge:Hide()
    return true
end

local function hide()
    if not tracks then return end
    for _, track in ipairs(tracks) do
        track.dot:Hide()
        track.finisher:Hide()
    end
    for _, cue in pairs(cues) do cue.window:Hide() end
    finisherBadge:Hide()
end

local function setFill(bar, region, maximum, damage, projected)
    if damage <= 0 then return region:Hide() end
    bar:SetMinMaxValues(0, maximum)
    if type(projected) == "number" then
        bar:SetValue(projected)
    else
        bar:SetValue(damage)
    end
    region:Show()
end

local function draw(maximum, health, dot, finisher, texture, projected, projectedCombined)
    for _, track in ipairs(tracks) do
        setFill(track.dot, track.dot, maximum, dot)
        setFill(track.finisher, track.finisher, maximum, finisher, projected)
    end
    if finisher > 0 then finisherIcon:SetTexture(texture or BITE) end
    finisherBadge:SetShown(finisher > 0)
    setFill(cues.dot.bar, cues.dot.window, health, dot)
    setFill(cues.finisher.bar, cues.finisher.window, health, finisher, projected)
    local combined = dot > 0 and finisher > 0 and dot + finisher or 0
    setFill(cues.combined.bar, cues.combined.window, health, combined, projectedCombined)
end

function ns.clearPreview()
    previewUntil = nil
    hide()
end

function ns.refresh()
    local now = GetTime()
    ns.tracking.housekeep(now)
    if not attach() or not header:IsVisible() or not UnitExists("target") then return hide() end
    if previewUntil and now < previewUntil then
        if previewMode == "scale" then
            hide()
            pcall(function()
                local maximum, health = UnitHealthMax("target"), UnitHealth("target")
                for _, track in ipairs(tracks) do
                    track.finisher:SetMinMaxValues(0, maximum)
                    track.finisher:SetValue(health)
                    track.finisher:Show()
                end
            end)
            return
        end
        if previewMode == "dot" then return draw(100, 33, 33, 0) end
        if previewMode == "finisher" then return draw(100, 45, 0, 45) end
        return draw(100, 65, 33, 45)
    end
    local dead = UnitIsDeadOrGhost("target")
    if (not issecretvalue or not issecretvalue(dead)) and dead then return hide() end
    local dot = ns.tracking.targetRemainingDamage()
    local finisher, texture, _, _, _, _, _, _, projected, projectedCombined = ns.finisherDamage(now, dot)
    if dot <= 0 and finisher <= 0 then return hide() end
    local ok = pcall(function()
        draw(UnitHealthMax("target"), UnitHealth("target"), dot, finisher, texture, projected, projectedCombined)
    end)
    if not ok then hide() end
end

SLASH_IMMERSIONDEATHTRACKER1 = "/ifdeath"
SLASH_IMMERSIONDEATHTRACKER2 = "/ifdots"
SlashCmdList.IMMERSIONDEATHTRACKER = function(msg)
    local mode = msg:match("^%s*test%s*(%a*)%s*$")
    if msg:match("^%s*status%s*$") then
        ns.print(UnitExists("target") and ns.finisherStatus() or "Select a target first.")
    elseif mode then
        if not attach() then
            ns.print("Could not find both IF Immersion target health bars.")
        elseif not UnitExists("target") or not header:IsVisible() then
            ns.print("Select a target with the IF Immersion header visible, then run /ifdeath test.")
        else
            previewMode = mode
            previewUntil = GetTime() + 5
            ns.wake(6)
            ns.refresh()
            ns.print(mode == "scale" and "For five seconds, both blue endpoints should match the target health bar."
                or "Showing a five-second damage and lethal cue preview.")
        end
    else
        ns.print("Preview commands: /ifdeath test (combined), /ifdeath test dot, /ifdeath test finisher, /ifdeath test scale.")
    end
end
