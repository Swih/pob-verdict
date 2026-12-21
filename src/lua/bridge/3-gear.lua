-- Bridge. Gear: comparisons under constraints, gear score and trade links, uniques, affixes, anoints, runes, crafting.
-- The parts run as one Lua chunk in file order (engine-worker.mjs), so each sees the locals of the earlier ones.
-- Decide between gear options under the player's constraints, all evaluated with one combat config.
-- Several items can be worn at once by pointing slots at temporary items, then restoring everything.
local TMP_ID = 900000
local OFF_HAND = { ["Weapon 1"] = "Weapon 2", ["Weapon 1 Swap"] = "Weapon 2 Swap", ["Weapon 1 Set 3"] = "Weapon 2 Set 3" }
-- info (optional) receives the items taken out: replaced ones and an off-hand a two-handed weapon removes
withEquips = function(equips, fn, info)
	local it = build.itemsTab
	local saved, set, runesBefore = {}, {}, info and Sets.runeCounts()
	local function label(slotName, id)
		local item = id and it.items[id]
		return item and (tostring(item.name):gsub(",.*$", "") .. " (" .. slotName .. ")") or nil
	end
	if info then
		info.replaces, info.removes = {}, {}
		for _, e in ipairs(equips) do
			local l = it.slots[e.slot] and label(e.slot, it.slots[e.slot].selItemId)
			if l then info.replaces[#info.replaces + 1] = l end
		end
	end
	-- Passives an item grants ("Allocates X" on an amulet) go with it: say which ones a scenario loses
	local function grants(item)
		local t = {}
		for _, m in ipairs(item and item.modList or {}) do
			if m.name == "GrantedPassive" then
				local okR, nodes = pcall(build.spec.ResolveGrantedPassiveNodes, build.spec, m.value)
				for _, node in ipairs(okR and nodes or {}) do t[node.id] = node end
			end
		end
		return t
	end
	-- And skills it grants ("Grants Skill: Lightning Bolt"): the groups that hold them lose their skill
	local function skillsOf(item)
		local t = {}
		for _, m in ipairs(item and item.modList or {}) do
			if m.name == "ExtraSkill" and type(m.value) == "table" and m.value.skillId then
				local ge = data.skills and data.skills[m.value.skillId]
				t[m.value.skillId] = ge and ge.name or m.value.skillId
			end
		end
		return t
	end
	local lost, kept, lostSkills, keptSkills = {}, {}, {}, {}
	for _, e in ipairs(equips) do
		local old = it.slots[e.slot] and it.items[it.slots[e.slot].selItemId]
		for id, node in pairs(grants(old)) do lost[id] = node end
		for id in pairs(grants(e.item)) do kept[id] = true end
		for id, name in pairs(skillsOf(old)) do lostSkills[id] = name end
		for id in pairs(skillsOf(e.item)) do keptSkills[id] = true end
	end
	if info then
		info.loses_passives = {}
		for id, node in pairs(lost) do if not kept[id] then info.loses_passives[#info.loses_passives + 1] = node.dn end end
		if #info.loses_passives == 0 then info.loses_passives = nil end
		info.loses_skills = {}
		for id, name in pairs(lostSkills) do if not keptSkills[id] then info.loses_skills[#info.loses_skills + 1] = name end end
		if #info.loses_skills == 0 then info.loses_skills = nil end
	end
	for i, e in ipairs(equips) do
		local slot = it.slots[e.slot]
		saved[#saved + 1] = { slot = slot, sel = slot.selItemId }
		it.items[TMP_ID + i] = e.item
		slot.selItemId = e.item and TMP_ID + i or 0 -- no item: the slot is emptied
		set[e.slot] = true
	end
	-- Like equipping in PoB: an off-hand that is not allowed next to the new main hand (two-handed weapon) comes off
	for main, off in pairs(OFF_HAND) do
		local offSlot = it.slots[off]
		local offItem = set[main] and not set[off] and offSlot and it.items[offSlot.selItemId]
		if offItem then
			local itemSet = setmetatable({ [main] = { selItemId = it.slots[main].selItemId } }, { __index = it.activeItemSet })
			local okV, valid = pcall(it.IsItemValidForSlot, it, offItem, off, itemSet)
			if okV and not valid then
				if info then info.removes[#info.removes + 1] = label(off, offSlot.selItemId) end
				saved[#saved + 1] = { slot = offSlot, sel = offSlot.selItemId }; offSlot.selItemId = 0
			end
		end
	end
	if info then info.runes_over_limit = Sets.overLimit(Sets.runeCounts(), runesBefore) end
	local ok, res = pcall(fn)
	for i = #saved, 1, -1 do saved[i].slot.selItemId = saved[i].sel end
	for i = 1, #equips do it.items[TMP_ID + i] = nil end
	if not ok then error(res, 0) end
	return res
end

local RES = { "Fire", "Cold", "Lightning" }
local ATTR_NAMES = { Str = "Strength", Dex = "Dexterity", Int = "Intelligence" }
unmetRequirements = function(out)
	local list = {}
	for _, at in ipairs({ "Str", "Dex", "Int" }) do
		local req, have = tonumber(out["Req" .. at]) or 0, tonumber(out[at]) or 0
		if req > have then
			list[#list + 1] = { stat = at, value = num(have), required = num(req), text = string.format("%s %d is under the %d an item or gem needs", ATTR_NAMES[at], have, req) }
		end
	end
	return list
end
local function violations(out, c)
	local v = {}
	if c.res_cap ~= false then
		for _, e in ipairs(RES) do
			local miss = out["Missing" .. e .. "Resist"] or 0
			if miss > 0 then v[#v + 1] = { stat = e .. "Resist", value = num(out[e .. "Resist"]), required = num((out[e .. "Resist"] or 0) + miss), text = string.format("%s resistance %d%% is %d%% under its cap", e, out[e .. "Resist"] or 0, miss) } end
		end
	end
	if c.chaos_cap then
		local miss = out.MissingChaosResist or 0
		if miss > 0 then v[#v + 1] = { stat = "ChaosResist", value = num(out.ChaosResist), text = string.format("Chaos resistance %d%% is %d%% under its cap", out.ChaosResist or 0, miss) } end
	end
	if c.keep_spirit ~= false and (out.SpiritUnreserved or 0) < 0 then
		v[#v + 1] = { stat = "SpiritUnreserved", value = num(out.SpiritUnreserved), text = "Not enough Spirit for the reserved skills" }
	end
	-- Attribute requirements of the items and gems (PoB's highest requirement per attribute)
	if c.requirements ~= false then
		for _, r in ipairs(unmetRequirements(out)) do v[#v + 1] = r end
	end
	for stat, min in pairs(c.min or {}) do
		local val = out[stat]
		-- Derived: mana left per second while the main skill is used nonstop
		if stat == "ManaNetPerSecond" then val = (out.ManaRegenRecovery or 0) + (out.ManaLeechGainRate or 0) - (out.ManaPerSecondCost or 0) end
		if (val or 0) < min then v[#v + 1] = { stat = stat, value = num(val), required = min, text = string.format("%s %.1f is below the minimum %.1f", stat, val or 0, min) } end
	end
	return v
end

-- Shared by the gear tools: one objective, one set of constraints, one calculator for every option.
local function gearContext(a)
	local rawCalc = miscCalc()
	local calcFunc = Crit.wrap(rawCalc)
	local base0 = calcFunc({}, true)
	-- A build that uses Full DPS reports it in every comparison, whatever the objective
	local fullBuild = (base0.FullDPS or 0) > 0
	local objective = a.objective or (fullBuild and "FullDPS" or "CombinedDPS")
	local useFull = objective == "FullDPS"
	local base = useFull and base0 or calcFunc({}, false)
	local b0 = base[objective]
	checkObjective(objective, base, "objective")
	if type(b0) ~= "number" then error("Unknown objective '" .. objective .. "'", 0) end
	local c = a.constraints or {}
	-- A minimum on a name PoB does not output would hold for any plan: refuse it
	for stat in pairs(c.min or {}) do
		if stat == "ManaNetPerSecond" then
			if smallMainSkill(base0) then error("constraints.min ManaNetPerSecond is the main skill's mana, and the main skill is a small part of Full DPS (a \"Load\" skill or a buff): make the skill that deals the damage the main one first (pob_apply main_skill, main_active_skill)", 0) end
		elseif type(base0[stat]) ~= "number" then
			error("constraints.min: '" .. tostring(stat) .. "' is not a PoB output (use names from key_stats or pob_explain, e.g. Life, TotalEHP, FireResist, ManaNetPerSecond)", 0)
		end
	end
	local ctx = { calcFunc = calcFunc, objective = objective, useFull = useFull, base = base, b0 = b0, c = c, fullBuild = fullBuild, baseFull = base0 }
	-- Constraints already broken before any change: not held against an option that does not make them worse
	local startV = {}
	for _, v in ipairs(violations(base0, c)) do startV[v.stat] = v end
	ctx.startViolations = startV
	function ctx.markAlready(v)
		local newOnes = 0
		for _, x in ipairs(v) do
			local s0 = startV[x.stat]
			if s0 and (x.value or 0) >= (s0.value or 0) - 1e-6 then x.already = true else newOnes = newOnes + 1 end
		end
		return newOnes
	end
	function ctx.result(out, full)
		local v = violations(out, c)
		local newOnes = ctx.markAlready(v)
		return { objective_value = num(out[objective]), objective_gain_pct = b0 ~= 0 and objective ~= "ManaNetPerSecond" and num((out[objective] - b0) / math.abs(b0) * 100) or nil,
			ok = newOnes == 0, violations = #v > 0 and v or nil, changes = deltas(full and base0 or base, out), crit_only = Crit.row(ctx, out, base, objective) }
	end
	-- Mana of the skill that deals the damage (the main skill, or the Full DPS skill when the main one is a "Load")
	local dmgSrc = fullBuild and damageSource(base0) or nil
	local function dmgSustain(o) return manaSustain(dmgSrc and calcAsSkill(dmgSrc, rawCalc, {}) or o) end
	local manaBefore = dmgSustain(base)
	function ctx.evaluate(equips)
		local info = {}
		local full = useFull or fullBuild
		local mAfter
		local out = withEquips(equips, function()
			local o = calcFunc({}, full)
			mAfter = dmgSustain(o)
			return o
		end, info)
		local r = ctx.result(out, full)
		-- An option that leaves the skill unable to fire nonstop says so, even when it keeps every constraint
		local nb, na = manaBefore and manaBefore.net_per_second or 0, mAfter and mAfter.net_per_second or 0
		if (manaBefore or mAfter) and na < 0 and na < nb - 0.5 then
			r.mana = { skill = dmgSrc and dmgSrc.label or nil, net_per_second_before = num(nb), net_per_second_after = num(na), seconds_of_casting = mAfter and mAfter.seconds_of_casting or nil }
		end
		r.replaces = #info.replaces > 0 and info.replaces or nil
		r.loses_passives = info.loses_passives
		r.loses_skills = info.loses_skills
		r.removes = #info.removes > 0 and info.removes or nil
		r.runes_over_limit = info.runes_over_limit
		local over = {}
		for _, e in ipairs({ "Fire", "Cold", "Lightning", "Chaos" }) do
			local v = num(out[e .. "ResistOverCap"])
			if v and v > 0 then over[e:lower()] = v end
		end
		r.resist_over_cap = next(over) and over or nil
		local ms = mainSkillMana(out)
		r.seconds_of_casting = ms and ms.seconds_of_casting or nil
		return r
	end
	return ctx
end

local GEAR_SLOTS = { "Weapon 1", "Weapon 2", "Helmet", "Body Armour", "Gloves", "Boots", "Amulet", "Ring 1", "Ring 2", "Belt" }
function M.compare_gear(a)
	needBuild()
	if not a.candidates or #a.candidates == 0 then error("Give at least one candidate item", 0) end
	local c = a.constraints or {}
	return withTemp(gearConfig(a), nil, function()
		local ctx = gearContext(a)
		local base, objective, b0 = ctx.base, ctx.objective, ctx.b0
		local function parseList(list, everySlot)
			local out = {}
			for _, e in ipairs(list or {}) do
				local item = itemFrom(e)
				local slot = itemSlot(item, e.slot)
				out[#out + 1] = { label = e.label or item.name, item = item, slot = slot, unread = unsupportedLines(item) }
				-- An owned item with no slot given is tried in every gear slot it fits (a ring in Ring 1 and Ring 2)
				if everySlot and not e.slot then
					for _, s in ipairs(GEAR_SLOTS) do
						if s ~= slot and build.itemsTab.slots[s] and build.itemsTab:IsItemValidForSlot(item, s) then
							out[#out + 1] = { label = e.label or item.name, item = item, slot = s }
						end
					end
				end
			end
			return out
		end
		local cands, owned = parseList(a.candidates), parseList(a.owned, true)
		local evaluate = ctx.evaluate
		local rows = {}
		for _, cand in ipairs(cands) do
			local r = evaluate({ cand })
			r.label, r.slot = cand.label, cand.slot
			r.lines_not_counted = #cand.unread > 0 and cand.unread or nil
			if not r.ok and #owned > 0 then
				local best, tried = nil, {}
				for _, o in ipairs(owned) do
					if o.slot ~= cand.slot then
						local f = evaluate({ cand, o })
						tried[o.label] = tried[o.label] or {}
						table.insert(tried[o.label], o.slot)
						if f.ok and (not best or f.objective_value > best.objective_value) then
							best = f; best.with, best.with_slot = o.label, o.slot
						end
					end
				end
				if best then best.slots_tried = tried[best.with] end
				r.best_fix = best
			end
			rows[#rows + 1] = r
		end
		local raw, valid, overall
		for _, r in ipairs(rows) do
			if not raw or r.objective_value > raw.objective_value then raw = r end
			if r.ok and (not valid or r.objective_value > valid.objective_value) then valid = r end
			local v = r.ok and r.objective_value or (r.best_fix and r.best_fix.objective_value)
			if v and (not overall or v > overall.value) then overall = { label = r.label, value = v, with = (not r.ok) and (r.best_fix.with .. " in " .. r.best_fix.with_slot) or nil, pick = r.ok and r or r.best_fix } end
		end
		local lines = {}
		local enemy = configValue(findVar("enemyIsBoss"))
		lines[#lines + 1] = string.format("Objective: %s (current %.0f), enemy = %s.", objective, b0, tostring(enemy))
		lines[#lines + 1] = string.format("Highest raw %s: %s (%+.1f%%).", objective, raw.label, raw.objective_gain_pct or 0)
		if next(ctx.startViolations) then
			local was = {}
			for _, v in pairs(ctx.startViolations) do was[#was + 1] = v.text end
			table.sort(was)
			lines[#lines + 1] = "Already broken now, so not held against an option that does not make it worse: " .. table.concat(was, "; ") .. "."
		end
		if not raw.ok then
			local why = {}
			for _, v in ipairs(raw.violations or {}) do if not v.already then why[#why + 1] = v.text end end
			lines[#lines + 1] = "But it breaks your constraints: " .. table.concat(why, "; ") .. "."
		end
		if valid then lines[#lines + 1] = string.format("Best option that keeps every constraint on its own: %s (%+.1f%%).", valid.label, valid.objective_gain_pct or 0)
		else lines[#lines + 1] = "No candidate keeps every constraint on its own." end
		if overall and overall.with then
			lines[#lines + 1] = string.format("Best overall: %s together with %s (%s %.0f), which restores the constraints.", overall.label, overall.with, objective, overall.value)
		elseif overall then
			lines[#lines + 1] = string.format("Best overall: %s.", overall.label)
		end
		-- What the recommended option costs
		if overall and overall.pick then
			local p, costs = overall.pick, {}
			if p.removes then costs[#costs + 1] = "it takes " .. table.concat(p.removes, ", ") .. " out" end
			for _, st in ipairs({ "Life", "EnergyShield", "TotalEHP" }) do
				local ch = p.changes and p.changes[st]
				if ch and ch.pct and ch.pct < -1 then costs[#costs + 1] = string.format("%s %.1f%%", st, ch.pct) end
			end
			local baseMs = manaSustain(ctx.base)
			if p.seconds_of_casting and (not baseMs or not baseMs.seconds_of_casting or p.seconds_of_casting < baseMs.seconds_of_casting - 0.05) then
				costs[#costs + 1] = string.format("nonstop casting lasts %.1f s%s", p.seconds_of_casting, baseMs and baseMs.seconds_of_casting and string.format(" (now %.1f s)", baseMs.seconds_of_casting) or "")
			end
			if p.mana then costs[#costs + 1] = string.format("%s runs out of mana (%+.1f/s, now %+.1f/s)", p.mana.skill or "the main skill", p.mana.net_per_second_after or 0, p.mana.net_per_second_before or 0) end
			if p.loses_passives then costs[#costs + 1] = "the old item's " .. table.concat(p.loses_passives, ", ") .. " (granted passive) is lost" end
			if p.loses_skills then costs[#costs + 1] = "the old item's skill " .. table.concat(p.loses_skills, ", ") .. " is lost" end
			if #costs > 0 then lines[#lines + 1] = "Costs: " .. table.concat(costs, "; ") .. "." end
		end
		for _, r in ipairs(rows) do
			if r.lines_not_counted then lines[#lines + 1] = string.format("Not a full verdict for %s: PoB cannot read '%s', which counts for nothing here.", r.label, table.concat(r.lines_not_counted, "', '")) end
		end
		return {
			objective = objective, base_value = num(b0), enemy = enemy, config = hasKeys(a.config) and a.config or nil, constraints = {
				res_cap = c.res_cap ~= false, chaos_cap = c.chaos_cap or false, keep_spirit = c.keep_spirit ~= false, min = c.min },
			verdict = table.concat(lines, " "), results = rows, checks = assumptionChecks(ctx.base, enemyInfo()), crit_only_warning = Crit.warning(ctx.critWhy),
			weapon_set_warning = (function() local sl = {}; for _, x in ipairs(cands) do sl[#sl + 1] = x.slot end; return swapNote(sl) end)(),
			note = "All options were computed by Path of Building with the same config. A result with ok=false breaks a constraint on its own: only its best_fix keeps them; a violation marked 'already' was broken before any change and does not count against an option. " ..
				"An item text is taken exactly as written (unlike a paste in PoB, it does not take the anoint or runes of the item it replaces; loses_passives names an anoint the swap loses; runes_over_limit, a rune worn more often than its \"Limited to\" allows: the game refuses it, PoB counts each), and an item that is not corrupted counts at 20% quality. seconds_of_casting appears when the skill cannot be cast nonstop. 'checks' lists assumptions to question. Nothing was changed: use pob_apply to equip the chosen items, then pob_export save_as to open the variant in PoB.",
		}
	end)
end

-- Item data: PoB's own unique list, base types and affix tables, so they follow PoB updates.

local function activeLines(item, lines)
	local out = {}
	for _, ml in ipairs(lines or {}) do
		if Skill.lineOn(item, ml) then out[#out + 1] = strip(ml.line) end
	end
	return out
end

local uniqueCache
local function uniqueList()
	if uniqueCache then return uniqueCache end
	local list, seen = {}, {}
	for kind, raws in pairs(data.uniques) do
		if kind ~= "race" then -- race rewards cannot be obtained any more
			for _, raw in pairs(raws) do
				local ok, item = pcall(newItem, raw, "UNIQUE", true)
				local name = ok and item and item.base and (item.title or item.name)
				if name and not seen[name] then
					seen[name] = true
					list[#list + 1] = {
						name = name, base = item.baseName, type = item.type, raw = raw,
						level = item.requirements and item.requirements.level or 0,
						implicits = activeLines(item, item.implicitModLines), mods = activeLines(item, item.explicitModLines),
					}
				end
			end
		end
	end
	table.sort(list, function(x, y) return x.name < y.name end)
	uniqueCache = list
	return list
end
uniqueItem = function(name)
	local n = tostring(name):lower()
	for _, u in ipairs(uniqueList()) do
		if u.name:lower() == n then return newItem(u.raw, "UNIQUE", true) end
	end
	error("Unknown unique '" .. tostring(name) .. "' (search with pob_find_items)", 0)
end

local function slotOrError(slot)
	local slots = build.itemsTab.slots
	-- "Ring" is Ring 1, "Weapon" Weapon 1…
	if slot and not slots[slot] and slots[slot .. " 1"] then slot = slot .. " 1" end
	local s = slot and slots[slot]
	if not s or (s.IsShown and not s:IsShown() and not slot:match("^Jewel")) then
		local names, jewels = {}, 0
		for _, x in ipairs(build.itemsTab.orderedSlots) do
			if x:IsShown() then if x.slotName:match("^Jewel") then jewels = jewels + 1 else names[#names + 1] = x.slotName end end
		end
		error((s and ("Slot '" .. slot .. "' is not available to this build") or ("Unknown slot '" .. tostring(slot) .. "'")) .. ". Slots: " .. table.concat(names, ", ") ..
			(jewels > 0 and (", and " .. jewels .. " jewel sockets ('Jewel <node id>', pob_jewel_sockets lists them)") or ""), 0)
	end
	return s
end

local function baseItem(baseName, title)
	if not baseByName(baseName) then error("Unknown base type '" .. tostring(baseName) .. "' (use pob_find_items kind 'base')", 0) end
	local item = newItem("Rarity: RARE\n" .. (title or "Test Item") .. "\n" .. baseName, "RARE")
	if not item.base then error("PoB could not build an item from base '" .. baseName .. "'", 0) end
	return item
end

-- Every regular prefix/suffix that can roll on this base at this item level, best tier per mod group.
local function affixTiers(item, ilvl)
	local groups = {}
	for id, mod in pairs(item.affixes or {}) do
		if (mod.type == "Prefix" or mod.type == "Suffix") and (mod.level or 0) <= ilvl and item:GetModSpawnWeight(mod) > 0 then
			local k = mod.type .. ":" .. tostring(mod.group)
			local g = groups[k]
			if not g then g = { tiers = 0 }; groups[k] = g end
			g.tiers = g.tiers + 1
			if not g.mod or mod.level > g.mod.level then g.id, g.mod = id, mod end
		end
	end
	local list = {}
	for _, g in pairs(groups) do list[#list + 1] = g end
	table.sort(list, function(x, y) return x.id < y.id end)
	return list
end
-- Every tier of one mod group that can roll at this item level, best first (for trade minimums)
local function groupTiers(item, ilvl, kind, group)
	local list = {}
	for id, mod in pairs(item.affixes or {}) do
		if mod.type == kind and mod.group == group and (mod.level or 0) <= ilvl and item:GetModSpawnWeight(mod) > 0 then
			list[#list + 1] = { id = id, tier_level = mod.level, text = table.concat(mod, " / ") }
		end
	end
	table.sort(list, function(x, y) return (x.tier_level or 0) > (y.tier_level or 0) end)
	return list
end
local function modLines(mod, roll)
	local out = {}
	for _, line in ipairs(mod) do out[#out + 1] = itemLib.applyRange(line, roll) end
	return out
end
local function withExtraLines(raw, lines, modTags)
	local item = newItem(raw)
	for _, l in ipairs(lines) do table.insert(item.explicitModLines, { line = l, modTags = modTags or {} }) end
	return newItem(item:BuildRaw())
end
-- A mod line without its numbers: "18% increased Cast Speed" and "(30-34)% increased Cast Speed" match
local function modSig(line) return (strip(line):gsub("%b()", "#"):gsub("[%d%.]+", "#"):lower()) end
-- The numbers of a rolled line, and the {min, max} of each number of a mod line ("(39-42)%": {39, 42})
local function lineNums(line)
	local t = {}
	for n in strip(line):gsub("%b[]", ""):gmatch("%d+%.?%d*") do t[#t + 1] = tonumber(n) end
	return t
end
local function rangeNums(line)
	local ranges = {}
	local s = strip(line):gsub("%((%d+%.?%d*)%-(%d+%.?%d*)%)", function(x, y) ranges[#ranges + 1] = { tonumber(x), tonumber(y) }; return "\1" end)
	local out, k, pos = {}, 0, 1
	while true do
		local i = s:find("[\1%d]", pos)
		if not i then break end
		if s:sub(i, i) == "\1" then k = k + 1; out[#out + 1] = ranges[k]; pos = i + 1
		else
			local n = s:match("^%d+%.?%d*", i)
			out[#out + 1] = { tonumber(n), tonumber(n) }; pos = i + #n
		end
	end
	return out
end
local function fmtNum(n) return (math.abs(n - math.floor(n + 0.5)) < 1e-9) and tostring(math.floor(n + 0.5)) or string.format("%.2f", n):gsub("0+$", "") end
local function withNums(line, nums)
	local k = 0
	return (strip(line):gsub("%d+%.?%d*", function(n) k = k + 1; return nums[k] and fmtNum(nums[k]) or n end))
end

-- Which affixes make up an item's explicit lines. The game shows one line per stat: "94% increased Energy Shield" can be
-- a pure Energy Shield prefix plus the Energy Shield part of a hybrid. The search finds tiers whose rolls add up to every
-- line, preferring a split within 3 prefixes and 3 suffixes, then the fewest affixes.
-- Returns { used = {Prefix, Suffix}, unknown = {lines}, affixes = { {kind, key, id, parts = {sig = nums}, text} }, sigs }
-- A line as the game shows it (PoB keeps crafted lines as "(39-42)% ..." with a roll)
local function rolledLine(e)
	if e.range and e.line:find("%((%-?%d+%.?%d*)%-(%-?%d+%.?%d*)%)") then return itemLib.applyRange(e.line:gsub("\n", " "), e.range) end
	return e.line
end
local function share_any(share, s)
	for _, parts in pairs(share) do if parts[s] then return true end end
	return false
end
-- slack: { [line signature] = 0.25 } lets those lines be up to 25% outside the tier ranges
local function decomposeAffixes(item, base, ilvl, slack)
	slack = slack or {}
	local sigs, order = {}, {}
	for idx, e in ipairs(item.explicitModLines or {}) do
		local text = rolledLine(e)
		local s = modSig(text)
		local v = sigs[s]
		if not v then
			v = { nums = lineNums(text), idx = { idx }, line = text }
			sigs[s] = v; order[#order + 1] = s
		else
			local n = lineNums(text)
			for i = 1, #v.nums do v.nums[i] = v.nums[i] + (n[i] or 0) end
			table.insert(v.idx, idx)
		end
	end
	-- Mod groups of the base whose every line is on the item, with their tiers. A tier that no longer rolls (weight 0
	-- everywhere) still counts when its group rolls on this base: older items keep it.
	local inPool = {}
	for _, mod in pairs(base.affixes or {}) do
		if (mod.type == "Prefix" or mod.type == "Suffix") and base:GetModSpawnWeight(mod) > 0 then inPool[mod.type .. ":" .. tostring(mod.group)] = true end
	end
	-- A tier made for other bases (a one-handed tier on a crossbow) is not one: only those that roll here or nowhere
	local function rollsHereOrNowhere(mod)
		if base:GetModSpawnWeight(mod) > 0 then return true end
		for _, w in ipairs(mod.weightVal or {}) do if (w or 0) > 0 then return false end end
		return true
	end
	local groups, byKey = {}, {}
	for id, mod in pairs(base.affixes or {}) do
		if (mod.type == "Prefix" or mod.type == "Suffix") and (mod.level or 0) <= ilvl and inPool[mod.type .. ":" .. tostring(mod.group)] and #mod > 0
			and rollsHereOrNowhere(mod) then
			local ranges, ok = {}, true
			for _, l in ipairs(mod) do
				local s = modSig(l)
				if not sigs[s] then ok = false; break end
				ranges[s] = rangeNums(l)
			end
			if ok then
				local key = mod.type .. ":" .. tostring(mod.group)
				local g = byKey[key]
				if not g then g = { kind = mod.type, key = key, tiers = {} }; byKey[key] = g; groups[#groups + 1] = g end
				g.tiers[#g.tiers + 1] = { id = id, ranges = ranges, level = mod.level or 0 }
			end
		end
	end
	table.sort(groups, function(x, y) return x.key < y.key end)
	for _, g in ipairs(groups) do table.sort(g.tiers, function(x, y) return x.level > y.level end) end
	local coverBy = {}
	for _, s in ipairs(order) do
		coverBy[s] = {}
		for _, g in ipairs(groups) do if g.tiers[1].ranges[s] then table.insert(coverBy[s], g) end end
	end
	-- Does the sum of the chosen tiers' ranges contain the line's numbers?
	local function fits(s, chosen)
		local v, sl = sigs[s].nums, slack[s] or 0
		for i = 1, #v do
			local lo, hi = 0, 0
			for _, t in ipairs(chosen) do local r = t.ranges[s][i]; if not r then return false end lo = lo + r[1] * (1 - sl); hi = hi + r[2] * (1 + sl) end
			if v[i] < lo - 1e-6 or v[i] > hi + 1e-6 then return false end
		end
		return true
	end
	local best, nodes = nil, 0
	local pick, state = {}, {} -- state[key] = tier or false (excluded)
	local function score(explained)
		local n = { Prefix = 0, Suffix = 0 }
		local count = 0
		for _, g in ipairs(groups) do if state[g.key] then n[g.kind] = n[g.kind] + 1; count = count + 1 end end
		local capOK = n.Prefix <= 3 and n.Suffix <= 3
		return { explained, capOK and 1 or 0, -count }, n
	end
	local function better(a, b)
		for i = 1, 3 do if a[i] ~= b[i] then return a[i] > b[i] end end
		return false
	end
	local function dfs(i, explained)
		nodes = nodes + 1
		if nodes > 20000 then return end
		if i > #order then
			local sc, n = score(explained)
			if not best or better(sc, best.score) then
				local snap = {}
				for k, v in pairs(state) do if v then snap[k] = v end end
				best = { score = sc, state = snap, used = n }
			end
			return
		end
		local s = order[i]
		local decided, open = {}, {}
		for _, g in ipairs(coverBy[s]) do
			if state[g.key] then decided[#decided + 1] = state[g.key]
			elseif state[g.key] == nil then open[#open + 1] = g end
		end
		-- Every subset of the open groups, each with each of its tiers
		local function choose(j, chosen, added)
			if j > #open then
				if #chosen > 0 and fits(s, chosen) then dfs(i + 1, explained + 1) end
				return
			end
			local g = open[j]
			for _, t in ipairs(g.tiers) do
				state[g.key] = t
				chosen[#chosen + 1] = t
				choose(j + 1, chosen, added + 1)
				chosen[#chosen] = nil
			end
			state[g.key] = false
			choose(j + 1, chosen, added)
			state[g.key] = nil
		end
		local chosen = {}
		for _, t in ipairs(decided) do chosen[#chosen + 1] = t end
		choose(1, chosen, 0)
		-- Or the line comes from outside the pool: no chosen group may touch it
		if #decided == 0 then
			for _, g in ipairs(open) do state[g.key] = false end
			dfs(i + 1, explained)
			for _, g in ipairs(open) do state[g.key] = nil end
		end
	end
	dfs(1, 0)
	local res = { used = { Prefix = 0, Suffix = 0 }, unknown = {}, affixes = {}, sigs = sigs }
	if not best then
		for _, s in ipairs(order) do res.unknown[#res.unknown + 1] = strip(sigs[s].line) end
		return res
	end
	res.used = best.used
	-- Share of each affix in each line: every tier starts at its minimum, the rest goes in order up to each maximum
	local share = {}
	for _, s in ipairs(order) do
		local list = {}
		for _, g in ipairs(coverBy[s]) do if best.state[g.key] then list[#list + 1] = g end end
		if #list > 0 then
			local v, sl = sigs[s].nums, slack[s] or 0
			for _, g in ipairs(list) do share[g.key] = share[g.key] or {}; share[g.key][s] = {} end
			for i = 1, #v do
				local rest = v[i]
				for _, g in ipairs(list) do local r = best.state[g.key].ranges[s][i]; local lo = r[1] * (1 - sl); share[g.key][s][i] = lo; rest = rest - lo end
				for _, g in ipairs(list) do
					local r = best.state[g.key].ranges[s][i]
					local add = math.max(0, math.min(rest, r[2] * (1 + sl) - r[1] * (1 - sl)))
					share[g.key][s][i] = share[g.key][s][i] + add; rest = rest - add
				end
			end
		end
	end
	-- A line no tier explains, but shaped like a mod group of the base that is not used yet (a value from another
	-- patch, or typed by hand in PoB): it is taken as that group's affix
	local lost = {}
	for _, s in ipairs(order) do if not share_any(share, s) then lost[s] = true end end
	local loose = {}
	table.sort(groups, function(x, y)
		local nx, ny = 0, 0
		for _ in pairs(x.tiers[1].ranges) do nx = nx + 1 end
		for _ in pairs(y.tiers[1].ranges) do ny = ny + 1 end
		if nx ~= ny then return nx > ny end
		return x.key < y.key
	end)
	for _, g in ipairs(groups) do
		if not best.state[g.key] then
			local all = true
			for s in pairs(g.tiers[1].ranges) do if not lost[s] then all = false end end
			if all then
				best.state[g.key] = g.tiers[1]; loose[g.key] = true; share[g.key] = {}
				for s in pairs(g.tiers[1].ranges) do
					lost[s] = nil
					share[g.key][s] = {}
					for i, n in ipairs(sigs[s].nums) do share[g.key][s][i] = n end
				end
				res.used[g.kind] = res.used[g.kind] + 1
			end
		end
	end
	table.sort(groups, function(x, y) return x.key < y.key end)
	res.unknown, res.lost = {}, {}
	for _, s in ipairs(order) do if lost[s] then res.unknown[#res.unknown + 1] = strip(sigs[s].line); res.lost[s] = true end end
	for key in pairs(loose) do for s in pairs(share[key]) do res.lost[s] = true end end
	for _, g in ipairs(groups) do
		local t = best.state[g.key]
		if t then
			local texts, merged, outside = {}, false, false
			for _, s in ipairs(order) do
				if share[g.key][s] then
					for i, n in ipairs(share[g.key][s]) do
						local r = t.ranges[s] and t.ranges[s][i]
						if r and (n < r[1] - 1e-6 or n > r[2] + 1e-6) then outside = true end
						share[g.key][s][i] = math.floor(n * 100 + 0.5) / 100
					end
					texts[#texts + 1] = withNums(sigs[s].line, share[g.key][s])
					local n = 0
					for _, h in ipairs(coverBy[s]) do if best.state[h.key] then n = n + 1 end end
					if n > 1 then merged = true end
				end
			end
			res.affixes[#res.affixes + 1] = { kind = g.kind, key = g.key, id = t.id, parts = share[g.key], text = table.concat(texts, " / "), merged = merged or nil, loose = loose[g.key], outside = (outside and not loose[g.key]) or nil }
		end
	end
	return res
end
-- The item without one affix: its part of each line is taken off (a line left at zero goes)
local function withoutAffixes(raw, dec, affs)
	local item = newItem(raw)
	local keep, seen = {}, {}
	for _, e in ipairs(item.explicitModLines) do
		local s = modSig(e.line)
		local parts = {}
		for _, aff in ipairs(affs) do if aff.parts[s] then parts[#parts + 1] = aff.parts[s] end end
		if #parts == 0 then keep[#keep + 1] = e
		elseif not seen[s] then
			seen[s] = true
			local total, left, any = dec.sigs[s].nums, {}, false
			for i = 1, #total do
				left[i] = total[i]
				for _, part in ipairs(parts) do left[i] = left[i] - (part[i] or 0) end
				if left[i] > 1e-6 then any = true end
			end
			if any then
				local copy = {}
				for k, v in pairs(e) do copy[k] = v end
				copy.line, copy.range = withNums(dec.sigs[s].line, left), nil
				keep[#keep + 1] = copy
			end
		end
	end
	item.explicitModLines = keep
	return newItem(item:BuildRaw()):BuildRaw()
end
local function withoutAffix(raw, dec, aff) return withoutAffixes(raw, dec, { aff }) end
-- The affixes of an item, with the fallbacks for an item level PoB got wrong and values from an older patch
local function decomposeItem(cur, blank)
	local il = (cur.itemLevel or 0) > 1 and cur.itemLevel or 100
	local dec = decomposeAffixes(cur, blank, il)
	local function misses(d) local n = #d.unknown for _, x in ipairs(d.affixes) do if x.loose then n = n + 1 end end return n end
	if misses(dec) > 0 and il < 100 then
		local d2 = decomposeAffixes(cur, blank, 100)
		if misses(d2) < misses(dec) then dec = d2 end
	end
	if misses(dec) > 0 then
		local sl = {}
		for s in pairs(dec.lost) do sl[s] = 0.25 end
		for _, lvl in ipairs({ il, 100 }) do
			local d2 = decomposeAffixes(cur, blank, lvl, sl)
			if misses(d2) < misses(dec) then dec = d2 end
		end
	end
	return dec
end
-- A line outside this base's pool (a newer affix, an essence or a desecrated modifier) still takes an affix slot.
-- Each goes where the 3/3 limit forces it, else to suffix for resistances, attributes, speed and critical lines.
-- Returns the slots used, unknown lines included, and those lines as affixes a Chaos Orb can remove.
local function withUnknown(dec, limit)
	local used, extra = { Prefix = dec.used.Prefix, Suffix = dec.used.Suffix }, {}
	for _, line in ipairs(dec.unknown or {}) do
		local l = line:lower()
		local guess = (l:find("resist") or l:find("to strength") or l:find("to dexterity") or l:find("to intelligence") or l:find("to all attributes")
			or l:find("speed") or l:find("critical")) and "Suffix" or "Prefix"
		local side = used.Prefix >= limit and "Suffix" or used.Suffix >= limit and "Prefix" or guess
		used[side] = used[side] + 1
		local sg = modSig(line)
		extra[#extra + 1] = { kind = side, key = "Unknown:" .. line, text = line, unrecognised = true,
			parts = { [sg] = dec.sigs and dec.sigs[sg] and dec.sigs[sg].nums or lineNums(line) } }
	end
	return used, extra
end

-- How good each equipped rare is: every affix against the best tier of its group at its top roll (100 = six affixes,
-- all best tier, top roll), and what the same item with every affix perfect would give. Upgrading an item into a
-- better copy of itself changes nothing else in the build: that gain is the surest one to aim for on trade.
local GEAR_SLOTS = { "Weapon 1", "Weapon 2", "Weapon 1 Swap", "Weapon 2 Swap", "Weapon 1 Set 3", "Weapon 2 Set 3", "Helmet", "Body Armour", "Gloves", "Boots", "Amulet", "Ring 1", "Ring 2", "Belt" }
-- Trade searches (opened by the player; nothing here contacts the site): the bridge gives the query, src/trade.mjs makes the
-- link. Stat ids come from PoB's mod data (tradeHashes).
-- Stats the site also totals over every source (hybrids, all-resistance lines): the copy may roll them differently
local Trade = { PSEUDO = { ["+# to maximum life"] = "life", ["+# to maximum mana"] = "mana", ["#% increased movement speed"] = "increased_movement_speed",
	["+# to strength"] = "strength", ["+# to dexterity"] = "dexterity", ["+# to intelligence"] = "intelligence",
	["+#% to fire resistance"] = "fire_resistance", ["+#% to cold resistance"] = "cold_resistance", ["+#% to lightning resistance"] = "lightning_resistance",
	["+#% to chaos resistance"] = "chaos_resistance" } }
-- Item category of the trade site for each PoB base type
Trade.CATEGORY = { Ring = "accessory.ring", Amulet = "accessory.amulet", Belt = "accessory.belt", ["Body Armour"] = "armour.chest", Helmet = "armour.helmet",
	Gloves = "armour.gloves", Boots = "armour.boots", Shield = "armour.shield", Buckler = "armour.buckler", Focus = "armour.focus", Quiver = "armour.quiver",
	Jewel = "jewel", Bow = "weapon.bow", Crossbow = "weapon.crossbow", Talisman = "weapon.talisman", Staff = "weapon.staff", Spear = "weapon.spear",
	Flail = "weapon.flail", Sceptre = "weapon.sceptre", Wand = "weapon.wand", Claw = "weapon.claw", Dagger = "weapon.dagger",
	["One Hand Axe"] = "weapon.oneaxe", ["One Hand Mace"] = "weapon.onemace", ["One Hand Sword"] = "weapon.onesword",
	["Two Hand Axe"] = "weapon.twoaxe", ["Two Hand Mace"] = "weapon.twomace", ["Two Hand Sword"] = "weapon.twosword" }
function Trade.categoryOf(item)
	local b = item.base or {}
	if item.type == "Shield" and b.tags and b.tags.buckler then return Trade.CATEGORY.Buckler end
	if item.type == "Staff" and b.subType == "Warstaff" then return "weapon.warstaff" end
	return Trade.CATEGORY[item.type]
end
-- The stats the site knows (id: text), from PoB's copy of its list; false when this PoB has none
function Trade.siteStats()
	if Trade.stats == nil then
		Trade.stats = false
		local ok, groups = pcall(LoadModule, "Data/TradeSiteStats")
		if ok and type(groups) == "table" then
			local t = {}
			for _, g in ipairs(groups) do for _, e in ipairs(g.entries or {}) do t[e.id] = e.text end end
			if next(t) then Trade.stats = t end
		end
	end
	return Trade.stats
end
-- A search never names the base: the site finds nothing then (December 2026). The item's category stands for it, and
-- the base's own implicit lines tell it apart (a Toxic Quiver by its poison magnitude), asked at any value.
-- Returns the query's filters and those implicit stat filters.
function Trade.baseFilters(item)
	local need, byText = {}, {}
	-- The site writes "#% to Cold Resistance" for "+(20-30)% to Cold Resistance"
	for id, text in pairs(Trade.siteStats() or {}) do if id:find("^implicit%.") then byText[(tostring(text):lower():gsub("^%+", ""))] = id end end
	for line in tostring(item.base and item.base.implicit or ""):gmatch("[^\n]+") do
		local id = byText[(modSig(line):gsub("^%+", ""))]
		if id then need[#need + 1] = { id = id } end
	end
	local cat = Trade.categoryOf(item)
	return { type_filters = { filters = { category = cat and { option = cat } or nil, rarity = { option = "nonunique" } } } }, need
end
-- Trade stat and value of each line of an affix; the site compares "Adds # to #" by its average
local function tradeParts(mod, aff)
	local out = {}
	if not mod or type(mod.tradeHashes) ~= "table" or (mod.type ~= "Prefix" and mod.type ~= "Suffix") then return out end
	for hash, texts in pairs(mod.tradeHashes) do
		local line = type(texts) == "table" and texts[1] or nil
		local sig = line and modSig(line)
		local part = sig and not sig:find("reduced") and not sig:find("less") and aff.parts[sig]
		if part and (#part == 1 or #part == 2) then
			local ps = Trade.PSEUDO[sig]
			out[#out + 1] = { id = ps and ("pseudo.pseudo_" .. (ps:find("^increased") and "" or "total_") .. ps) or "explicit.stat_" .. tostring(hash),
				value = #part == 2 and (part[1] + part[2]) / 2 or part[1] }
		end
	end
	return out
end
-- Resistances an item gives (all elemental counts for each element), as the trade site's pseudo totals do
local function itemResists(item)
	local t = { Fire = 0, Cold = 0, Lightning = 0, Chaos = 0 }
	for _, m in ipairs(item.modList or (item.slotModList and item.slotModList[1]) or {}) do
		local e = type(m.name) == "string" and m.type == "BASE" and #m == 0 and type(m.value) == "number" and m.name:match("^(%a+)Resist$")
		if e == "Elemental" then t.Fire, t.Cold, t.Lightning = t.Fire + m.value, t.Cold + m.value, t.Lightning + m.value
		elseif e and t[e] then t[e] = t[e] + m.value end
	end
	-- Runes stay with the old item: a replacement gets its own, so they are not asked of it
	for _, l in ipairs(item.runeModLines or {}) do
		local line = (l.line or ""):lower()
		local v = tonumber(line:match("([%d%.]+)%%"))
		if v and line:find("resistance") then
			if line:find("all elemental") then t.Fire, t.Cold, t.Lightning = t.Fire - v, t.Cold - v, t.Lightning - v
			else for _, e in ipairs({ "Fire", "Cold", "Lightning", "Chaos" }) do if line:find(e:lower()) then t[e] = t[e] - v end end end
		end
	end
	return t
end
-- A copy of the item at least as good on the affixes this build values (weighted by what each one is worth, per point),
-- that keeps the affixes requirements need and the resistances the build would otherwise lose under its caps
local function betterCopyQuery(item, affs, out)
	local byId, order, keep, total = {}, {}, {}, 0
	local kept = {}
	for _, x in ipairs(affs) do
		local n = #x.parts
		for _, p in ipairs(x.parts) do
			if x.need then
				kept[p.id] = (kept[p.id] or 0) + p.value
			elseif (x.worth or 0) >= 0.3 and p.value > 0 then
				local e = byId[p.id]
				if not e then e = { worth = 0, value = 0 }; byId[p.id] = e; order[#order + 1] = p.id end
				e.worth, e.value = e.worth + x.worth / n, e.value + p.value
				total = total + x.worth / n
			end
		end
	end
	if #order == 0 then return nil end
	local weighted = {}
	for _, id in ipairs(order) do weighted[#weighted + 1] = { id = id, value = { weight = math.floor(byId[id].worth / byId[id].value * 1000 + 0.5) / 1000 } } end
	local res = itemResists(item)
	for _, e in ipairs({ "Fire", "Cold", "Lightning", "Chaos" }) do
		local atCap = (out["Missing" .. e .. "Resist"] or 1) == 0
		local need = atCap and res[e] - (out[e .. "ResistOverCap"] or 0) or (e ~= "Chaos" and res[e] or 0)
		local id = "pseudo.pseudo_total_" .. e:lower() .. "_resistance"
		if need > 0 then kept[id] = math.max(kept[id] or 0, need) end
	end
	for id, v in pairs(kept) do keep[#keep + 1] = { id = id, value = { min = math.floor(v * 10 + 1e-6) / 10 } } end
	local filters, implicit = Trade.baseFilters(item)
	for _, f in ipairs(implicit) do keep[#keep + 1] = f end
	table.sort(keep, function(x, y) return x.id < y.id end)
	local stats = { { type = "weight", value = { min = math.floor(total * 100) / 100 }, filters = weighted } }
	if #keep > 0 then stats[2] = { type = "and", filters = keep } end
	return { status = { option = "securable" }, stats = stats, filters = filters }
end

function M.gear_score(a)
	needBuild()
	local it = build.itemsTab
	local mainGroup = build.skillsTab.socketGroupList[build.mainSocketGroup]
	local mainSet = mainGroup and groupWeaponSet(mainGroup) or 1
	local wanted = {}
	for _, n in ipairs(a.slots or GEAR_SLOTS) do wanted[#wanted + 1] = n end
	return withTemp(gearConfig(a), nil, function()
		local ctx = gearContext(a)
		local full = ctx.useFull
		local obj = ctx.objective
		local t0, budget = os.clock(), a.time_budget_s or 90
		local rows, skipped = {}, {}
		local function isDead(x) return math.abs(x.worth_pct or 0) < 0.5 and math.abs(x.ehp_worth_pct or 0) < 0.5 and not x.needed_for and not x.not_measured end
		for _, name in ipairs(wanted) do
			local slot = it.slots[name]
			local cur = slot and slot.selItemId and it.items[slot.selItemId]
			local onSet = Sets.ofSlot(name)
			if not slot then
				-- No third set before PoB 0.25
				if onSet ~= 3 or a.slots then error("Unknown slot '" .. tostring(name) .. "'", 0) end
			elseif not cur then -- nothing equipped
			elseif onSet and onSet ~= mainSet and not a.slots then
				skipped[#skipped + 1] = { slot = name, item = cur.name, reason = "weapon set " .. onSet .. ", the main skill uses set " .. mainSet }
			elseif cur.rarity ~= "RARE" then
				skipped[#skipped + 1] = { slot = name, item = cur.name, reason = (cur.rarity == "UNIQUE" and "unique: its mods are fixed (pob_rank_uniques compares uniques)" or (tostring(cur.rarity):lower() .. " item")) }
			elseif os.clock() - t0 > budget then
				skipped[#skipped + 1] = { slot = name, item = cur.name, reason = "time budget reached" }
			else
				local okR, row = pcall(function()
					local blank = baseItem(cur.baseName)
					local dec = decomposeItem(cur, blank)
					local raw0 = cur:BuildRaw()
					local function calc(item) return withEquips({ { item = item, slot = name } }, function() return ctx.calcFunc({}, full) end) end
					local base = calc(newItem(raw0))
					local b0, e0 = base[obj] or 0, base.TotalEHP or 0
					local function pct(x, y) return y ~= 0 and num((x - y) / math.abs(y) * 100) or nil end
					-- What the build loses without the affix, in % of the build as it is (as pob_worth measures)
					local function lost(now, without) return now ~= 0 and num((now - without) / math.abs(now) * 100) or nil end
					-- The ideal copies replace only the affixes below the target: a roll already above it stays
					local affs, sumQ, toTop, toAvg, addTop, addAvg, forTrade, src = {}, 0, {}, {}, {}, {}, {}, {}
					local reqBefore = {}
					for _, r in ipairs(unmetRequirements(base)) do reqBefore[r.stat] = r.value end
					for _, aff in ipairs(dec.affixes) do
						local mod = blank.affixes[aff.id]
						local tiers = mod and groupTiers(blank, 100, mod.type, mod.group) or {}
						local best = tiers[1] and blank.affixes[tiers[1].id] or mod
						local rank
						for i, t in ipairs(tiers) do if t.id == aff.id then rank = i end end
						-- Roll against the best tier's top value, line by line ("Adds 1 to 224": the sum of both numbers)
						local qs = {}
						for sig, part in pairs(aff.parts) do
							for _, line in ipairs(best or {}) do
								if modSig(line) == sig then
									local r, got, top = rangeNums(line), 0, 0
									for i, n in ipairs(part) do if r[i] then got = got + n; top = top + r[i][2] end end
									if top > 0 then qs[#qs + 1] = math.min(1, got / top) end
								end
							end
						end
						local q, qAvg = 0, 0
						for _, x in ipairs(qs) do q = q + x / #qs end
						-- The best tier's average roll, on the same scale
						local ga, ta = 0, 0
						for sig in pairs(aff.parts) do
							for _, line in ipairs(best or {}) do
								if modSig(line) == sig then for _, r in ipairs(rangeNums(line)) do ga = ga + (r[1] + r[2]) / 2; ta = ta + r[2] end end
							end
						end
						qAvg = ta > 0 and ga / ta or 1
						sumQ = sumQ + q
						local without = withoutAffix(raw0, dec, aff)
						local o = calc(newItem(without))
						-- Requirements the item would no longer meet without it (an attribute that looks useless)
						local need = {}
						for _, r in ipairs(unmetRequirements(o)) do if not reqBefore[r.stat] or r.value < reqBefore[r.stat] then need[#need + 1] = r.text end end
						local up = best and q < 0.999 and calc(newItem(withExtraLines(without, modLines(best, 1), best.modTags):BuildRaw())) or nil
						local text = strip(aff.text)
						local lower = text:lower()
						affs[#affs + 1] = { type = aff.kind, text = text, tier = rank and string.format("T%d of %d", rank, #tiers) or "tier that no longer rolls",
							best_tier = best and table.concat(best, " / ") or nil, best_tier_level = best and best.level or nil, roll_pct = num(q * 100),
							worth_pct = lost(b0, o[obj] or 0), ehp_worth_pct = lost(e0, o.TotalEHP or 0),
							if_best_pct = up and pct(up[obj] or 0, b0) or nil, if_best_ehp_pct = up and pct(up.TotalEHP or 0, e0) or nil,
							needed_for = #need > 0 and need or nil, crit_only = Crit.row(ctx, o, base, obj, true),
							-- Recovery and utility: PoB computes them, but neither damage nor EHP shows them
							not_measured = (lower:find("leech") or lower:find("regenerat") or lower:find("recover") or lower:find("recoup") or lower:find("on kill")
								or lower:find("flask") or lower:find("charm") or lower:find("stun") or lower:find("movement") or lower:find("maximum mana")) and true or nil }
						-- For the trade link: valued by what the affix gives this build (% of the objective plus % of EHP);
						-- one a requirement needs, or that only utility shows (movement speed…), is kept at its value
						forTrade[#forTrade + 1] = { parts = tradeParts(mod, aff), need = #need > 0 or affs[#affs].not_measured,
							worth = (lost(b0, o[obj] or 0) or 0) + (obj ~= "TotalEHP" and lost(e0, o.TotalEHP or 0) or 0) }
						src[affs[#affs]] = aff
						if best and q < 0.999 then toTop[#toTop + 1] = aff; addTop[#addTop + 1] = best end
						if best and q < qAvg - 0.001 then toAvg[#toAvg + 1] = aff; addAvg[#addAvg + 1] = best end
					end
					-- An unrecognised line may be an affix PoB's data lacks: it takes a slot only while the item has fewer than 6
					local slotsLeft = math.max(1, #dec.affixes, 6 - #dec.unknown)
					local function ideal(list, mods, roll)
						local r = withoutAffixes(raw0, dec, list)
						for _, m in ipairs(mods) do r = withExtraLines(r, modLines(m, roll), m.modTags):BuildRaw() end
						return calc(newItem(r))
					end
					local perfect, avg = ideal(toTop, addTop, 1), ideal(toAvg, addAvg, 0.5)
					local open = math.max(0, 6 - #dec.affixes - #dec.unknown)
					table.sort(affs, function(x, y) return (x.worth_pct or 0) > (y.worth_pct or 0) end)
					local dead = {}
					for _, x in ipairs(affs) do if isDead(x) then dead[#dead + 1] = src[x] end end
					return { _dead = #dead > 0 and withoutAffixes(raw0, dec, dead) or nil, slot = name, item = cur.name, base = cur.baseName, item_level = cur.itemLevel, corrupted = cur.corrupted or nil,
						score = num(sumQ / slotsLeft * 100), affixes = affs, open_affixes = open > 0 and open or nil,
						unrecognised = #dec.unknown > 0 and dec.unknown or nil,
						perfect = { objective_gain_pct = pct(perfect[obj] or 0, b0), ehp_change_pct = pct(perfect.TotalEHP or 0, e0), changes = deltas(base, perfect), crit_only = Crit.row(ctx, perfect, base, obj) },
						best_tiers_average_roll = { objective_gain_pct = pct(avg[obj] or 0, b0), ehp_change_pct = pct(avg.TotalEHP or 0, e0) },
						trade_search = betterCopyQuery(cur, forTrade, base) }
				end)
				if okR then rows[#rows + 1] = row else skipped[#skipped + 1] = { slot = name, item = cur.name, reason = "could not be read: " .. tostring(row) } end
			end
		end
		table.sort(rows, function(x, y) return (x.perfect.objective_gain_pct or 0) > (y.perfect.objective_gain_pct or 0) end)
		local lines = {}
		if rows[1] then
			local r = rows[1]
			lines[#lines + 1] = string.format("Biggest sure gain: %s (%s, %.0f/100). The same affixes at their best tier give %+.1f%% %s at an average roll, %+.1f%% at the top roll (EHP %+.1f%%).",
				r.slot, tostring(r.item), r.score or 0, r.best_tiers_average_roll.objective_gain_pct or 0, obj, r.perfect.objective_gain_pct or 0, r.perfect.ehp_change_pct or 0)
			local top
			for _, x in ipairs(r.affixes) do if (x.if_best_pct or 0) > ((top and top.if_best_pct) or 0.5) then top = x end end
			if top then lines[#lines + 1] = string.format("On it, the affix to upgrade first: %s (%s, %.0f%% of the best roll): %+.1f%% at the best tier's top roll.", top.text, top.tier, top.roll_pct or 0, top.if_best_pct) end
		end
		local dead = {}
		for _, r in ipairs(rows) do
			for _, x in ipairs(r.affixes) do
				if isDead(x) then dead[#dead + 1] = x.text .. " (" .. r.slot .. ")" end
			end
		end
		-- Measured one at a time, two resistances over the cap each look free: drop them all at once to check
		local together = {}
		for _, r in ipairs(rows) do if r._dead then together[#together + 1] = { item = newItem(r._dead), slot = r.slot } end; r._dead = nil end
		if #dead > 0 then
			local now = ctx.calcFunc({}, full)
			local okT, out = pcall(withEquips, together, function() return ctx.calcFunc({}, full) end)
			local lossO = okT and (now[obj] or 0) ~= 0 and ((now[obj] or 0) - (out[obj] or 0)) / math.abs(now[obj]) * 100 or 0
			local lossE = okT and (now.TotalEHP or 0) ~= 0 and ((now.TotalEHP or 0) - (out.TotalEHP or 0)) / math.abs(now.TotalEHP) * 100 or 0
			local broken = {}
			for _, e in ipairs({ "Fire", "Cold", "Lightning", "Chaos" }) do
				if okT and (now[e .. "Resist"] or 0) > (out[e .. "Resist"] or 0) then broken[#broken + 1] = string.format("%s resistance %d%% to %d%%", e, now[e .. "Resist"], out[e .. "Resist"]) end
			end
			if okT and (lossO >= 0.5 or lossE >= 0.5 or #broken > 0) then
				lines[#lines + 1] = string.format("Each worth under 0.5%% of %s and of EHP alone: %s. They are not free together: dropping all of them costs %.1f%% %s and %.1f%% EHP%s. Give up one at a time and check in pob_what_if.",
					obj, table.concat(dead, "; "), lossO, obj, lossE, #broken > 0 and (" (" .. table.concat(broken, ", ") .. ")") or "")
			else
				lines[#lines + 1] = "Affixes worth under 0.5% of " .. obj .. " and of EHP, needed for no requirement, even all dropped together (the first to give up on an upgrade): " .. table.concat(dead, "; ") .. "."
			end
		end
		return { objective = obj, enemy = enemyInfo(), verdict = table.concat(lines, " "), crit_only_warning = Crit.warning(ctx.critWhy), results = rows, skipped = #skipped > 0 and skipped or nil,
			note = "score: each affix's roll against the top value of the best tier of its group (any item level), summed over 6 affixes (an open affix counts 0), so 100 is six best-tier affixes at their top roll. It rates the item, not its use to this build: worth_pct is what each affix gives this build: the % of " .. obj .. " lost without it, as pob_worth measures; ehp_worth_pct the same for EHP. Affixes are measured one at a time: two that give the same resistance are not independent (dropping both can uncap it), so test a set of changes together in pob_what_if. perfect: the same item with each affix at its best tier and top roll (runes, implicits and quality kept), best_tiers_average_roll the same at an average roll (still every affix at its best tier: a rare and expensive item, not what a normal purchase gives): the gain from finding a better copy of this item, with nothing else in the build changed. if_best_pct: that affix alone at its best tier's top roll. needed_for: requirements the build would miss without the affix. not_measured: recovery or utility (leech, regeneration, mana, flasks, stun, movement) that neither damage nor EHP shows: worth 0 does not mean useless. A best tier may need a higher item level than this item's (best_tier_level). trade_search: a link for the player to open: the same category (and the base's implicit when it has one: the site finds nothing when a search names a base), a weighted sum of the affixes this build values (weight per point = % of " .. obj .. (obj ~= "TotalEHP" and " plus % of EHP" or "") .. " the affix gives) at least this item's, keeping the affixes requirements need, utility affixes (not_measured) and the resistances the build would lose under its caps (runes left out: the player sockets new ones). unrecognised lines are not in it. Give it as a link; never fetch it. pob_trade_search makes the search for any base, weighted line by line. Nothing was changed." }
	end)
end

function M.find_items(a)
	needBuild()
	local q, limit = (a.query or ""):lower(), a.limit or 20
	local slot = a.slot and slotOrError(a.slot)
	if slot then a.slot = slot.slotName end
	if a.sub_type and (a.kind or "unique") == "unique" then error("sub_type filters base types: use kind 'base'", 0) end
	local rows, total, subTypes = {}, 0, nil
	if (a.kind or "unique") == "unique" then
		for _, u in ipairs(uniqueList()) do
			local hay = (u.name .. "\n" .. tostring(u.base) .. "\n" .. tostring(u.type) .. "\n" .. table.concat(u.implicits, "\n") .. "\n" .. table.concat(u.mods, "\n")):lower()
			if (q == "" or hay:find(q, 1, true)) and (not a.max_level or u.level <= a.max_level)
				and (not slot or build.itemsTab:IsItemValidForSlot(newItem(u.raw, "UNIQUE", true), a.slot)) then
				total = total + 1
				if #rows < limit then rows[#rows + 1] = { name = u.name, base = u.base, type = u.type, level_requirement = u.level, implicits = u.implicits, mods = u.mods } end
			end
		end
	else
		local names, bases = {}, baseIndex()
		for name, b in pairs(bases) do
			if not b.hidden and (q == "" or (name .. "\n" .. tostring(b.type) .. "\n" .. tostring(b.subType) .. "\n" .. tostring(b.implicit)):lower():find(q, 1, true)) then names[#names + 1] = name end
		end
		-- Highest level first: the end-game bases of each kind come before the leveling ones
		local function lvl(n) local b = bases[n]; return b.req and b.req.level or 0 end
		table.sort(names, function(x, y) if lvl(x) ~= lvl(y) then return lvl(x) > lvl(y) end return x < y end)
		local want = a.sub_type and a.sub_type:lower()
		subTypes = {}
		for _, name in ipairs(names) do
			local b = bases[name]
			if (not a.max_level or (b.req and b.req.level or 0) <= a.max_level) and (not slot or build.itemsTab:IsItemValidForSlot(baseItem(name), a.slot)) then
				local st = tostring(b.subType or b.type)
				subTypes[st] = (subTypes[st] or 0) + 1
			end
			if (not a.max_level or (b.req and b.req.level or 0) <= a.max_level) and (not want or tostring(b.subType or b.type):lower() == want)
				and (not slot or build.itemsTab:IsItemValidForSlot(baseItem(name), a.slot)) then
				total = total + 1
				if #rows < limit then
					rows[#rows + 1] = { name = name, type = b.type, sub_type = b.subType, level_requirement = b.req and b.req.level or 0, implicit = b.implicit and strip(b.implicit) or nil, armour = b.armour, weapon = b.weapon, flask = b.flask and true or nil }
				end
			end
		end
	end
	return { kind = a.kind or "unique", total_matches = total, items = rows, sub_types = subTypes,
		note = "From Path of Building's own item data. Ranges like (60-80) are the possible rolls." .. (subTypes and " Base types come highest level first; sub_types counts the matches of each kind (filter with sub_type)." or "") }
end

-- Try every unique that fits a slot, under the same constraints and config, and rank them.
-- A ranking of evaluated candidates: the best that keep the constraints, and up to 3 stronger ones that break one
local function splitRanked(rows, ctx, limit)
	table.sort(rows, function(x, y) return (x.objective_value or 0) > (y.objective_value or 0) end)
	local valid, breaking = {}, {}
	for _, r in ipairs(rows) do
		if r.ok and #valid < limit then
			-- The list is a ranking: say when an entry is a loss
			if (r.objective_value or 0) < ctx.b0 then r.worse_than_current = true end
			valid[#valid + 1] = r
		elseif not r.ok and #breaking < 3 and (r.objective_value or 0) > ((valid[1] and valid[1].objective_value) or ctx.b0) then
			local why = {}
			for _, v in ipairs(r.violations or {}) do if not v.already then why[#why + 1] = v.text end end
			breaking[#breaking + 1] = { name = r.name, objective_value = r.objective_value, objective_gain_pct = r.objective_gain_pct, breaks = table.concat(why, "; "), crit_only = r.crit_only }
		end
	end
	return valid, breaking
end

function M.rank_uniques(a)
	needBuild()
	local slot = slotOrError(a.slot)
	a.slot = slot.slotName
	local maxLevel = a.max_level or build.characterLevel
	local q = (a.query or ""):lower()
	local cur = slot.selItemId and build.itemsTab.items[slot.selItemId]
	return withTemp(gearConfig(a), nil, function()
		local ctx = gearContext(a)
		local cands = {}
		-- A weapon slot keeps the weapon type the skills need (a crossbow build gets crossbows), unless any_weapon_type
		local wantType = not a.any_weapon_type and a.slot:match("^Weapon") and cur and cur.type or nil
		local skippedType = 0
		for _, u in ipairs(uniqueList()) do
			if u.level <= maxLevel and (q == "" or (u.name .. "\n" .. table.concat(u.mods, "\n")):lower():find(q, 1, true)) then
				local item = newItem(u.raw, "UNIQUE", true)
				if build.itemsTab:IsItemValidForSlot(item, a.slot) then
					if wantType and item.type ~= wantType then skippedType = skippedType + 1
					else cands[#cands + 1] = { u = u, item = item } end
				end
			end
		end
		local t0, budget, rows, evaluated = os.clock(), a.time_budget_s or 60, {}, 0
		for _, cnd in ipairs(cands) do
			if os.clock() - t0 > budget then break end
			local ok, r = pcall(ctx.evaluate, { { item = cnd.item, slot = a.slot } })
			evaluated = evaluated + 1
			if ok then
				r.name, r.base, r.level_requirement = cnd.u.name, cnd.u.base, cnd.u.level
				r.currently_equipped = (cur and (cur.title or cur.name) == cnd.u.name) or nil
				rows[#rows + 1] = r
			end
		end
		local valid, breaking = splitRanked(rows, ctx, a.limit or 8)
		local lines = {}
		if valid[1] and (valid[1].objective_value or 0) > ctx.b0 then
			lines[#lines + 1] = string.format("Best unique that keeps your constraints: %s (%+.1f%% %s).", valid[1].name, valid[1].objective_gain_pct or 0, ctx.objective)
		else
			lines[#lines + 1] = string.format("No unique for %s beats your current item while keeping your constraints.", a.slot)
		end
		if breaking[1] then
			lines[#lines + 1] = string.format("Stronger but breaks a constraint: %s (%+.1f%%): %s.", breaking[1].name, breaking[1].objective_gain_pct or 0, breaking[1].breaks)
		end
		return {
			verdict = table.concat(lines, " "),
			slot = a.slot, current_item = cur and (cur.title or cur.name) or nil, objective = ctx.objective, base_value = num(ctx.b0),
			enemy = configValue(findVar("enemyIsBoss")), max_level = maxLevel, candidates = #cands, evaluated = evaluated,
			best_that_keep_constraints = valid, stronger_but_break_constraints = breaking, crit_only_warning = Crit.shown(ctx, valid, breaking),
			note = (evaluated < #cands and "Time budget reached: not every unique was evaluated. " or "") ..
				"Each unique is computed in PoB with average rolls of its current version, in place of the item in this slot. Nothing was changed. best_that_keep_constraints is a ranking: worse_than_current marks entries that lose to the current item. " ..
				(wantType and skippedType > 0 and ("Only " .. wantType .. "s are ranked, like the current weapon (" .. skippedType .. " other weapons left out: any_weapon_type includes them). ") or "") ..
				"For a unique that breaks a constraint, pob_compare_gear with 'owned' items finds what restores it.",
		}
	end)
end

-- Anoint (an amulet's "Allocates" notable) or rune: each one PoB offers for the equipped item is put on it and computed
function M.rank_augments(a)
	needBuild()
	local slot = slotOrError(a.slot)
	a.slot = slot.slotName
	local cur = slot.selItemId and build.itemsTab.items[slot.selItemId]
	if not cur then error("No item in " .. a.slot .. ": anoints and runes are ranked on the equipped item", 0) end
	local raw, cands, current, limited = cur:BuildRaw(), {}, nil, nil
	local k = a.socket or 1
	if a.kind == "anoints" then
		if not anointable(cur) then error(tostring(cur.name) .. " cannot be anointed: only amulets can (and items that say so)", 0) end
		current = cur.enchantModLines[1] and strip(cur.enchantModLines[1].line):match("^Allocates (.+)$")
		local anyRecipe = false
		for _, node in pairs(build.spec.tree.nodes) do if node.recipe and #node.recipe >= 1 then anyRecipe = true; break end end
		-- No recipe in the tree data yet (a new tree): the notables the trade site knows as anoints
		local bySite = {}
		if not anyRecipe then for _, x in ipairs(Trade.notables()) do bySite[x.id] = true end end
		if not anyRecipe and not next(bySite) then error("This PoB's passive tree data (version " .. tostring(build.spec.treeVersion) .. ") lists no anointable notables yet: PoB's own Anoint list is empty too. Rank anoints again after a PoB update.", 0) end
		for id, node in pairs(build.spec.tree.nodes) do
			-- A notable the tree already allocates gives nothing more
			if (bySite[id] or (node.recipe and #node.recipe >= 1)) and node.dn and not build.spec.allocNodes[id] then
				cands[#cands + 1] = { name = node.dn, node_id = id, effect = strip(table.concat(node.sd or {}, " / ")), make = function() return withAnoint(raw, node) end }
			end
		end
		table.sort(cands, function(x, y) return x.name < y.name end)
	else
		local n = cur.itemSocketCount or 0
		if n == 0 then error(tostring(cur.name) .. " has no rune socket", 0) end
		if k > n then error(string.format("%s has %d rune socket%s: socket must be 1 to %d", tostring(cur.name), n, n > 1 and "s" or "", n), 0) end
		current = cur.runes[k] ~= "None" and cur.runes[k] or nil
		-- A rune "Limited to: N" already worn that often cannot go here too
		local counts = Sets.runeCounts()
		limited = {}
		for _, rune in ipairs(build.itemsTab:GetValidRunesForItem(cur)) do
			local c = counts[rune.name]
			if c and rune.name ~= current and c.worn >= c.limit then limited[#limited + 1] = string.format("%s (limited to %d, already worn)", rune.name, c.limit)
			elseif rune.name ~= "None" and rune.name ~= current then
				cands[#cands + 1] = { name = rune.name, kind = rune.type, effect = strip(table.concat(rune.lines or {}, " / ")), level_requirement = rune.req,
					make = function() return withRune(raw, k, rune.name) end }
			end
		end
	end
	return withTemp(gearConfig(a), nil, function()
		local ctx = gearContext(a)
		local t0, budget, rows, evaluated = os.clock(), a.time_budget_s or 60, {}, 0
		for _, c in ipairs(cands) do
			if os.clock() - t0 > budget then break end
			local ok, r = pcall(function() return ctx.evaluate({ { item = c.make(), slot = a.slot } }) end)
			evaluated = evaluated + 1
			if ok then
				r.name, r.node_id, r.kind, r.effect, r.level_requirement = c.name, c.node_id, c.kind, c.effect, c.level_requirement
				r.replaces = nil -- the same item, with another anoint or rune
				rows[#rows + 1] = r
			end
		end
		local valid, breaking = splitRanked(rows, ctx, a.limit or 10)
		local what = a.kind == "anoints" and "anoint" or ("rune in socket " .. k)
		local lines = {}
		if valid[1] and (valid[1].objective_value or 0) > ctx.b0 then
			lines[#lines + 1] = string.format("Best %s that keeps your constraints: %s (%+.1f%% %s, in place of %s).", what, valid[1].name, valid[1].objective_gain_pct or 0, ctx.objective, current or "none")
		else
			lines[#lines + 1] = string.format("No %s beats %s while keeping your constraints.", what, current or "an empty one")
		end
		if breaking[1] then
			lines[#lines + 1] = string.format("Stronger but breaks a constraint: %s (%+.1f%%): %s.", breaking[1].name, breaking[1].objective_gain_pct or 0, breaking[1].breaks)
		end
		return {
			verdict = table.concat(lines, " "),
			slot = a.slot, item = cur.name, kind = a.kind, socket = a.kind ~= "anoints" and k or nil, sockets = a.kind ~= "anoints" and cur.itemSocketCount or nil,
			current = current, objective = ctx.objective, base_value = num(ctx.b0), candidates = #cands, evaluated = evaluated,
			best_that_keep_constraints = valid, stronger_but_break_constraints = breaking, crit_only_warning = Crit.shown(ctx, valid, breaking),
			not_ranked_limit_reached = limited and #limited > 0 and limited or nil,
			note = (evaluated < #cands and "Time budget reached: not every candidate was evaluated. " or "") ..
				(a.kind == "anoints" and "Each notable PoB can anoint (not those the tree already has) replaces the amulet's first anoint. " or
					"Each rune or soul core PoB allows on this item replaces the one in this socket; the other sockets keep theirs. Gains of several sockets do not add up: test the set in one pob_what_if scenario. ") ..
				"Computed in PoB. Nothing was changed.",
		}
	end)
end

-- What each craftable affix is worth for this build in a slot: the best tier of every mod group that can roll
-- on the base is added to the item (or to an empty base) and computed in PoB.
function M.rank_mods(a)
	needBuild()
	local slot = slotOrError(a.slot)
	a.slot = slot.slotName
	local cur = slot.selItemId and build.itemsTab.items[slot.selItemId]
	local baseName = a.base or (cur and cur.baseName)
	if not baseName then error("No item in " .. a.slot .. ": give a base type", 0) end
	local blank = baseItem(baseName)
	if not build.itemsTab:IsItemValidForSlot(blank, a.slot) then error("A " .. baseName .. " cannot go in slot '" .. a.slot .. "'", 0) end
	local onEmpty = a.on == "empty" or not cur or cur.baseName ~= baseName
	-- An empty base keeps its implicit (average roll), as pob_craft_item makes it
	local function emptyRaw()
		local lines = { "Rarity: RARE", "Test Item", baseName }
		local imp = {}
		for line in tostring(blank.base.implicit or ""):gmatch("[^\n]+") do imp[#imp + 1] = itemLib.applyRange(line, 0.5) end
		lines[#lines + 1] = "Implicits: " .. #imp
		for _, l in ipairs(imp) do lines[#lines + 1] = l end
		return newItem(table.concat(lines, "\n"), "RARE"):BuildRaw()
	end
	local startRaw = onEmpty and emptyRaw() or cur:BuildRaw()
	-- On the current item, the tiers it can roll are those of its own item level
	local ilvl, roll = a.item_level or (not onEmpty and (cur.itemLevel or 0) > 1 and cur.itemLevel) or 82, a.roll or 0.5
	return withTemp(gearConfig(a), nil, function()
		local ctx = gearContext(a)
		local function calc(item) return withEquips({ { item = item, slot = a.slot } }, function() return ctx.calcFunc({}, ctx.useFull) end) end
		local base = calc(newItem(startRaw))
		local b0 = base[ctx.objective] or 0
		-- An empty base in place of the current item can break what holds now (resistance caps, Spirit, requirements)
		local emptyBreaks
		if onEmpty then
			local before, t = {}, {}
			for _, v in ipairs(violations(ctx.useFull and ctx.baseFull or ctx.base, ctx.c)) do before[v.stat] = v.value or 0 end
			for _, v in ipairs(violations(base, ctx.c)) do if not before[v.stat] or (v.value or 0) < before[v.stat] - 1e-6 then t[#t + 1] = v.text end end
			emptyBreaks = #t > 0 and t or nil
		end
		local tiers = affixTiers(blank, ilvl)
		-- Affixes already on the item, split by value: a hybrid counts once, a line shared by two affixes is split
		local used, unknown, counted, present, dec = { Prefix = 0, Suffix = 0 }, {}, {}, {}, nil
		if not onEmpty then
			dec = decomposeItem(cur, blank)
			unknown, present = dec.unknown, dec.affixes
			used = withUnknown(dec, cur.type == "Jewel" and 2 or 3)
			for _, aff in ipairs(present) do counted[aff.key] = aff end
		end
		-- Without one affix of the item: its share of each line is taken off
		local function without(aff) return withoutAffix(startRaw, dec, aff) end
		local t0, budget, rows, evaluated = os.clock(), a.time_budget_s or 60, {}, 0
		local noGearSpirit = (function() local env = build.calcsTab.mainEnv; local ok, f = pcall(function() return env.player.modDB:Flag(nil, "CannotGainSpiritFromEquipment") end); return ok and f or false end)()
		local tieStat = ctx.objective:find("DPS") and "TotalEHP" or "CombinedDPS"
		for _, g in ipairs(tiers) do
			if os.clock() - t0 > budget then break end
			local lines = modLines(g.mod, roll)
			local replaced
			local ok, out = pcall(function()
				-- The new tier takes the place of the item's affix of the same group; other affixes with the same stat stay
				local same = counted[g.mod.type .. ":" .. tostring(g.mod.group)]
				replaced = same and { same.text } or {}
				return calc(withExtraLines(same and without(same) or startRaw, lines, g.mod.modTags))
			end)
			evaluated = evaluated + 1
			if ok then
				local full = #replaced == 0 and used[g.mod.type] and used[g.mod.type] >= 3
				rows[#rows + 1] = {
					id = g.id, type = g.mod.type, text = table.concat(lines, " / "), possible_rolls = table.concat(g.mod, " / "),
					tier_level = g.mod.level, tiers = g.tiers, gain = num((out[ctx.objective] or 0) - b0),
					gain_pct = b0 ~= 0 and ctx.objective ~= "ManaNetPerSecond" and num(((out[ctx.objective] or 0) - b0) / math.abs(b0) * 100) or nil, changes = deltas(base, out),
					replaces = #replaced > 0 and table.concat(replaced, " / ") or nil, crit_only = Crit.row(ctx, out, base, ctx.objective),
					no_free_affix = full or nil, tie = (out[tieStat] or 0) - (base[tieStat] or 0),
					-- PoB counts nothing from Spirit on items when a passive forbids it ("cannot gain Spirit from equipment")
					no_effect_reason = noGearSpirit and table.concat(lines, " "):find("Spirit") and not deltas(base, out)
						and "The build cannot gain Spirit from equipment (a passive forbids it): Spirit on items gives nothing" or nil,
				}
			end
		end
		-- Equal gains (often 0 for the defensive affixes under a damage objective) go by the other side: EHP, or damage
		table.sort(rows, function(x, y)
			if x.gain ~= y.gain then return x.gain > y.gain end
			if math.abs(x.tie - y.tie) > 1e-9 then return x.tie > y.tie end
			return x.id < y.id
		end)
		for _, r in ipairs(rows) do r.tie = nil end
		local out = {}
		for i = 1, math.min(a.limit or 15, #rows) do out[i] = rows[i] end
		if a.show_tiers then
			for _, r in ipairs(out) do
				for _, g in ipairs(tiers) do
					if g.id == r.id then r.all_tiers = groupTiers(blank, ilvl, g.mod.type, g.mod.group); break end
				end
			end
		end
		-- An affix with no free slot: what it gives in place of the weakest affix of its type on the item,
		-- among those whose removal breaks no constraint (resistance caps, minimums) that holds now
		local startBad = {}
		for _, v in ipairs(violations(base, ctx.c)) do startBad[v.stat] = v.value or 0 end
		local function breaks(o)
			local list = {}
			for _, v in ipairs(violations(o, ctx.c)) do
				if not startBad[v.stat] or (v.value or 0) < startBad[v.stat] - 1e-6 then list[#list + 1] = v.text end
			end
			return list
		end
		-- Between affixes the objective values the same, the one that costs least of the other side goes: damage for a
		-- defensive objective, EHP for a damage one (a chaos resistance under a damage objective is not free)
		local second = ctx.objective:find("DPS") and "TotalEHP" or (ctx.fullBuild and "FullDPS" or "CombinedDPS")
		local full2 = ctx.useFull or second == "FullDPS"
		local function calc2(item) return withEquips({ { item = item, slot = a.slot } }, function() return ctx.calcFunc({}, full2) end) end
		local base2 = full2 and not ctx.useFull and calc2(newItem(startRaw)) or base
		local b2 = second and (base2[second] or 0) or 0
		-- PoB gives movement speed no value: it goes last
		local function lessLoss(x, y)
			local mx, my = x.text:find("Movement Speed") ~= nil, y.text:find("Movement Speed") ~= nil
			if mx ~= my then return my end
			if math.abs(x.loss - y.loss) > 1e-3 * math.max(1, math.abs(b0)) then return x.loss < y.loss end
			if math.abs((x.loss2 or 0) - (y.loss2 or 0)) > 1e-3 * math.max(1, math.abs(b2)) then return (x.loss2 or 0) < (y.loss2 or 0) end
			-- Then the affix whose loss changes least of everything else (mana, defences): rarity before maximum mana
			return (x.impact or 0) < (y.impact or 0)
		end
		local weakest = {}
		for _, r in ipairs(out) do
			if r.no_free_affix and weakest[r.type] == nil then
				local best, bestAny
				for _, aff in ipairs(present) do
					if aff.kind == r.type then
						local okW, o = pcall(calc2, newItem(without(aff)))
						if okW then
							aff.loss = b0 - (o[ctx.objective] or 0)
							aff.loss2 = second and (b2 - (o[second] or 0)) or nil
							aff.impact = 0
							for _, ch in pairs(deltas(base2, o) or {}) do aff.impact = aff.impact + math.abs(ch.pct or 0) end
							aff.breaks = breaks(o)
							if #aff.breaks == 0 and (not best or lessLoss(aff, best)) then best = aff end
							if not bestAny or lessLoss(aff, bestAny) then bestAny = aff end
						end
					end
				end
				weakest[r.type] = best or bestAny or false
			end
		end
		for _, r in ipairs(out) do
			local w = r.no_free_affix and weakest[r.type]
			if w then
				local g
				for _, t in ipairs(tiers) do if t.id == r.id then g = t; break end end
				local okR, o = pcall(function() return calc2(withExtraLines(without(w), modLines(g.mod, roll), g.mod.modTags)) end)
				if okR then
					local gain = (o[ctx.objective] or 0) - b0
					r.instead_of_weakest = { drops = w.text,
						objective_change_if_dropped_pct = b0 ~= 0 and num(-w.loss / math.abs(b0) * 100) or nil,
						[second and (second .. "_change_if_dropped_pct") or "_"] = second and b2 ~= 0 and num(-w.loss2 / math.abs(b2) * 100) or nil,
						gain = num(gain), gain_pct = b0 ~= 0 and ctx.objective ~= "ManaNetPerSecond" and num(gain / math.abs(b0) * 100) or nil,
						[second .. "_change_pct"] = b2 ~= 0 and num(((o[second] or 0) - b2) / math.abs(b2) * 100) or nil,
						breaks = #w.breaks > 0 and w.breaks or nil, changes = deltas(base2, o), crit_only = Crit.row(ctx, o, base, ctx.objective) }
				end
			end
		end
		local pool = dec and dec.used or used
		local tooMany = (pool.Prefix > 3 or pool.Suffix > 3) and string.format(
			"The item has %d prefixes and %d suffixes from this base's affix pool, more than a rare can have: one line probably comes from elsewhere (an essence, a desecrated mod, an edit in PoB). Ask the player which.", pool.Prefix, pool.Suffix) or nil
		return {
			base_breaks = emptyBreaks, crit_only_warning = Crit.shown(ctx, out),
			slot = a.slot, base = baseName, tested_on = onEmpty and "empty base (implicit at an average roll, no quality or runes)" or ("current item: " .. tostring(cur.title or cur.name)),
			item_level = ilvl, roll = roll, objective = ctx.objective, base_value = num(b0), mod_groups = #tiers, evaluated = evaluated, results = out,
			-- PoB raises the affixes that carry the catalyst's tag by its quality: the gains include it, the texts do not
			catalyst = (not onEmpty and (cur.catalystQuality or 0) > 0 and startRaw:match("Quality %(([%a%s]+) Modifiers%)")) and string.format(
				"This item has %d%% quality on %s modifiers (a catalyst): affixes with that tag are %d%% stronger than their text shows, and the gains include it.",
				cur.catalystQuality, startRaw:match("Quality %(([%a%s]+) Modifiers%)"), cur.catalystQuality) or nil,
			current_affixes = not onEmpty and { prefixes = used.Prefix, suffixes = used.Suffix, unrecognised = #unknown > 0 and unknown or nil,
				affixes = (function() local t = {} for _, x in ipairs(present) do t[#t + 1] = x.kind .. " " .. x.id .. ": " .. x.text .. (x.merged and " (part of a shared line)" or "") .. ((x.loose or x.outside) and " (value outside this base's tiers: corrupted, older or edited item)" or "") end return #t > 0 and t or nil end)() } or nil,
			too_many_affixes = tooMany,
			corrupted = (not onEmpty and cur and cur.corrupted) and "The current item is corrupted: its affixes cannot be changed by crafting. These gains are for a new item of this base with the same affixes." or nil,
			unique = (not onEmpty and cur and cur.rarity == "UNIQUE") and "The current item is a unique: no affix can be added to it in the game. These gains are for a rare of the same base with the unique's modifiers, which does not exist: use on = \"empty\" to rank affixes for a rare of this base." or nil,
			note = (evaluated < #tiers and "Time budget reached. " or "") ..
				"Each line is the best tier of one mod group, added on its own; when the item already has a mod of that group, the new tier replaces it ('replaces'). " ..
				"A rare has at most 3 prefixes and 3 suffixes, one mod per group: no_free_affix means it needs another affix of that type removed first: instead_of_weakest is the result once the affix of that type worth least for the objective is replaced by it ('drops'; between equal ones, the one that costs least damage), chosen among the affixes whose removal keeps the constraints ('breaks' lists them when every one breaks some). Its *_change_if_dropped_pct say what dropping that affix alone does (negative: a loss); its gain_pct, *_change_pct and 'changes' are the whole swap (resistances, mana, damage): quote those for a full item, not the row's own numbers, which add the affix to a free slot. current_affixes.affixes is how the item's lines split into affixes, found from their values: the game shows one line per stat, so two affixes can share a line (a pure Energy Shield prefix and a hybrid), and dropping one keeps the other's part. current_affixes.unrecognised lists lines not in this base's affix pool (a newer, desecrated, essence or invented line): each still takes a slot, counted as the side the 3/3 limit leaves (else suffix for resistances, attributes, speed and critical lines). Movement speed, which PoB does not value, is dropped last. " ..
				"Gains are for this objective; 'changes' shows every key stat it moves (resistances, life…). Build the item with pob_craft_item. " ..
				"For a trade search's minimums, show_tiers lists every tier of each mod group with its id and range (all_tiers): craft lower tiers by id with pob_craft_item, or roll 0, and check how much of the gain is left.",
		}
	end)
end

do
-- What one orb does to an item: every modifier it can add (or, for a Chaos Orb, remove and add), and what each result
-- is worth to the build, computed in PoB. PoB's data says if a modifier can roll on a base (its weight is 1 or 0), not
-- how often: the results are counted, no chance is given.
local ORB_RARITY = { exalted = "RARE", chaos = "RARE", regal = "MAGIC", augment = "MAGIC", transmute = "NORMAL" }
local function withRarity(raw, rarity, baseName)
	local lines = {}
	for l in (raw .. "\n"):gmatch("([^\n]*)\n") do lines[#lines + 1] = l end
	-- Header: rarity, then one name line (normal, magic) or two (rare, unique)
	local old = lines[1]:match("^Rarity: (%u+)")
	local skip = (old == "RARE" or old == "UNIQUE") and 3 or 2
	local out = { "Rarity: " .. rarity }
	if rarity == "RARE" then out[#out + 1] = "Orb Result" end
	out[#out + 1] = baseName
	for i = skip + 1, #lines do out[#out + 1] = lines[i] end
	return table.concat(out, "\n")
end
function M.orb_value(a)
	needBuild()
	local slot = slotOrError(a.slot)
	a.slot = slot.slotName
	local cur = a.item and newItem(a.item) or (slot.selItemId and build.itemsTab.items[slot.selItemId])
	if not cur or not cur.base then error("No item in " .. a.slot .. ": paste the item text in 'item'", 0) end
	local orb = a.orb
	local need = ORB_RARITY[orb]
	if not need then error("orb must be exalted, chaos, regal, augment or transmute", 0) end
	if cur.corrupted then error("The item is corrupted: no orb can change it", 0) end
	if cur.rarity ~= need then error(string.format("A %s orb needs a %s item; this one is %s", orb, need:lower(), tostring(cur.rarity):lower()), 0) end
	local blank = baseItem(cur.baseName)
	local ilvl = a.item_level or ((cur.itemLevel or 0) > 1 and cur.itemLevel) or 82
	local minLevel = a.min_mod_level or 0
	local after = ({ regal = "RARE", transmute = "MAGIC" })[orb] or cur.rarity
	local limit = after == "RARE" and (cur.type == "Jewel" and 2 or 3) or 1
	local raw0 = cur:BuildRaw()
	local dec = cur.rarity == "NORMAL" and { used = { Prefix = 0, Suffix = 0 }, unknown = {}, affixes = {} } or decomposeItem(cur, blank)
	local rawAfter = after ~= cur.rarity and withRarity(raw0, after, cur.baseName) or raw0
	local slotsUsed, unknownAffs = withUnknown(dec, limit)
	if orb == "augment" and slotsUsed.Prefix + slotsUsed.Suffix ~= 1 then error("An Orb of Augmentation needs a magic item with one modifier; this one has " .. (slotsUsed.Prefix + slotsUsed.Suffix), 0) end
	-- Fractured lines cannot be removed
	local fracturedSig = {}
	for _, e in ipairs(cur.explicitModLines or {}) do if e.fractured then fracturedSig[modSig(e.line)] = true end end
	local function addable(used, keys)
		local groups, order = {}, {}
		for id, mod in pairs(blank.affixes or {}) do
			if (mod.type == "Prefix" or mod.type == "Suffix") and (not a.only_add or mod.type:lower() == a.only_add) and used[mod.type] < limit
				and (mod.level or 0) <= ilvl and (mod.level or 0) >= minLevel and not keys[mod.type .. ":" .. tostring(mod.group)] then
				if blank:GetModSpawnWeight(mod) > 0 then
					local k = mod.type .. ":" .. tostring(mod.group)
					local g = groups[k]
					if not g then g = { key = k, type = mod.type, tiers = {} }; groups[k] = g; order[#order + 1] = g end
					g.tiers[#g.tiers + 1] = { id = id, mod = mod }
				end
			end
		end
		for _, g in ipairs(order) do table.sort(g.tiers, function(x, y) return (x.mod.level or 0) > (y.mod.level or 0) end) end
		table.sort(order, function(x, y) return x.key < y.key end)
		return order
	end
	local roll = a.roll or 0.5
	return withTemp(gearConfig(a), nil, function()
		local ctx = gearContext(a)
		-- An item text or an item (withExtraLines makes items)
		local function calc(it) return withEquips({ { item = type(it) == "table" and it or newItem(it), slot = a.slot } }, function() return ctx.calcFunc({}, ctx.useFull) end) end
		local baseOut = calc(raw0)
		local b0 = baseOut[ctx.objective] or 0
		local startBad = {}
		for _, v in ipairs(violations(baseOut, ctx.c)) do startBad[v.stat] = v.value or 0 end
		local function breaks(out)
			for _, v in ipairs(violations(out, ctx.c)) do
				if not startBad[v.stat] or (v.value or 0) < startBad[v.stat] - 1e-6 then return v.text end
			end
		end
		local function pct(out) return b0 ~= 0 and ((out[ctx.objective] or 0) - b0) / math.abs(b0) * 100 or 0 end
		-- EHP too: an orb on defensive gear is judged on it, whatever the objective
		local e0 = baseOut.TotalEHP or 0
		local function ehp(out) return e0 ~= 0 and ((out.TotalEHP or 0) - e0) / math.abs(e0) * 100 or 0 end
		local t0, budget = os.clock(), a.time_budget_s or 90
		local useful = a.useful_pct or 1
		local unmeasured, evaluated = 0, 0
		-- Every tier of every group that can be added to raw; the top and bottom tiers are computed, the tiers between
		-- are placed by their value (most stats count in proportion to their number)
		local function adds(raw, used, keys)
			local rows = {}
			for _, g in ipairs(addable(used, keys)) do
				if os.clock() - t0 > budget then unmeasured = unmeasured + #g.tiers
				else
					local top, bot = g.tiers[1], g.tiers[#g.tiers]
					local function eval(t)
						local lines = modLines(t.mod, roll)
						local ok, out = pcall(calc, withExtraLines(raw, lines, t.mod.modTags))
						evaluated = evaluated + 1
						if not ok then return nil end
						return { gain = pct(out), ehp = ehp(out), breaks = breaks(out), crit = Crit.row(ctx, out, baseOut, ctx.objective), text = table.concat(lines, " / "), mag = (lineNums(lines[1] or "")[1] or 0), out = out }
					end
					local et = eval(top)
					local eb = #g.tiers > 1 and eval(bot) or et
					if not et or not eb then unmeasured = unmeasured + #g.tiers
					else
						local usefulN, lossN, breakN = 0, 0, 0
						for _, t in ipairs(g.tiers) do
							local m = lineNums(modLines(t.mod, roll)[1] or "")[1] or 0
							local f = (et.mag ~= eb.mag) and (m - eb.mag) / (et.mag - eb.mag) or 1
							local gain = eb.gain + (et.gain - eb.gain) * f
							local eg = eb.ehp + (et.ehp - eb.ehp) * f
							if gain >= useful or eg >= useful then usefulN = usefulN + 1 end
							if gain < -0.01 or eg < -0.01 then lossN = lossN + 1 end
							if (t == top and et.breaks) or (t == bot and eb.breaks) or (t ~= top and t ~= bot and et.breaks and eb.breaks) then breakN = breakN + 1 end
						end
						rows[#rows + 1] = { key = g.key, type = g.type, best_tier = et.text, tiers = #g.tiers, best_ehp = et.ehp, worst_ehp = eb.ehp,
							best_gain = et.gain, worst_gain = eb.gain, usefulN = usefulN, lossN = lossN, breakN = breakN, breaks = et.breaks or eb.breaks, changes = deltas(baseOut, et.out), crit_only = et.crit }
					end
				end
			end
			return rows
		end
		local all, removals = {}, nil
		local function keysOf(affs, without)
			local k = {}
			for _, x in ipairs(affs) do if x ~= without then k[x.key] = true end end
			return k
		end
		if orb == "chaos" then
			local cands = {}
			local removable = {}
			for _, x in ipairs(dec.affixes) do removable[#removable + 1] = x end
			for _, x in ipairs(unknownAffs) do removable[#removable + 1] = x end
			for _, x in ipairs(removable) do
				local fr = false
				for sg in pairs(x.parts or {}) do if fracturedSig[sg] then fr = true end end
				if not fr and (not a.only_remove or a.only_remove == "lowest" or x.kind:lower() == a.only_remove) then cands[#cands + 1] = x end
			end
			if a.only_remove == "lowest" then
				local low
				for _, x in ipairs(cands) do local m = blank.affixes[x.id]; x.lvl = m and m.level or 0; if not low or x.lvl < low then low = x.lvl end end
				local keep = {}
				for _, x in ipairs(cands) do if x.lvl == low then keep[#keep + 1] = x end end
				cands = keep
			end
			if #cands == 0 then error("No modifier on this item can be removed (fractured, or none of the type asked)", 0) end
			removals = {}
			for _, x in ipairs(cands) do
				local used = { Prefix = slotsUsed.Prefix, Suffix = slotsUsed.Suffix }
				used[x.kind] = used[x.kind] - 1
				local rawR = withoutAffix(raw0, dec, x)
				local okR, outR = pcall(calc, rawR)
				local n, good = 0, 0
				for _, r in ipairs(adds(rawR, used, keysOf(dec.affixes, x))) do n, good = n + r.tiers, good + r.usefulN; all[#all + 1] = r; r.removes = x.text end
				removals[#removals + 1] = { removes = x.text, removal_alone_pct = okR and num(pct(outR)) or nil,
					removal_alone_ehp_pct = okR and num(ehp(outR)) or nil, removal_breaks = okR and breaks(outR) or nil, results = n, useful_results = good }
			end
			table.sort(removals, function(x, y) return (x.removal_alone_pct or 0) > (y.removal_alone_pct or 0) end)
		else
			local why = #unknownAffs > 0 and (" (counting " .. #unknownAffs .. " line" .. (#unknownAffs > 1 and "s" or "") .. " outside this base's pool: " .. table.concat(dec.unknown, "; ") .. ")") or ""
			if slotsUsed.Prefix >= limit and slotsUsed.Suffix >= limit then error("The item has no free prefix or suffix" .. why .. ": an orb cannot add a modifier (a Chaos Orb swaps one)", 0) end
			if a.only_add and slotsUsed[a.only_add == "prefix" and "Prefix" or "Suffix"] >= limit then error("The item has no free " .. a.only_add .. why, 0) end
			all = adds(rawAfter, slotsUsed, keysOf(dec.affixes))
		end
		local nAll, nUseful, nLoss, nBreak = 0, 0, 0, 0
		for _, r in ipairs(all) do nAll, nUseful, nLoss, nBreak = nAll + r.tiers, nUseful + r.usefulN, nLoss + r.lossN, nBreak + r.breakN end
		if #all == 0 then
			local nAff = 0
			for _ in pairs(blank.affixes or {}) do nAff = nAff + 1 end
			error(string.format("No modifier PoB knows can be added to this item at item level %d%s (it has %d prefixes and %d suffixes of %d; %d modifiers in this base's pool)",
				ilvl, minLevel > 0 and (" and modifier level " .. minLevel .. "+") or "", slotsUsed.Prefix, slotsUsed.Suffix, limit, nAff), 0)
		end
		-- Outcomes: by group (and removal, for a Chaos Orb), the best first
		local function row(r)
			return { mod = r.best_tier, type = r.type, tiers = r.tiers, removes = r.removes, best_tier_gain_pct = num(r.best_gain), lowest_tier_gain_pct = r.tiers > 1 and num(r.worst_gain) or nil,
				best_tier_ehp_pct = num(r.best_ehp), lowest_tier_ehp_pct = r.tiers > 1 and num(r.worst_ehp) or nil,
				breaks = r.breaks, changes = r.changes, crit_only = r.crit_only }
		end
		-- The objective first, then EHP (a defensive result under a damage objective)
		table.sort(all, function(x, y)
			if math.abs(x.best_gain - y.best_gain) > 1e-9 then return x.best_gain > y.best_gain end
			if math.abs(x.best_ehp - y.best_ehp) > 1e-9 then return x.best_ehp > y.best_ehp end
			return x.key < y.key
		end)
		local best = {}
		for i = 1, math.min(a.limit or 10, #all) do best[i] = row(all[i]) end
		return {
			slot = a.slot, item = tostring(cur.title or cur.name), orb = orb, rarity_after = after, item_level = ilvl, min_mod_level = minLevel > 0 and minLevel or nil,
			only_add = a.only_add, only_remove = a.only_remove, objective = ctx.objective, roll = roll,
			results = { possible = nAll, useful = nUseful, losing = nLoss, breaking_a_constraint = nBreak }, useful_pct = useful,
			best_outcomes = best, removals = removals, crit_only_warning = Crit.warning(ctx.critWhy),
			unmeasured_results = unmeasured > 0 and unmeasured or nil, results_computed = evaluated,
			unrecognised_lines = #(dec.unknown or {}) > 0 and dec.unknown or nil,
			note = "What can come out, not how often: PoB's data says which modifiers roll on this base, not their chances, and in the game the high tiers are the rare ones. Never turn 'results' into a chance. One result is one tier of one modifier; a modifier group already on the item cannot roll again" ..
				(minLevel > 0 and "; tiers below min_mod_level are left out" or "") .. ". Gains are for the objective, at the roll given (default average): the best and lowest tiers of each group are computed in PoB, the tiers between are placed by their value. " ..
				"useful: worth at least useful_pct in the objective or in EHP (*_ehp_pct). losing: worse than the item as it is (a Chaos Orb removes a modifier first: removals says what each one costs). Judge the orb on the lowest tiers and on what it can lose, not on the best outcome. " ..
				"Not modelled: essences, omens other than prefix/suffix only (only_add, only_remove), desecrated and fractured crafting. unrecognised_lines may take affix slots the counts here do not see. No prices.",
		}
	end)
end
end

-- A rare item from a base and affixes PoB knows can roll on it, as text for the other tools.
local function normText(s) return (tostring(s):lower():gsub("%b()", "#"):gsub("[%d%.]+", "#"):gsub("[+%-]#", "#"):gsub("%s+", " ")) end
function M.craft_item(a)
	needBuild()
	local title = a.name or "Crafted Item"
	local blank = baseItem(a.base, title)
	local ilvl, roll = a.item_level or 82, a.roll or 0.5
	local tiers = affixTiers(blank, ilvl)
	local chosen, used, count = {}, {}, { Prefix = 0, Suffix = 0 }
	for _, want in ipairs(a.mods or {}) do
		local w, matches, exact = normText(want), {}, {}
		-- Any tier by its id (a lower tier gives the minimum of a trade search)
		local byId = blank.affixes and blank.affixes[want]
		if byId and (byId.type == "Prefix" or byId.type == "Suffix") then
			if (byId.level or 0) > ilvl then error(string.format("Affix %s needs item level %d (item_level is %d)", want, byId.level, ilvl), 0) end
			if blank:GetModSpawnWeight(byId) <= 0 then error("Affix " .. want .. " cannot roll on " .. a.base, 0) end
			matches = { { id = want, mod = byId } }; exact = matches
		end
		-- "Evasion Rating / maximum Energy Shield" finds the hybrid: every part separated by / must be in the affix
		local parts = {}
		for part in w:gmatch("[^/]+") do
			local p = part:gsub("^%s+", ""):gsub("%s+$", "")
			if p ~= "" then parts[#parts + 1] = p end
		end
		local function hasAll(text)
			for _, p in ipairs(parts) do if not text:find(p, 1, true) then return false end end
			return #parts > 0
		end
		for _, g in ipairs(#matches == 0 and tiers or {}) do
			local text = normText(table.concat(g.mod, " / "))
			if g.id:lower() == tostring(want):lower() then matches = { g }; exact = { g }; break end
			if text:find(w, 1, true) or (#parts > 1 and hasAll(text)) then
				matches[#matches + 1] = g
				if text == w then exact[#exact + 1] = g end
			end
		end
		if #exact == 1 then matches = exact end
		-- "A / B" asks for a two-line affix: prefer the one with exactly that many lines
		if #matches > 1 and #parts > 1 then
			local same = {}
			for _, g in ipairs(matches) do if #g.mod == #parts then same[#same + 1] = g end end
			if #same == 1 then matches = same end
		end
		-- "maximum Life" is the player's life, not "Minions have … maximum Life", unless the request names minions;
		-- "increased Energy Shield" is the plain one, not a hybrid with another line
		if #matches > 1 then
			local plain = {}
			local minion = w:find("minion", 1, true)
			for _, g in ipairs(matches) do
				local text = normText(table.concat(g.mod, " / "))
				if (minion or not text:find("minion", 1, true)) and (#parts > 1 or #g.mod == 1) then plain[#plain + 1] = g end
			end
			if #plain >= 1 then matches = plain end
		end
		-- "maximum Life" is the flat one unless the request says "increased"; "increased Energy Shield" is not its recharge rate:
		-- the affix whose text stops where the request does
		if #matches > 1 and #parts <= 1 then
			for _, keep in ipairs({ function(t) return t:sub(-#w) == w end, function(t) return w:find("increased", 1, true) or not t:find("increased", 1, true) end }) do
				local few = {}
				for _, g in ipairs(matches) do if keep(normText(table.concat(g.mod, " / "))) then few[#few + 1] = g end end
				if #few >= 1 then matches = few end
			end
		end
		-- "Adds Cold Damage": the words in this order, with numbers or small words between them
		if #matches == 0 then
			local words = {}
			for word in w:gmatch("%a+") do words[#words + 1] = word end
			for _, g in ipairs(#words >= 2 and tiers or {}) do
				local text, at = normText(table.concat(g.mod, " / ")), 1
				for _, word in ipairs(words) do
					local _, e = text:find("%f[%a]" .. word .. "%f[%A]", at)
					at = e and e + 1 or nil
					if not at then break end
				end
				if at and #g.mod == 1 and (w:find("minion", 1, true) or not text:find("minion", 1, true)) then matches[#matches + 1] = g end
			end
		end
		if #matches == 0 then
			-- Suggest affixes that share a word with the request
			local close, words = {}, {}
			for word in w:gmatch("%a%a%a+") do words[#words + 1] = word end
			for _, g in ipairs(tiers) do
				local text = normText(table.concat(g.mod, " / "))
				for _, word in ipairs(words) do
					if text:find(word, 1, true) then close[#close + 1] = g.id .. ": " .. table.concat(g.mod, " / "); break end
				end
				if #close >= 6 then break end
			end
			error("No affix matching '" .. tostring(want) .. "' can roll on " .. a.base .. " at item level " .. ilvl ..
				(#close > 0 and (". Close ones: " .. table.concat(close, " | ")) or " (see pob_rank_mods for what can)"), 0)
		end
		if #matches > 1 then
			local opts = {}
			for i = 1, math.min(8, #matches) do opts[i] = matches[i].id .. ": " .. table.concat(matches[i].mod, " / ") end
			error("'" .. tostring(want) .. "' matches several affixes; use one of these ids or texts: " .. table.concat(opts, " | "), 0)
		end
		local g = matches[1]
		if used[g.mod.group] then error("Two affixes from the same group (" .. tostring(g.mod.group) .. "): an item can only have one", 0) end
		used[g.mod.group] = true
		count[g.mod.type] = count[g.mod.type] + 1
		chosen[#chosen + 1] = g
	end
	if count.Prefix > 3 or count.Suffix > 3 then error(string.format("A rare has at most 3 prefixes and 3 suffixes (got %d and %d)", count.Prefix, count.Suffix), 0) end
	local lines = { "Rarity: RARE", title, a.base, "Item Level: " .. ilvl }
	local implicits = {}
	for line in tostring(blank.base.implicit or ""):gmatch("[^\n]+") do implicits[#implicits + 1] = itemLib.applyRange(line, roll) end
	lines[#lines + 1] = "Implicits: " .. #implicits
	for _, l in ipairs(implicits) do lines[#lines + 1] = l end
	local prefixes, suffixes = {}, {}
	for _, g in ipairs(chosen) do
		local text = modLines(g.mod, roll)
		for _, l in ipairs(text) do lines[#lines + 1] = l end
		local list = g.mod.type == "Prefix" and prefixes or suffixes
		list[#list + 1] = { id = g.id, text = table.concat(text, " / "), tier_level = g.mod.level }
	end
	local text = table.concat(lines, "\n")
	local check = newItem(text)
	if not check.base then error("PoB could not read the crafted item", 0) end
	-- A search for a copy at least this good on every affix, for the player to open (nothing here contacts the site)
	local byId, want = {}, {}
	for _, g in ipairs(chosen) do
		local parts = {}
		for _, l in ipairs(modLines(g.mod, roll)) do parts[modSig(l)] = lineNums(l) end
		for _, p in ipairs(tradeParts(g.mod, { parts = parts })) do
			if not byId[p.id] then byId[p.id] = { id = p.id, value = { min = 0 } }; want[#want + 1] = byId[p.id] end
			byId[p.id].value.min = byId[p.id].value.min + p.value
		end
	end
	-- A pseudo total also counts the base's implicit (a Sapphire Ring's cold resistance)
	for _, l in ipairs(implicits) do
		local ps, v = Trade.PSEUDO[modSig(l)], lineNums(l)[1]
		local id = ps and ("pseudo.pseudo_" .. (ps:find("^increased") and "" or "total_") .. ps)
		if id and byId[id] and v then byId[id].value.min = byId[id].value.min + v end
	end
	for _, f in ipairs(want) do f.value.min = math.floor(f.value.min * 10 + 1e-6) / 10 end
	local filters, implicit = Trade.baseFilters(blank)
	local search = #want > 0 and { status = { option = "securable" }, stats = { { type = "and", filters = want } }, filters = filters } or nil
	for _, f in ipairs(search and implicit or {}) do want[#want + 1] = f end
	local critWhy = Crit.hasLine(lines) and Crit.forBuild() or nil
	return {
		item_text = text, prefixes = prefixes, suffixes = suffixes, roll = roll, item_level = ilvl, trade_search = search,
		crit_only_warning = Crit.warning(critWhy, "On the loaded build this affix is worth about that part of what PoB shows for it."),
		note = "Best tier available at this item level (or the tier whose id was given), rolled at 'roll' (0 = lowest, 1 = highest). tier_level is the item level the tier needs. Use item_text with pob_compare_gear, pob_what_if or pob_apply. " ..
			"trade_search: a link for the player to open: the same category (and the base's implicit when it has one) with each affix at least this roll (life, attributes and resistances as totals from any affix); give it as a link, never fetch it. An item text is taken exactly as written, with 20% quality (PoB's default): unlike a paste in PoB, it does not take the anoint or runes of the item it replaces (add '{enchant}Allocates …' or 'Rune: …' lines to keep them).",
	}
end


-- Where a jewel is worth most: every jewel socket of the tree, with the jewel computed in it (a radius jewel changes
-- with the nodes around it) and the points a socket that is not allocated costs. Changes nothing.
function M.jewel_sockets(a)
	needBuild()
	local it, spec = build.itemsTab, build.spec
	local jewel, from
	if a.socket then
		from = tonumber(a.socket)
		local sock = it.sockets[from]
		local id = sock and sock.selItemId
		if not id or id == 0 or not it.items[id] then error("Socket " .. tostring(a.socket) .. " holds no jewel (pob_get_items lists the jewels and their sockets)", 0) end
		jewel = it.items[id]
	elseif a.item_text then
		jewel = parseItem(a.item_text)
	else
		error("Give item_text (a jewel) or socket (the node id of the socket that holds the jewel to move)", 0)
	end
	if jewel.type ~= "Jewel" then error("This item is not a jewel", 0) end
	local maxPath, limit = a.max_path or 6, a.limit or 8
	local rIdx = jewel.jewelRadiusIndex
	local radius = rIdx and data.jewelRadius and data.jewelRadius[rIdx]
	return withTemp(gearConfig(a), nil, function()
		local ctx = gearContext(a)
		local baseEHP = (ctx.useFull and ctx.baseFull or ctx.base).TotalEHP or 0
		local t0, budget = os.clock(), a.time_budget_s or 60
		local fromSlot = from and it.sockets[from]
		local rows, evaluated = {}, 0
		for id, node in pairs(spec.nodes) do
			if os.clock() - t0 > budget then break end
			local sock = (node.type == "Socket" or node.containJewelSocket) and it.sockets[id]
			local cost = node.alloc and 0 or (node.path and #node.path or math.huge)
			if sock and cost <= maxPath and pcall(itemSlot, jewel, "Jewel " .. id) then
				local holds = sock.selItemId and sock.selItemId ~= 0 and id ~= from and it.items[sock.selItemId]
				local o = {}
				if not node.alloc then
					o.addNodes = {}
					for _, p in ipairs(node.path) do o.addNodes[p] = true end
				end
				local info = {}
				local okE, out = pcall(withEquips, { { slot = "Jewel " .. id, item = jewel } }, function()
					local keep = fromSlot and fromSlot.selItemId
					if fromSlot and from ~= id then fromSlot.selItemId = 0 end
					local okC, r = pcall(ctx.calcFunc, o, ctx.useFull)
					if fromSlot then fromSlot.selItemId = keep end
					if not okC then error(r, 0) end
					return r
				end, info)
				evaluated = evaluated + 1
				if okE then
					local res = ctx.result(out, ctx.useFull)
					local row = { socket = id, allocated = node.alloc or nil, points = cost > 0 and cost or nil, current = id == from or nil,
						replaces = holds and tostring(holds.name) or nil,
						objective_gain_pct = res.objective_gain_pct, ehp_gain_pct = baseEHP ~= 0 and num(((out.TotalEHP or 0) - baseEHP) / baseEHP * 100) or nil,
						ok = res.ok, violations = res.violations, crit_only = res.crit_only }
					-- Where it is: the notables around it, the allocated ones first
					local around = (node.nodesInRadius or (spec.tree.nodes[id] or {}).nodesInRadius or {})[rIdx or 2] or {}
					local names, nAlloc = {}, 0
					for nid, tn in pairs(around) do
						local n = spec.nodes[nid] or tn -- the tree's copy has no allocation state
						if n.alloc then nAlloc = nAlloc + 1 end
						if n.type == "Notable" or n.type == "Keystone" then names[#names + 1] = { n.dn, n.alloc and 1 or 0 } end
					end
					table.sort(names, function(x, y) if x[2] ~= y[2] then return x[2] > y[2] end return x[1] < y[1] end)
					row.near = {}
					for i = 1, math.min(3, #names) do row.near[i] = names[i][1] end
					if rIdx then row.allocated_in_radius = nAlloc end
					row.sort = cost > 0 and (res.objective_gain_pct or 0) / cost or (res.objective_gain_pct or 0)
					rows[#rows + 1] = row
				end
			end
		end
		table.sort(rows, function(x, y) if x.ok ~= y.ok then return x.ok end return x.sort > y.sort end)
		local inTree, outTree = {}, {}
		for _, r in ipairs(rows) do
			local list = r.allocated and inTree or outTree
			if #list < limit or r.current then list[#list + 1] = r end
			r.sort = nil
		end
		return {
			jewel = tostring(jewel.name), radius = radius and radius.label or nil, objective = ctx.objective, from_socket = from, evaluated = evaluated,
			allocated_sockets = inTree, other_sockets = #outTree > 0 and outTree or nil, crit_only_warning = Crit.warning(ctx.critWhy),
			note = "Nothing was changed in the build. Each row is the jewel in that socket, computed in PoB under this call's config" .. (from and ", taken out of socket " .. from .. " (gains are against the build as it is)" or "") .. ". " ..
				(radius and "A radius jewel gives what the nodes in its radius allow: allocated_in_radius counts them. " or "This jewel has no radius: every allocated socket gives the same, only the points differ. ") ..
				"other_sockets are not allocated: points is the path they cost (sorted by gain per point). replaces: the jewel there now, lost in that row. near: notables around the socket, to find it in PoB. " ..
				"pob_what_if with allocate [socket] and equip {slot: \"Jewel <socket>\"} checks a row; pob_compare_gear with that slot compares jewels for one socket."
		}
	end)
end

-- Build statistics the player copied from poe.ninja (names and percentages, parsed by the server): each name is
-- matched to PoB's data and to the loaded build, and the popular elements the build lacks are measured in PoB.
-- Popularity is not a reason: the ranking is on what PoB measures for this build. Changes nothing.
local function weaponWord(t) return tostring(t or ""):lower():gsub("^one handed ", ""):gsub("^two handed ", "") end
function M.meta(a)
	needBuild()
	local it, spec, list = build.itemsTab, build.spec, build.skillsTab.socketGroupList
	local minPct, nMeasure = a.min_pct or 30, a.measure or 6
	-- What the build has
	local equipped, gems, weapons = {}, {}, {}
	for _, e in ipairs(equippedItems()) do
		if e.active then
			equipped[tostring(e.item.title or e.item.name):lower()] = e.slot
			-- The weapons of the set in use
			if Sets.ofSlot(e.slot) == Sets.active() then weapons[#weapons + 1] = e.item.type end
		end
	end
	for _, g in ipairs(list) do for _, gem in ipairs(g.gemList or {}) do gems[gemName(gem):lower()] = true end end
	local amuletSlot = it.slots.Amulet
	local amulet = amuletSlot and amuletSlot.selItemId and it.items[amuletSlot.selItemId]
	local anointed = {}
	for _, l in ipairs(amulet and amulet.enchantModLines or {}) do local n = tostring(l.line):match("^Allocates (.+)$"); if n then anointed[n:lower()] = true end end
	-- PoB's data by name
	local uniques, nodes = {}, {}
	for _, u in ipairs(uniqueList()) do uniques[u.name:lower()] = u end
	for _, node in pairs(spec.nodes) do
		local k = tostring(node.dn or ""):lower()
		if k ~= "" and (not nodes[k] or node.type == "Keystone" or (node.type == "Notable" and nodes[k].type ~= "Keystone")) then nodes[k] = node end
	end
	local main = list[build.mainSocketGroup]
	local mainName = main and groupName(main, build.mainSocketGroup) or ""
	-- A gem as a build gives it (the game's gem id, or its skill id): the gem this PoB knows it as
	local byGameId, bySkillId
	local function gemOf(e)
		if not byGameId then
			byGameId, bySkillId = {}, {}
			for _, g in pairs(data.gems or {}) do if g.gameId then byGameId[g.gameId] = g end; if g.grantedEffectId then bySkillId[g.grantedEffectId] = g end end
		end
		return e.gem_id and (data.gems[e.gem_id] or byGameId[e.gem_id]) or e.skill_id and bySkillId[e.skill_id] or nil
	end
	-- Builds given whole: the supports they link to this build's main skill, and how many of them use it
	local linked, linkedIn
	if a.skill_groups then
		linked, linkedIn = {}, 0
		for _, groups in ipairs(a.skill_groups) do
			local seen, uses = {}, false
			for _, gemsOf in ipairs(groups) do
				local has, sups = false, {}
				for _, e in ipairs(gemsOf) do
					local gd = gemOf(e)
					if gd and gd.grantedEffect and gd.grantedEffect.support then sups[gd.name] = true elseif (gd and gd.name or e.name):lower() == mainName:lower() then has = true end
				end
				if has then uses = true; for n in pairs(sups) do seen[n] = true end end
			end
			if uses then linkedIn = linkedIn + 1 end
			for n in pairs(seen) do linked[n] = (linked[n] or 0) + 1 end
		end
	end
	local mainGems = {}
	for _, g in ipairs(list) do if groupName(g, 0):lower() == mainName:lower() then for _, gem in ipairs(g.gemList or {}) do mainGems[gemName(gem):lower()] = true end end end
	-- A group of builds: passives come as node ids counted across the group; keystones and ascendancy notables are named here
	local entries = a.entries or {}
	if a.node_counts and a.population then
		local copy = {}
		for i, e in ipairs(entries) do copy[i] = e end
		entries = copy
		for id, c in pairs(a.node_counts) do
			local node = spec.nodes[tonumber(id)]
			if node and node.dn and (node.type == "Keystone" or (node.ascendancyName and node.type == "Notable")) then
				entries[#entries + 1] = { section = node.ascendancyName and "ascendancy" or "keystones", name = node.dn, pct = math.floor(c / a.population * 1000 + 0.5) / 10 }
			elseif node and node.dn and node.type == "Notable" and not node.alloc and c >= 2 and c >= a.population / 2 then
				entries[#entries + 1] = { section = "notables", name = node.dn, pct = math.floor(c / a.population * 1000 + 0.5) / 10 }
			end
		end
	end
	local rows, unknown, mainShare = {}, {}, nil
	for _, e in ipairs(entries) do
		local n = e.name:lower()
		local r = { section = e.section, name = e.name, pct = e.pct }
		local rare = n:match("^(rare) (.+)$") or n:match("^(magic) (.+)$") or n:match("^(normal) (.+)$")
		if e.section == "traits" then r.kind = "trait"
		elseif e.section == "weapons" then
			r.kind = "weapon"
			r.you_have = false
			-- "Wand / Sceptre": one of the weapon types, as a whole word ("Staff" is not "Quarterstaff")
			for _, w in ipairs(weapons) do for part in n:gmatch("[^/]+") do
				local word = part:gsub("^%s+", ""):gsub("%s+$", ""):gsub("s$", "")
				if weaponWord(w) == word then r.you_have = true end
			end end
		elseif e.section == "anoints" and nodes[n] then r.kind, r.node, r.you_have = "anoint", nodes[n], anointed[n] or nodes[n].alloc or false
		elseif (e.section == "keystones" or e.section == "ascendancy") and nodes[n] then
			r.kind, r.node, r.you_have = nodes[n].type == "Keystone" and "keystone" or "passive", nodes[n], nodes[n].alloc or false
			-- Another ascendancy's notable cannot be taken
			if nodes[n].ascendancyName and nodes[n].ascendancyName ~= spec.curAscendClassName then r.kind, r.you_have, r.note = "other ascendancy", nil, nodes[n].ascendancyName end
		elseif uniques[n] then r.kind, r.unique, r.you_have = "unique", uniques[n], equipped[n] ~= nil
		elseif rare then
			-- "Rare Helmet": the rarity of what the build wears in that slot
			r.kind = "rarity"
			local want, slotWord = n:match("^(%a+) (.+)$")
			for _, e in ipairs(equippedItems()) do
				if e.active and tostring(e.slot):lower():gsub(" %d$", "") == slotWord then
					r.you_have = r.you_have or tostring(e.item.rarity):lower() == want
					if r.you_have == nil then r.you_have = false end
				end
			end
		else
			-- A build gives the game's gem id (and skill id): its gem goes by the name this PoB uses for it
			local okG, gd = false, gemOf(e)
			if gd then okG, r.name = true, gd.name end
			if not gd then okG, gd = pcall(findGemData, e.name) end
			if okG and gd then
				r.kind, r.gem, r.you_have = gd.grantedEffect and gd.grantedEffect.support and "support" or "skill", gd, gems[gd.name:lower()] or false
				if e.section == "main_skills" and gd.name:lower() == mainName:lower() then mainShare = e.pct end
				-- Whole builds say which skill a support is linked to: only those on the main skill are tried on it
				if linked and r.kind == "support" then
					if linkedIn > 0 and linked[gd.name] then
						r.section, r.pct, r.you_have = "main_skill_supports", math.floor(linked[gd.name] / linkedIn * 1000 + 0.5) / 10, mainGems[gd.name:lower()] or false
					elseif not r.you_have then r.kind, r.you_have, r.note = "support", nil, "linked to another skill" end
				end
			elseif nodes[n] then r.kind, r.node, r.you_have = nodes[n].type == "Keystone" and "keystone" or "passive", nodes[n], nodes[n].alloc or false
			else unknown[#unknown + 1] = e.name; r = nil end
		end
		if r then rows[#rows + 1] = r end
	end
	return withTemp(gearConfig(a), nil, function()
		local ctx = gearContext(a)
		local full = ctx.useFull or ctx.fullBuild
		local todo = {}
		for _, r in ipairs(rows) do
			if r.you_have == false and r.pct >= minPct and (r.kind == "unique" or r.kind == "support" or r.kind == "keystone" or r.kind == "passive" or r.kind == "anoint") then todo[#todo + 1] = r end
		end
		table.sort(todo, function(x, y) return x.pct > y.pct end)
		local t0, budget = os.clock(), a.time_budget_s or 60
		-- The main group and its twins (same gems: often another part of the same skill); when it holds 5 supports, a
		-- new one takes the place of the support worth least, measured once
		local mgCache
		local function mainGroups()
			if mgCache then return mgCache end
			local function key(grp)
				local t = {}
				for _, gem in ipairs(grp.gemList or {}) do if gem.enabled ~= false then t[#t + 1] = gemName(gem) end end
				table.sort(t)
				return table.concat(t, "|")
			end
			local groups, k0 = { build.mainSocketGroup }, key(main)
			for i, g in ipairs(list) do if i ~= build.mainSocketGroup and g.enabled ~= false and key(g) == k0 then groups[#groups + 1] = i end end
			local sups = {}
			for _, gem in ipairs(main.gemList or {}) do
				local ge = gem.gemData and gem.gemData.grantedEffect
				if ge and ge.support and gem.enabled ~= false then sups[#sups + 1] = gemName(gem) end
			end
			local weakest
			if #sups >= 5 then
				local low
				for _, name in ipairs(sups) do
					local ch = {}
					for _, gi in ipairs(groups) do ch[#ch + 1] = { group = gi, remove = name } end
					local okW, v = pcall(withTemp, nil, ch, function() return ctx.calcFunc({}, full)[ctx.objective] or 0 end)
					if okW and (not low or v > low) then low, weakest = v, name end
				end
			end
			mgCache = { groups = groups, weakest = weakest }
			return mgCache
		end
		for i = 1, math.min(nMeasure, #todo) do
			if os.clock() - t0 > budget then break end
			local r = todo[i]
			local okM, res = pcall(function()
				if r.kind == "unique" then
					local item = newItem(r.unique.raw, "UNIQUE", true)
					local slot = item:GetPrimarySlot()
					if item.type == "Jewel" then r.note = "a jewel: pob_jewel_sockets finds its best socket"; return nil end
					r.slot = slot
					return ctx.evaluate({ { item = item, slot = slot } })
				elseif r.kind == "support" then
					if not main then return nil end
					r.into = mainName
					local mg = mainGroups()
					local change = {}
					for _, gi in ipairs(mg.groups) do change[#change + 1] = { group = gi, add = r.gem.name, remove = mg.weakest } end
					if #mg.groups > 1 then r.groups = mg.groups end
					if mg.weakest then r.replaces = mg.weakest end
					return withTemp(nil, change, function() return ctx.result(ctx.calcFunc({}, full), full) end)
				elseif r.kind == "anoint" then
					if not amulet or not anointable(amulet) then r.note = "no amulet that can be anointed"; return nil end
					return ctx.evaluate({ { item = withAnoint(amulet:BuildRaw(), r.node), slot = "Amulet" } })
				else
					local node = r.node
					if not node.path or #node.path == 0 then r.note = "cannot be reached from this tree"; return nil end
					local add = {}
					for _, p in ipairs(node.path) do add[p] = true end
					r.points = #node.path
					return ctx.result(ctx.calcFunc({ addNodes = add }, full), full)
				end
			end)
			if okM and res then
				-- Only what the change breaks: a constraint already broken is in the summary
				local new = {}
				for _, v in ipairs(res.violations or {}) do if not v.already then new[#new + 1] = v end end
				r.gain_pct, r.ok, r.violations = res.objective_gain_pct, res.ok, #new > 0 and new or nil
				local after = res.changes and res.changes.TotalEHP
				r.ehp_gain_pct = after and after.pct or 0
				r.measured = true
			elseif not okM then r.note = tostring(res) end
		end
		local lack, have, other, single = {}, {}, {}, 0
		for _, r in ipairs(rows) do
			-- In a group of builds, what one player alone has says nothing about the others
			local alone = a.classes and a.population >= 3 and r.pct * a.population < 150 and not r.measured and r.you_have ~= true
			if alone then single = single + 1 end
			local out = { section = r.section, name = r.name, pct = r.pct, kind = r.kind, slot = r.slot, into = r.into, groups = r.groups, replaces = r.replaces, points = r.points,
				gain_pct = r.gain_pct, ehp_gain_pct = r.ehp_gain_pct, keeps_constraints = r.measured and r.ok or nil, violations = r.violations, note = r.note }
			if r.you_have == true then have[#have + 1] = out
			elseif alone then -- counted only
			elseif r.you_have == false then lack[#lack + 1] = out
			else other[#other + 1] = out end
		end
		table.sort(lack, function(x, y)
			if (x.gain_pct ~= nil) ~= (y.gain_pct ~= nil) then return x.gain_pct ~= nil end
			if x.gain_pct and y.gain_pct and x.gain_pct ~= y.gain_pct then return x.gain_pct > y.gain_pct end
			return x.pct > y.pct
		end)
		table.sort(have, function(x, y) return x.pct > y.pct end)
		-- What this build has that none of the others took: the points and supports to question first
		local onlyYou
		if a.node_counts then
			onlyYou = {}
			local metric = ctx.objective
			local base = ctx.calcFunc({}, full)
			local function worth(fn)
				local okW, out = pcall(fn)
				if not okW or type(out) ~= "table" then return nil, nil end
				local function pc(k) return (base[k] or 0) ~= 0 and num((base[k] - (out[k] or 0)) / math.abs(base[k]) * 100) or nil end
				return pc(metric), pc("TotalEHP")
			end
			for id, node in pairs(spec.allocNodes) do
				if (node.type == "Notable" or node.type == "Keystone") and not node.ascendancyName and not node.isQuestReward and not a.node_counts[tostring(id)] and os.clock() - t0 <= budget then
					local w, e = worth(function() return ctx.calcFunc({ removeNodes = { [node] = true, [id] = true } }, full) end)
					onlyYou[#onlyYou + 1] = { kind = node.type:lower(), name = node.dn, node = id, worth_pct = w, ehp_worth_pct = e }
				end
			end
			if linkedIn and linkedIn > 0 then
				for _, gem in ipairs(main and main.gemList or {}) do
					local ge = gem.gemData and gem.gemData.grantedEffect
					if ge and ge.support and gem.enabled ~= false and not linked[gemName(gem)] then
						local w, e = worth(function() return withTemp(nil, { { group = build.mainSocketGroup, remove = gemName(gem) } }, function() return ctx.calcFunc({}, full) end) end)
						onlyYou[#onlyYou + 1] = { kind = "support", name = gemName(gem), worth_pct = w, ehp_worth_pct = e }
					end
				end
			end
			table.sort(onlyYou, function(x, y)
				local p, q = (x.worth_pct or 0) + (x.ehp_worth_pct or 0), (y.worth_pct or 0) + (y.ehp_worth_pct or 0)
				if p ~= q then return p < q end
				return x.name < y.name
			end)
			for i = #onlyYou, 16, -1 do onlyYou[i] = nil end
		end
		local warnings = {}
		if ctx.critWhy then warnings[#warnings + 1] = Crit.warning(ctx.critWhy, "The gains here count it for the part from critical hits only, so they are lower than what PoB shows.") end
		if linkedIn == 0 then warnings[#warnings + 1] = string.format("None of these builds holds %s: either they play something else, or the site they come from lost the skill in its export. Their supports could not be compared.", mainName) end
		local league = tostring(a.league or "")
		if league:lower():match("standard") then warnings[#warnings + 1] = "Standard holds characters from past leagues, often far better geared than in a running league." end
		if a.classes then
			local mine = tostring(build.spec.curClassName or "") .. " / " .. tostring(build.spec.curAscendClassName or "")
			local same = a.classes[mine] or 0
			if same < a.population then warnings[#warnings + 1] = string.format("%d of the %d builds are %s like this one; the others play another class or ascendancy.", same, a.population, mine) end
			warnings[#warnings + 1] = string.format("A group of %d builds: each one counts for %d%%.", a.population, math.floor(100 / a.population + 0.5))
		elseif a.population and a.population < 100 then warnings[#warnings + 1] = string.format("Small sample: %d characters.", a.population)
		elseif not a.population then warnings[#warnings + 1] = "Population unknown: say how many characters the page counted before reading the percentages." end
		if mainShare and mainShare < 50 then warnings[#warnings + 1] = string.format("Only %d%% of these %s use %s as main skill: the numbers mostly describe other builds.%s", math.floor(mainShare + 0.5), a.classes and "builds" or "characters", mainName, a.classes and "" or " Filter the page on the skill.") end
		if single > 0 then warnings[#warnings + 1] = string.format("%d elements that only one of these builds has are left out.", single) end
		if #todo > nMeasure then warnings[#warnings + 1] = string.format("%d more popular elements the build lacks were not measured: raise measure (up to 15), or test them in pob_what_if.", #todo - nMeasure) end
		return {
			source = a.classes and string.format("%d builds the player gave", a.population)
				or ("poe.ninja, " .. league .. (a.filters and (", " .. a.filters) or "") .. ", copied by the player" .. (a.population and string.format(" (%d characters)", a.population) or "")),
			classes = a.classes,
			objective = ctx.objective, you_lack = lack, only_you = onlyYou and #onlyYou > 0 and onlyYou or nil, you_have = have, other = #other > 0 and other or nil,
			unknown = #unknown > 0 and unknown or nil, warnings = #warnings > 0 and warnings or nil,
			note = "Percentages are the share of the page's characters with each element, as the player copied them, or of the builds the player gave; PoB Verdict reads only those. you_lack: popular elements this build does not have, the measured ones first (gain_pct and ehp_gain_pct computed in PoB for this build: a unique in its slot, a support added to the main skill, a keystone or passive with its path (points), an anoint on the amulet). " ..
				(onlyYou and "only_you: notables, keystones and main-skill supports of this build that none of the others has, the least useful first (worth_pct and ehp_worth_pct: what is lost without each): the first points to question. main_skill_supports count the builds that use this build's main skill. " or "") ..
				"Popular is not better for this build: quote what PoB measures, never the share alone. An element that measures 0 may serve comfort, speed or another variant. unknown: names this PoB has no data for (a newer game version) or that are not items, gems or passives. Gains do not add up: test a final plan in one pob_what_if scenario. PoB Verdict is not affiliated with poe.ninja.",
		}
	end)
end
