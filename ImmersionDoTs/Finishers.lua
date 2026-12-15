-- Spell discovery and tooltip parsing adapted from DoesItDie v0.13.0
-- by Joe Greive. See LICENSE.
local _, ns = ...
local ENERGY = 3
local FINISHERS = {
    DRUID = { name = "Ferocious Bite", cost = 25, extraEnergy = true,
        ids = { 1328618, 22568, 22827, 22828, 22829, 31018 } },
    ROGUE = { name = "Eviscerate", cost = 35,
        ids = { 2098, 6760, 6761, 6762, 8623, 8624, 11299, 11300, 31016 } },
}
-- Forever's rank coefficients also cover tooltip variants that omit the energy sentence.
local BITE_PER_ENERGY = {
    [1328618] = 0.7, [22568] = 1.2, [22827] = 1.8,
    [22828] = 2.5, [22829] = 3.1, [31018] = 3.3,
}
local _, class = UnitClass("player")
local finisher = FINISHERS[class]
local spellID, retryAt = nil, 0
local lastDescription, lastRows, lastPerEnergy
local status

local function isSecret(value)
    return issecretvalue and issecretvalue(value)
end

local function readable(fn, ...)
    if not fn then return nil end
    local ok, value = pcall(fn, ...)
    if ok and not isSecret(value) then return value end
end

local function parse(desc)
    local rows = {}
    if type(desc) ~= "string" then return rows end
    desc = desc:gsub("(%d)[,. ](%d%d%d)%f[^%d]", "%1%2")
    desc = desc:gsub("(%d)\194\160(%d%d%d)%f[^%d]", "%1%2")
    desc = desc:gsub("–", "-")
    for points, low, high in desc:gmatch("(%d+)[^%d\n]-:%s*(%d+)%s*%-%s*(%d+)") do
        rows[tonumber(points)] = { low = tonumber(low), high = tonumber(high) }
    end
    local extra = desc:match("each extra point of %a+ into (%d+%.?%d*)")
    return rows, tonumber(extra)
end

local function findSpell()
    local names, candidates = { [finisher.name] = true }, {}
    local knows = IsPlayerSpell or IsSpellKnown
    for _, id in ipairs(finisher.ids) do
        local name = readable(C_Spell.GetSpellName, id)
        if name then names[name] = true end
        if readable(knows, id) or readable(IsSpellKnown, id) then candidates[id] = true end
    end
    if C_SpellBook and C_SpellBook.GetSpellBookItemInfo then
        local bank = Enum and Enum.SpellBookSpellBank and Enum.SpellBookSpellBank.Player or "spell"
        for index = 1, 1000 do
            local info = readable(C_SpellBook.GetSpellBookItemInfo, index, bank)
            if not info then break end
            local id = info.spellID
            if not isSecret(id) and id == nil then id = info.actionID end
            if not isSecret(id) and type(id) == "number" then
                local name = readable(C_Spell.GetSpellName, id)
                if name and names[name] then candidates[id] = true end
            end
        end
    end
    local best, bestDamage
    for id in pairs(candidates) do
        local rows = parse(readable(C_Spell.GetSpellDescription, id))
        if rows[5] and (not bestDamage or rows[5].low > bestDamage) then
            best, bestDamage = id, rows[5].low
        elseif not rows[5] and C_Spell.RequestLoadSpellData then
            C_Spell.RequestLoadSpellData(id)
        end
    end
    return best
end

local function energyCost(id)
    local costs = readable(C_Spell.GetSpellPowerCost, id)
    for _, cost in ipairs(costs or {}) do
        if not isSecret(cost.type) and cost.type == ENERGY
            and not isSecret(cost.cost) and type(cost.cost) == "number" then
            return cost.cost
        end
    end
    return finisher.cost
end

local function unavailable(reason)
    status = reason
    return 0
end

-- Keep protected energy inside the game's curve and status bar APIs.
-- The curve maps energy fraction directly to predicted damage.
local curves = {}
local function projectedDamage(slot, base, cost, coefficient, maximum)
    local curveType = Enum and Enum.LuaCurveType and Enum.LuaCurveType.Linear
    if not (curveType and C_CurveUtil and C_CurveUtil.CreateCurve and UnitPowerPercent) then return nil end
    local saved = curves[slot]
    if not saved or saved.base ~= base or saved.cost ~= cost
        or saved.coefficient ~= coefficient or saved.maximum ~= maximum then
        local curve = C_CurveUtil.CreateCurve()
        curve:SetType(curveType)
        curve:AddPoint(0, base)
        local threshold = cost / maximum
        if threshold > 0 and threshold < 1 then curve:AddPoint(threshold, base) end
        curve:AddPoint(1, base + math.max(0, maximum - cost) * coefficient)
        saved = { curve = curve, base = base, cost = cost, coefficient = coefficient, maximum = maximum }
        curves[slot] = saved
    end
    return UnitPowerPercent("player", ENERGY, false, saved.curve)
end

function ns.finisherDamage(now, dot)
    if not finisher or not C_Spell then return unavailable("No supported finisher for this character.") end
    if not spellID and now >= retryAt then
        spellID = findSpell()
        retryAt = now + 3
    end
    if not spellID then return unavailable("No learned finisher rank with readable damage rows.") end
    if readable(UnitCanAttack, "player", "target") == false then
        return unavailable("Select an attackable target.")
    end
    local powerType = readable(UnitPowerType, "player")
    if type(powerType) == "number" and powerType ~= ENERGY then
        return unavailable("Your current form does not use energy.")
    end
    local points, pointSource = ns.currentComboPoints()
    if not points or points <= 0 then return unavailable("No readable combo points on this target.") end
    local energy = readable(UnitPower, "player", ENERGY)
    if type(energy) ~= "number" and powerType == ENERGY then
        energy = readable(UnitPower, "player")
    end
    local cost = energyCost(spellID)
    local energyKnown = type(energy) == "number"
    if energyKnown and energy < cost then return unavailable("Not enough energy for " .. finisher.name .. ".") end
    local inRange = readable(C_Spell.IsSpellInRange, spellID, "target")
    if inRange == false or inRange == 0 then return unavailable(finisher.name .. " is out of range.") end
    local usable = readable(C_Spell.IsSpellUsable, spellID)
    if usable == false then return unavailable("The client reports " .. finisher.name .. " is unusable.") end
    if not energyKnown and usable ~= true then
        return unavailable("Current energy and finisher usability are unavailable.")
    end
    local description = readable(C_Spell.GetSpellDescription, spellID)
    if not description then return unavailable("Finisher tooltip is unavailable.") end
    if description ~= lastDescription then
        lastDescription = description
        lastRows, lastPerEnergy = parse(description)
    end
    local base = lastRows[math.min(points, 5)]
    if not base then return unavailable("The tooltip has no damage row for the current combo points.") end
    local perEnergy = lastPerEnergy or BITE_PER_ENERGY[spellID]
    if finisher.extraEnergy and energyKnown and not perEnergy then
        return unavailable("The tooltip has no readable extra-energy coefficient.")
    end
    local bonus = finisher.extraEnergy and energyKnown and (energy - cost) * perEnergy or 0
    status = nil
    local projected, combined, usesCurve
    local maximum = finisher.extraEnergy and not energyKnown and perEnergy
        and readable(UnitPowerMax, "player", ENERGY)
    if type(maximum) == "number" and maximum > 0 then
        local ok
        ok, projected = pcall(projectedDamage, "bite", base.low, cost, perEnergy, maximum)
        usesCurve = ok and type(projected) == "number"
        if not usesCurve then projected = nil end
        if usesCurve and dot and dot > 0 then
            ok, combined = pcall(projectedDamage, "combined", base.low + dot, cost, perEnergy, maximum)
            if not ok or type(combined) ~= "number" then combined = nil end
        end
    end
    return base.low + bonus, readable(C_Spell.GetSpellTexture, spellID),
        base.high + bonus, points, pointSource, energyKnown and energy or nil, cost, bonus,
        projected, combined, usesCurve
end

function ns.finisherStatus()
    local damage, _, high, points, source, energy, cost, bonus, _, _, usesCurve = ns.finisherDamage(GetTime())
    if status then return status end
    local fraction = ""
    local maximum = readable(UnitHealthMax, "target")
    if not usesCurve and type(maximum) == "number" and maximum > 0 then
        fraction = string.format(" Blue line covers %.1f%% of max health.", math.min(damage / maximum, 1) * 100)
    end
    local detail = string.format("%s, %d combo points (%s), %s energy (%d cost). Tooltip range %.0f–%.0f. Base shown %.0f.",
        finisher.name, points, source or "unknown", energy and tostring(energy) or "hidden", cost, damage, high, damage)
    if finisher.extraEnergy then
        detail = detail .. (energy and string.format(" Includes %.0f extra-energy damage.", bonus)
            or (usesCurve and " The blue line includes protected extra energy." or " Extra-energy bonus unavailable."))
    end
    return detail .. fraction
end

if finisher then
    local events = CreateFrame("Frame")
    events:RegisterEvent("SPELLS_CHANGED")
    events:SetScript("OnEvent", function()
        spellID, retryAt = nil, 0
    end)
end
