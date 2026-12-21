-- Bridge. Core: PoB access helpers, config, items, the self-check, loading and new builds.
-- The files of this folder run as one Lua chunk in name order (engine-worker.mjs; 200 locals at most), so each sees the locals of the earlier ones.
-- Bridge between the MCP server and Path of Building's own build object.
-- Every entry point takes a decoded JSON table and returns a table; PobMcp.call does the JSON and error handling.
local dkjson = require("dkjson")
local unpack = unpack or table.unpack
local M = {}
local buildName = nil

local KEY_STATS = {
	"Life", "EnergyShield", "Mana", "Spirit", "SpiritUnreserved", "TotalEHP",
	"PhysicalMaximumHitTaken", "FireMaximumHitTaken", "ColdMaximumHitTaken", "LightningMaximumHitTaken", "ChaosMaximumHitTaken",
	"FireResist", "ColdResist", "LightningResist", "ChaosResist", "Armour", "Evasion", "EvadeChance", "BlockChance",
	"MovementSpeedMod", "CombinedDPS", "TotalDPS", "TotalDot", "FullDPS", "AverageHit", "Speed", "CritChance", "CritMultiplier",
	"IgniteDPS", "BleedDPS", "PoisonDPS", "ManaCost", "ManaPerSecondCost", "ManaRegenRecovery", "ManaLeechGainRate",
}
-- Listed only when not zero (most builds have no damage over time from ailments, FullDPS is 0 when no skill is in it)
local OPTIONAL_STATS = { IgniteDPS = true, BleedDPS = true, PoisonDPS = true, FullDPS = true, ManaPerSecondCost = true, ManaLeechGainRate = true }

local function strip(s) return (tostring(s or ""):gsub("%^x%x%x%x%x%x%x", ""):gsub("%^%d", "")) end
local function num(v)
	if type(v) ~= "number" or v ~= v or v == math.huge or v == -math.huge then return nil end
	return math.floor(v * 100 + 0.5) / 100
end
local function recalc() build.buildFlag = true; runCallback("OnFrame") end
-- Permanent quest rewards. PoB had them in the Configuration tab up to 0.26 (data.questRewards) and has them on the passive
-- tree since 0.27 (nodes with isQuestReward, free, one or a choice). A build saved before counts none of them once opened in
-- the new version: its resistances, Life and Spirit read lower than the character's.
-- Where each one comes from and the area's level (PoB 0.26's table), by the node's stringId: the tree does not say
local Quest = { FROM = {
	CroneDropUsed = { "Act 1", "Clearfell", "Beira", 2 }, SpiritDraught1Used = { "Act 1", "Freythorn", "King In The Mists", 11 }, ManorGargoyleUsed = { "Act 1", "Ogham Manor", "Candlemass", 15 },
	Medallion = { "Act 2", "Valley of the Titans", "Medallion", 26 }, KinarhaShrineActivated = { "Act 2", "Spires of Deshar", "Sisters of Garukhan Shrine", 30 },
	SnakeLadyPotion = { "Act 3", "Venom Crypts", "Venom Draught", 35 }, SpiritDraught2Used = { "Act 3", "Azak Bog", "Ignagduk", 36 }, SoulCoreConsumableUsed = { "Act 3", "Jiquani's Machinarium", "Blackjaw", 37 },
	NavaliCorpseActivated = { "Act 4", "Eye of Hinekora", "Silent Hall", 51 }, Act4Totem = { "Act 4", "Eye of Hinekora", "Tribal Medicine", 51 }, JusticeScaleActive = { "Act 4", "Abandoned Prison", "Goddess of Justice", 51 },
	Tattoo1 = { "Act 4", "Halls Of The Dead", "Tawhoa's Test", 52 }, Tattoo2 = { "Act 4", "Halls Of The Dead", "Tasalio's Test", 52 }, Tattoo3 = { "Act 4", "Halls Of The Dead", "Ngamahu's Test", 52 },
	["WaterWheelVial-TitansHeadUsed"] = { "Interlude 2", "Khari Crossing", "Molten Shrine", 61 }, GemcrustSkullUsed = { "Interlude 3", "Kriar Village", "Lythara", 61 },
} }
-- Those of a tree (the build's by default): id, name, stats (or the options of a choice), where from
function Quest.nodes(tree)
	local out, own = {}, not tree
	tree = tree or build and build.spec and build.spec.tree
	for id, n in pairs(tree and tree.nodes or {}) do
		if n.isQuestReward and (not own or build.spec.nodes[id]) then
			local from = Quest.FROM[(tostring(n.stringId):gsub("^QuestFlagRewardPassive", ""):gsub("_+$", ""))]
			local text = {}
			for _, o in ipairs(n.options or {}) do text[#text + 1] = table.concat(o.stats or o.sd or {}, ", ") end
			out[#out + 1] = { id = id, name = n.dn or n.name, options = n.options, from = from, level = from and from[4] or 65, key = from and "quest" .. from[1] .. from[2] .. from[3] or nil,
				reward = #text > 0 and "one of: " .. table.concat(text, " | ") or table.concat(n.sd or n.stats or {}, ", ") }
		end
	end
	table.sort(out, function(x, y) if x.level ~= y.level then return x.level < y.level end return x.id < y.id end)
	return out
end
-- Those of the newest tree, whatever the build uses
function Quest.latest()
	local ok, tree = pcall(function() return main:LoadTree(latestTreeVersion) end)
	return Quest.nodes(ok and type(tree) == "table" and tree or nil)
end
-- Puts back what the build's old configuration counted (everything PoB ticked by default); without one, the fixed rewards
-- of the areas under the character's level. Nothing to do once the tree has one, or once it was done: PoB drops the
-- unticked rewards of the old configuration when it saves, so a mark goes with the build.
Quest.MARK = "questRewardsOnTree"
function Quest.restore()
	Quest.restored = nil
	local nodes = Quest.nodes()
	local input, old, names = build.configTab.input or {}, false, {}
	if #nodes == 0 or input[Quest.MARK] then return end
	for _, q in ipairs(nodes) do if build.spec.allocNodes[q.id] then return end end
	for k in pairs(input) do if type(k) == "string" and k:find("^quest") then old = true end end
	input[Quest.MARK] = true
	local function key(s) return (tostring(s):gsub("\n.*$", ""):lower():gsub("global ", ""):gsub("%s+", " ")) end
	for _, spec in ipairs(build.treeTab and build.treeTab.specList or { build.spec }) do
		local mode = spec.allocMode
		spec.allocMode = 0
		for _, q in ipairs(nodes) do
			local n, v = spec.nodes[q.id], q.key and input[q.key]
			if n and not n.alloc and q.key then
				local take = not q.options and v ~= false and (old or q.level <= (build.characterLevel or 1))
				for _, o in ipairs(q.options and type(v) == "string" and v ~= "None" and q.options or {}) do
					for _, line in ipairs(o.stats or o.sd or {}) do
						if key(line) == key(v) and type(spec.SwitchVariantNode) == "function" then take = spec:SwitchVariantNode(q.id, o.effectId); break end
					end
				end
				if take then
					if not n.path then spec:BuildAllDependsAndPaths() end
					if n.path then spec:AllocNode(n) end
					if n.alloc and spec == build.spec then names[#names + 1] = table.concat(n.sd or {}, ", ") end
				end
			end
		end
		spec.allocMode = mode
	end
	if #names > 0 then Quest.restored = { names = names, old = old }; recalc() end
end
function Quest.check()
	local r = Quest.restored
	if not r then return nil end
	return (r.old and "This build was saved before PoB 0.27, which moved the quest rewards from the Configuration tab to the passive tree: opened there, PoB's window counts none of them and shows lower resistances, Life and Spirit. PoB Verdict put back those the build counted: "
		or "No quest reward is ticked on this build's tree, so PoB's window counts none. PoB Verdict counts the fixed ones a level " .. tostring(build.characterLevel) .. " character has: ") ..
		table.concat(r.names, "; ") .. ". Tell the player to click them on PoB's tree (or to import the character again)."
end
-- PoB's calculator, plus what this server derives from its outputs (usable as an objective or a constraint):
-- ManaNetPerSecond = mana left per second while the main skill is used nonstop; AverageHit = an attack's main hand one
-- (PoB keeps it per weapon); DamagePerUse = the hit damage of one use, both weapons included (TotalDPS / speed), so
-- attack or cast speed is worth 0 in it: for a build that fires one shot and waits
-- PoB caches what each radius jewel gives (per socket and jewel text) and, on a miss, refreshes it after reading it:
-- the first node it reads in that calc gets nothing. A jewel moved by a simulation would lose that node, so each calc
-- starts with an empty cache, which PoB rebuilds in full before the first node.
local function clearRadiusCache()
	for _, m in pairs(GlobalCache and GlobalCache.cachedData or {}) do if type(m) == "table" then m.radiusJewelData = nil end end
end
local function miscCalc()
	clearRadiusCache()
	local raw = build.calcsTab:GetMiscCalculator()
	return function(o, full, ...)
		clearRadiusCache()
		local out = raw(o, full, ...)
		if type(out) ~= "table" then return out end
		if out.ManaNetPerSecond == nil and (tonumber(out.ManaPerSecondCost) or 0) > 0 then
			out.ManaNetPerSecond = (tonumber(out.ManaRegenRecovery) or 0) + (tonumber(out.ManaLeechGainRate) or 0) - out.ManaPerSecondCost
		end
		if type(out.MainHand) == "table" and tonumber(out.MainHand.AverageHit) then out.AverageHit = out.MainHand.AverageHit end
		local speed = tonumber(out.HitSpeed) or tonumber(out.Speed)
		out.DamagePerUse = speed and speed > 0 and tonumber(out.TotalDPS) and out.TotalDPS / speed or nil
		return out
	end
end
local function needBuild() if not build or not buildName then error("No build loaded. Call pob_load_build or pob_new_build first.", 0) end end
-- An attack keeps some outputs (AverageHit…) per weapon only
local function statOf(output, k)
	local v = num(output[k])
	if v == nil and type(output.MainHand) == "table" then v = num(output.MainHand[k]) end
	return v
end
local function key(output)
	local t = {}
	for _, k in ipairs(KEY_STATS) do
		local v = statOf(output, k)
		if not (OPTIONAL_STATS[k] and v == 0) then t[k] = v end
	end
	return t
end

-- Skill name, with the part it computes when the gem has several (Shockburst Rounds (Pulse)): two groups
-- with the same gems can count two parts of one skill
local function skillPart(s)
	local eff = s and s.activeEffect
	local ge = eff and eff.grantedEffect
	local sets = ge and ge.statSets
	if type(sets) == "table" and #sets > 1 then
		local set = sets[(eff.statSet and eff.statSet.index) or 1]
		if set and type(set.label) == "string" and set.label ~= "" and set.label ~= ge.name then return set.label end
	end
end
local function skillLabel(s)
	local ge = s and s.activeEffect and s.activeEffect.grantedEffect
	if not ge then return "?" end
	local part = skillPart(s)
	return part and (ge.name .. " (" .. part .. ")") or ge.name
end
-- What the player chooses for a skill in PoB: which part it computes (PoB counts one at a time) and how many stages it holds
local Skill = { on = true, release = {} } -- one table: a Lua chunk holds 200 locals at most
-- Whether a line belongs to the version and variant of the unique in use (PoB 0.27 adds versions and groups of variants)
function Skill.lineOn(item, ml)
	if type(item.UsesVersionedOrGroupedVariants) == "function" and item:UsesVersionedOrGroupedVariants() then return item:CheckModLineVariant(ml) and true or false end
	return not ml.variantList or not item.variant or ml.variantList[item.variant] and true or false
end
function Skill.choices(s)
	local eff = s and s.activeEffect
	local ge, inst = eff and eff.grantedEffect, eff and eff.srcInstance
	if not ge or type(inst) ~= "table" then return {} end
	local c = { effect = ge, parts = {} }
	if type(ge.parts) == "table" and #ge.parts > 1 then
		for i, p in ipairs(ge.parts) do c.parts[i] = tostring(p.name) end
		c.by, c.part = "parts", inst.skillPart or 1
	elseif type(ge.statSets) == "table" and #ge.statSets > 1 then
		for i, set in ipairs(ge.statSets) do c.parts[i] = type(set.label) == "string" and set.label ~= "" and set.label or ge.name end
		c.by, c.part = "statSets", eff.statSet and eff.statSet.index or 1
	end
	local ok, max = pcall(function() return s.skillModList:Sum("BASE", s.skillCfg, "Multiplier:" .. ge.name:gsub("%s+", "") .. "MaxStages") end)
	if ok and type(max) == "number" and max > 1 then c.max_stages, c.stages = max, math.min(max, math.max(inst.skillStageCount or 1, 1)) end
	return c
end
-- Weapon sets: two, or three with "Gain an additional Weapon Set" (PoB 0.25+). The set in use is the item set's
-- weaponSet since PoB 0.25, its useSecondWeaponSet switch before
local Sets = { SUFFIX = { "", " Swap", " Set 3" } }
function Sets.count()
	local it = build.itemsTab
	if type(it.GetWeaponSetCount) ~= "function" then return 2 end
	local ok, n = pcall(it.GetWeaponSetCount, it)
	return ok and n == 3 and 3 or 2
end
function Sets.active()
	local set = build.itemsTab.activeItemSet or {}
	return set.weaponSet or (set.useSecondWeaponSet and 2 or 1)
end
-- Puts the build on set n; returns what puts it back
function Sets.use(n)
	local set = build.itemsTab.activeItemSet
	local field = set.weaponSet ~= nil and "weaponSet" or "useSecondWeaponSet"
	local prev = set[field]
	if field == "weaponSet" then set.weaponSet = n else set.useSecondWeaponSet = n == 2 end
	return function() set[field] = prev end
end
-- The set of a weapon slot ("Weapon 1", "Weapon 1 Swap", "Weapon 1 Set 3"); nil for the others
function Sets.ofSlot(name)
	local suffix = tostring(name):match("^Weapon %d(.*)$")
	for n, s in ipairs(Sets.SUFFIX) do if suffix == s then return n end end
end
-- Active skills of a group (a gem can grant several, e.g. "Load Shockburst Rounds" and "Shockburst Rounds")
local function activeSkillNames(group)
	local names = {}
	for _, s in ipairs(group.displaySkillList or {}) do names[#names + 1] = skillLabel(s) end
	return names
end
-- Group and active skill of each Full DPS entry: PoB lists them by name only, in the order of its skill list
local function fullDpsSources(o)
	local list, env = {}, build.calcsTab.mainEnv
	local gIndex, cands = {}, {}
	for i, g in ipairs(build.skillsTab.socketGroupList) do gIndex[g] = i end
	for _, sk in ipairs(env and env.player and env.player.activeSkillList or {}) do
		if sk.socketGroup and sk.socketGroup.includeInFullDPS then cands[#cands + 1] = sk end
	end
	-- Groups come in the same order; within a group the skills may not, so take the first unused match
	local used = {}
	for i, e in ipairs(type(o.SkillDPS) == "table" and o.SkillDPS or {}) do
		for j = 1, #cands do
			local c = cands[j]
			local ge = c.activeEffect and c.activeEffect.grantedEffect
			if not used[j] and ge and type(e.name) == "string" and e.name:sub(1, #ge.name) == ge.name then
				local act
				for k, d in ipairs(c.socketGroup.displaySkillList or {}) do
					if d == c or (d.activeEffect and d.activeEffect.grantedEffect == ge and d.activeEffect.srcInstance == c.activeEffect.srcInstance) then act = k; break end
				end
				list[i] = { group = gIndex[c.socketGroup], active_skill = act, label = skillLabel(c) }
				used[j] = true
				break
			end
		end
	end
	return list
end
local function mainSkillInfo()
	local group = build.skillsTab.socketGroupList[build.mainSocketGroup]
	if not group then return nil end
	local active = group.displaySkillList and group.displaySkillList[group.mainActiveSkill or 1]
	local names = activeSkillNames(group)
	local c = Skill.choices(active)
	return {
		stages = c.stages, max_stages = c.max_stages, parts = c.by and c.parts or nil,
		index = build.mainSocketGroup,
		label = strip(group.label ~= "" and group.label or nil) ~= "" and strip(group.label) or nil,
		skill = active and active.activeEffect and active.activeEffect.grantedEffect.name or nil, part = skillPart(active),
		active_skill = #names > 1 and (group.mainActiveSkill or 1) or nil, active_skills = #names > 1 and names or nil,
	}
end

local function nodeById(id)
	local node = build.spec.nodes[tonumber(id)]
	if not node then error("Unknown passive node id " .. tostring(id) .. " (use pob_search_tree to find ids)", 0) end
	return node
end

-- Stats that only apply under a condition PoB reads from the config (crit recently, enemy ignited…)
local CONDITION_WORDS = { "recently", "if ", "while ", "when ", "against ", "on full ", "on low " }
-- What goes when a node is removed: the nodes PoB lists as depending on it, and those of a weapon set that hold on
-- to nothing else (PoB leaves them out of 'depends', then drops them when it rebuilds the tree)
local function leavesWith(node)
	local list, gone, set = {}, {}, {}
	for _, d in ipairs(node.depends or { node }) do list[#list + 1] = d; gone[d.id] = true end
	for id, n in pairs(build.spec.allocNodes) do if (n.allocMode or 0) ~= 0 and not gone[id] then set[id] = n end end
	if not next(set) then return list end
	local held, grown = {}, true
	while grown do
		grown = false
		for id, n in pairs(set) do
			local ok = held[id] == nil and (n.isFreeAllocate or (n.intuitiveLeapLikesAffecting and #n.intuitiveLeapLikesAffecting > 0))
			for _, p in ipairs(held[id] == nil and not ok and n.linked or {}) do
				if p.alloc and not gone[p.id] and ((p.allocMode or 0) == 0 or (held[p.id] and p.allocMode == n.allocMode)) then ok = true; break end
			end
			if ok then held[id] = true; grown = true end
		end
	end
	for id, n in pairs(set) do if not held[id] then list[#list + 1] = n end end
	return list
end
local function isConditional(line)
	local l = line:lower()
	for _, w in ipairs(CONDITION_WORDS) do if l:find(w, 1, true) then return true end end
	return false
end
local nodeConditions -- defined after the config helpers
local function nodeBrief(node)
	local stats, cond = {}, false
	for _, line in ipairs(node.sd or {}) do stats[#stats + 1] = strip(line); cond = cond or isConditional(stats[#stats]) end
	local needs = nodeConditions(node)
	-- A jewel socket: the jewel the build puts in it (it counts only when the socket is allocated)
	local sock = build.itemsTab.sockets and build.itemsTab.sockets[node.id]
	local jewel = sock and sock.selItemId and sock.selItemId ~= 0 and build.itemsTab.items[sock.selItemId]
	return {
		id = node.id, name = node.dn, type = node.type, stats = stats, allocated = node.alloc or false, conditional = (cond or needs) and true or nil, conditions = needs,
		jewel = jewel and tostring(jewel.name) or nil,
		path_cost = (not node.alloc and node.path) and #node.path or nil,
		ascendancy = node.ascendancyName, attribute_choice = node.isAttribute and true or nil,
		weapon_set = (node.alloc and (node.allocMode or 0) ~= 0) and node.allocMode or nil,
	}
end

-- Item lines PoB cannot read (red in PoB's item tooltip): no number counts them. What the game writes on a flask or a
-- charm about its use (trigger, duration, charges) is no effect
local function usageLine(l)
	return l:match("^Used when ") or l:match("^Lasts [%d.,]+ Second") or l:match("^Consumes %d+ of %d+ Charges") or l:match("^Currently has %d+ Charge")
		or l:match("^Recovers [%d.,]+ %a+ over [%d.,]+ Second")
end
local MOD_LINE_LISTS = { "enchantModLines", "runeModLines", "implicitModLines", "explicitModLines" }
local function unsupportedLines(item)
	local out = {}
	for _, k in ipairs(MOD_LINE_LISTS) do
		for _, ml in ipairs(item[k] or {}) do
			if ml.extra and Skill.lineOn(item, ml) and not usageLine(strip(ml.line)) then out[#out + 1] = strip(ml.line) end
		end
	end
	return out
end
-- Those of the texts given to the current call: PobMcp_call says them with the result
local unreadGiven = {}
local function noteUnread(said)
	if not unreadGiven[said] then unreadGiven[said] = true; unreadGiven[#unreadGiven + 1] = said end
end
local function parseItem(text)
	-- PoB's paste copies the equipped item's anoint and runes onto the new one (a UI convenience): a pasted item
	-- here is exactly its text, and the tools say which granted passives a swap loses
	local it = build.itemsTab
	it.CopyAnointsAndAugments = function() end
	local okP, errP = pcall(it.CreateDisplayItemFromRaw, it, text, true)
	it.CopyAnointsAndAugments = nil
	if not okP then error(errP, 0) end
	local item = build.itemsTab.displayItem
	build.itemsTab:SetDisplayItem()
	if not item or not item.base then error("PoB could not parse this item text (copy it in game with Ctrl+C, or include the base type line)", 0) end
	-- "Rune: X" lines without the rune's modifier lines (typed by hand): PoB only rebuilds runes it already has lines for
	if type(item.runes) == "table" and #(item.runeModLines or {}) == 0 and type(item.UpdateRunes) == "function" then
		local any = false
		for _, r in ipairs(item.runes) do if r ~= "None" and data.itemMods and data.itemMods.Runes and data.itemMods.Runes[r] then any = true end end
		if any then item:UpdateRunes(); item:BuildModList() end
	end
	for _, line in ipairs(unsupportedLines(item)) do
		noteUnread(tostring(item.name) .. ": '" .. line .. "'")
	end
	return item
end

-- PoB 0.24 builds objects with new("Item"):Item(...), older versions with new("Item", ...).
local function newItem(raw, rarity, highQuality)
	local cls = common and common.classes and common.classes.Item
	if cls and type(rawget(cls, "Item")) == "function" then return new("Item"):Item(raw, rarity, highQuality) end
	return new("Item", raw, rarity, highQuality)
end

-- Base types by display name. PoB after 0.24 keys data.itemBases by game id (several bases can share a name)
-- and offers data.getItemBase(name) for the default one; earlier versions key it by name.
local function baseByName(name)
	if type(data.getItemBase) == "function" then return data.getItemBase(name) end
	return data.itemBases[name]
end
local baseIndexCache
local function baseIndex()
	if baseIndexCache then return baseIndexCache end
	local out = {}
	for key, b in pairs(data.itemBases) do
		local name = b.name or key
		if out[name] == nil then out[name] = baseByName(name) or b end
	end
	baseIndexCache = out
	return out
end

-- An item given as text, or a unique by name from PoB's own list (set up further down).
local uniqueItem
local withEquips
local function itemFrom(e)
	if e.unique and e.unique ~= "" then return uniqueItem(e.unique) end
	if not e.item_text or e.item_text == "" then error("Give item_text or unique", 0) end
	return parseItem(e.item_text)
end

local function itemSlot(item, slot)
	slot = slot or item:GetPrimarySlot()
	if not build.itemsTab.slots[slot] then error("Unknown slot '" .. tostring(slot) .. "'", 0) end
	if not build.itemsTab:IsItemValidForSlot(item, slot) then error("This item (" .. tostring(item.type) .. ", slot " .. tostring(item:GetPrimarySlot()) .. ") cannot go in slot '" .. slot .. "'", 0) end
	return slot
end

-- Stats of the main skill alone. When it deals a small part of Full DPS (a "Load" or a buff), they move against
-- the real damage and mislead: 'changes' leaves them out (the summary says so)
local MAIN_SKILL_STATS = { CombinedDPS = true, TotalDPS = true, TotalDot = true, AverageHit = true, Speed = true, CritChance = true,
	CritMultiplier = true, IgniteDPS = true, BleedDPS = true, PoisonDPS = true, ManaCost = true, ManaPerSecondCost = true }
local function smallMainSkill(o) return (tonumber(o.FullDPS) or 0) > 0 and (tonumber(o.CombinedDPS) or 0) < 0.25 * o.FullDPS end
-- The tools raise their objective: refuse a name they cannot raise in a useful way
local function checkObjective(name, base, what)
	if type(name) == "string" and name:find("Cost$") then
		error(string.format("%s '%s' is better lower, and the tools raise their %s: use ManaNetPerSecond (mana left per second while the main skill is used nonstop) to make a skill affordable", what, name, what), 0)
	end
	if name == "ManaNetPerSecond" then
		local m = build.calcsTab.mainOutput
		if type(m) == "table" and smallMainSkill(m) then error(what .. " ManaNetPerSecond is the main skill's mana, and the main skill is a small part of Full DPS (a \"Load\" skill or a buff): make the skill that deals the damage the main one first (pob_apply main_skill, main_active_skill)", 0) end
		if type(base[name]) ~= "number" then error("The main skill has no mana cost per second: ManaNetPerSecond does not apply", 0) end
	end
end
local function deltas(before, after)
	local d = {}
	-- Without Full DPS in the output (a calc for one skill), the build's own output says whether the main skill is small
	local function small(o)
		if (tonumber(o.FullDPS) or 0) > 0 then return smallMainSkill(o) end
		local m = build and build.calcsTab and build.calcsTab.mainOutput
		return type(m) == "table" and smallMainSkill(m) or false
	end
	local skipMain = small(before) and small(after)
	for _, k in ipairs(KEY_STATS) do
		local a, b = statOf(before, k) or 0, statOf(after, k) or 0
		if a ~= b and not (skipMain and MAIN_SKILL_STATS[k]) then
			-- Resistances and chances are already percentages: their diff is in points, a % of them would mislead
			local points = k:find("Resist$") or k:find("Chance$")
			d[k] = { before = a, after = b, diff = num(b - a), pct = (a ~= 0 and not points) and num((b - a) / math.abs(a) * 100) or nil }
		end
	end
	-- Mana left per second while using the main skill nonstop (regeneration + leech - cost): negative runs the pool dry
	if not skipMain and ((num(before.ManaPerSecondCost) or 0) > 0 or (num(after.ManaPerSecondCost) or 0) > 0) then
		local function net(o) return (num(o.ManaRegenRecovery) or 0) + (num(o.ManaLeechGainRate) or 0) - (num(o.ManaPerSecondCost) or 0) end
		local a, b = num(net(before)) or 0, num(net(after)) or 0
		if math.abs(a - b) > 1e-6 then d.ManaNetPerSecond = { before = a, after = b, diff = num(b - a) } end
	end
	return next(d) and d or nil
end

-- The attribute the build's requirements lack most (nil when none is short): new attribute nodes take it
local function lackingAttribute()
	local out = build and build.calcsTab and build.calcsTab.mainOutput or {}
	local short, worst = 0, nil
	for _, at in ipairs({ "Str", "Dex", "Int" }) do
		local miss = (tonumber(out["Req" .. at]) or 0) - (tonumber(out[at]) or 0)
		if miss > short then short, worst = miss, at end
	end
	return worst
end
local function attributeIndex(name)
	if not name then return nil end
	local n = name:lower():sub(1, 3)
	local map = { str = 1, dex = 2, int = 3 }
	if not map[n] then error("attribute must be str, dex or int", 0) end
	return map[n]
end

-- Respec plans are kept here so pob_apply can reproduce the exact tree (replaying node lists can route paths differently).
local treePlans, treePlanSeq = {}, 0
local function treeKey()
	local ids = {}
	for id in pairs(build.spec.allocNodes) do ids[#ids + 1] = id end
	table.sort(ids)
	return table.concat(ids, ",")
end
local function planFor(id)
	local plan = treePlans[id]
	if not plan then error("Unknown tree plan " .. tostring(id) .. " (plans last until the engine restarts: run pob_optimize_tree again)", 0) end
	if treeKey() ~= plan.from then error("The passive tree changed since plan " .. id .. " was made: run pob_optimize_tree again", 0) end
	return plan
end

-- A scenario's passives are allocated for real while fn runs, as pob_apply would: paths go nearest target first
-- (a path can go through another target) and attribute nodes get the build's attribute choice.
-- Returns fn's result and the number of nodes added and removed.
-- Allocate target nodes nearest first, so shared paths are paid once (pob_what_if and pob_apply do the same)
local function allocNearest(targets)
	for _, node in ipairs(targets) do
		if not node.alloc and not node.path then error("Node " .. node.id .. " (" .. tostring(node.dn) .. ") is not reachable from the current tree", 0) end
	end
	while true do
		local best
		for _, node in ipairs(targets) do
			if not node.alloc and node.path and (not best or #node.path < #best.path) then best = node end
		end
		if not best then break end
		build.spec:AllocNode(best)
	end
end
-- Points the tree uses and can use (all quest points counted), as PoB's warnings count them
local function pointBudget()
	local spec = build.spec
	local used, asc, _, _, ws1, ws2, ws3 = spec:CountAllocNodes()
	ws1, ws2, ws3 = ws1 or 0, ws2 or 0, ws3 or 0
	local extra = build.calcsTab.mainOutput and build.calcsTab.mainOutput.ExtraPoints or 0
	local quest = build.acts and build.maxActs and build.acts[build.maxActs] and build.acts[build.maxActs].questPoints or 0
	local available = (build.characterLevel or 1) - 1 + quest + extra
	used = used - (ws1 + ws2 + ws3 - math.max(ws1, ws2, ws3)) -- one point pays for a node on each set
	return { used = used, available = available, unspent = available - used, ascendancy_used = asc, ascendancy_available = 8, quest = quest, extra = extra }
end
-- Weapon set passives (PoE2): each set holds up to cap nodes of its own. One point pays for a node on each set, so
-- the set with fewer nodes has the difference for free (PoB: "You have N Weapon set X passives available").
local function weaponSetPoints()
	local used = { select(5, build.spec:CountAllocNodes()) }
	local fromItems = build.calcsTab.mainOutput and build.calcsTab.mainOutput.PassivePointsToWeaponSetPoints or 0
	local cap = (build.maxWeaponSets or 0) + fromItems
	for n = #used, Sets.count() + 1, -1 do used[n] = nil end
	local top, free = math.min(cap, math.max(unpack(used))), {}
	for n, u in ipairs(used) do free[n] = math.max(0, top - u) end
	return { cap = cap, used = used, free = free, from_items = fromItems > 0 and fromItems or nil }
end
local function checkWeaponSet(n)
	if n ~= nil and (n < 1 or n > Sets.count()) then error("weapon_set: this build has sets 1 to " .. Sets.count(), 0) end
	return n or 0
end
-- PoB tags a node's mods with its weapon set while it computes (in the node's own mod list) and removes the tag when
-- the node is back on no set; a node a simulation put on a set and took back gets the same clean-up at once
local function clearSetTags(node)
	if (node.allocMode or 0) ~= 0 then return end
	for _, mod in ipairs(node.modList or {}) do
		for j = #mod, 1, -1 do
			local t = mod[j]
			if type(t) == "table" and t.type == "Condition" and type(t.var) == "string" and t.var:match("^WeaponSet") then table.remove(mod, j) end
		end
	end
end
-- Switch allocated attribute nodes (Dexterity to Strength…): { [nodeId] = "str" | "dex" | "int" }
local ATTR_INDEX = { str = 1, dex = 2, int = 3 }
local function switchAttributes(map)
	local spec, done = build.spec, {}
	for id, choice in pairs(map or {}) do
		local node = spec.nodes[tonumber(id)]
		if not node then error("Unknown node id " .. tostring(id), 0) end
		if not node.isAttribute then error("Node " .. tostring(id) .. " (" .. tostring(node.dn) .. ") is not an attribute node", 0) end
		if not node.alloc then error("Attribute node " .. tostring(id) .. " is not allocated: allocate it with attribute instead", 0) end
		local idx = ATTR_INDEX[tostring(choice):lower():sub(1, 3)]
		if not idx then error("attribute must be str, dex or int", 0) end
		local from = node.dn
		spec:SwitchAttributeNode(node.id, idx)
		done[#done + 1] = { id = node.id, from = from }
	end
	if #done > 0 then spec:BuildAllDependsAndPaths() end
	local out = {}
	for _, d in ipairs(done) do out[#out + 1] = string.format("%s to %s (%d)", tostring(d.from), tostring(spec.nodes[d.id].dn), d.id) end
	table.sort(out)
	return out
end
local function withTree(sc, fn)
	local hasAlloc = (sc.allocate and #sc.allocate > 0) or (sc.switch_attributes and next(sc.switch_attributes))
	if not sc.tree_plan and not hasAlloc then return fn(), 0, 0, 0, {}, {} end
	local spec = build.spec
	local plan = sc.tree_plan and planFor(sc.tree_plan)
	local targets = {}
	for _, id in ipairs(sc.allocate or {}) do targets[#targets + 1] = nodeById(id) end
	local before = {}
	for id in pairs(spec.allocNodes) do before[id] = true end
	local state, prevMode = spec:CreateUndoState(), spec.allocMode
	local ok, res = pcall(function()
		if plan then spec:RestoreUndoState(plan.state) end
		spec.allocMode = checkWeaponSet(sc.weapon_set)
		allocNearest(targets)
		local switched = switchAttributes(sc.switch_attributes)
		-- Ascendancy points are counted apart: they come from their own pool
		local added, removed, addedAsc, names, removedNames = 0, 0, 0, {}, {}
		for id, node in pairs(spec.allocNodes) do
			if not before[id] then
				if node.ascendancyName then addedAsc = addedAsc + 1 else added = added + 1 end
				names[#names + 1] = node.dn
			end
		end
		for id in pairs(before) do if not spec.allocNodes[id] then removed = removed + 1; removedNames[#removedNames + 1] = spec.nodes[id] and spec.nodes[id].dn or tostring(id) end end
		table.sort(names); table.sort(removedNames)
		for _, s in ipairs(switched) do names[#names + 1] = "switched " .. s end
		return { out = fn(), added = added, removed = removed, addedAsc = addedAsc, names = names, removedNames = removedNames }
	end)
	spec.allocMode = prevMode
	spec:RestoreUndoState(state)
	if sc.weapon_set then for _, node in ipairs(targets) do for _, p in ipairs(node.path or {}) do clearSetTags(p) end; clearSetTags(node) end end
	if not ok then error(res, 0) end
	return res.out, res.added, res.removed, res.addedAsc, res.names, res.removedNames
end

-- Build the what-if override for one scenario (no state change).
local function override(sc)
	local o = {}
	if sc.deallocate and #sc.deallocate > 0 then
		o.removeNodes = o.removeNodes or {}
		for _, id in ipairs(sc.deallocate) do
			local node = nodeById(id)
			if node.alloc then
				-- PoB keys removeNodes by node object for the tree and by id for granted passives
				o.removeNodes[node] = true; o.removeNodes[node.id] = true
				for _, dep in ipairs(leavesWith(node)) do o.removeNodes[dep] = true; o.removeNodes[dep.id] = true end
			end
		end
	end
	-- Items are equipped for real during the calculation (see withEquips): PoB's own one-item override
	-- would keep an off-hand that a two-handed weapon takes out
	if sc.equip then
		o.equips = {}
		for i, e in ipairs(sc.equip[1] ~= nil and sc.equip or { sc.equip }) do
			local item = itemFrom(e)
			o.equips[i] = { item = item, slot = itemSlot(item, e.slot) }
		end
	end
	for _, name in ipairs(sc.unequip or {}) do
		local slots = build.itemsTab.slots
		if not slots[name] and slots[name .. " 1"] then name = name .. " 1" end
		if not slots[name] then error("Unknown slot '" .. tostring(name) .. "' (pob_get_items names them)", 0) end
		o.equips = o.equips or {}
		o.equips[#o.equips + 1] = { slot = name }
	end
	return o
end

-- Config (PoB's Configuration tab). Options come from PoB's own list, so new options appear with PoB updates.
local varList
local function configVars() varList = varList or require("Modules.ConfigOptions"); return varList end
local function findVar(var)
	for _, vd in ipairs(configVars()) do if vd.var == var and vd.type then return vd end end
	error("Unknown config option '" .. tostring(var) .. "' (use pob_config with a query to find option names)", 0)
end
local function configSet()
	local ct = build.configTab
	return ct.configSets and ct.configSets[ct.activeConfigSetId] or { input = ct.input, placeholder = {} }
end
-- Custom modifiers: one text option before PoB 0.24, groups of lines (customModsList) since
local function customModText()
	local parts = {}
	for _, b in ipairs(configSet().customModsList or {}) do
		if b.enabled ~= false and type(b.text) == "string" and b.text:find("%S") then parts[#parts + 1] = b.text end
	end
	local legacy = build.configTab.input.customMods
	if #parts == 0 and type(legacy) == "string" then parts[1] = legacy end
	return table.concat(parts, "\n")
end
-- Value of a config option, and whether it is the default (builds often store default values explicitly)
local function configValue(vd)
	local def
	if vd.type == "list" then
		local it = vd.list and vd.list[vd.defaultIndex or 1]
		def = it and it.val
	elseif vd.type == "check" then def = vd.defaultState or false
	-- No default (e.g. "# of Power Charges (if not maximum)"): unset, PoB applies its own rule
	else def = (configSet().placeholder or {})[vd.var] or vd.defaultState or vd.defaultPlaceholderState end
	local v = build.configTab.input[vd.var]
	if v == nil then return def, true end
	return v, tostring(v) == tostring(def) or (vd.type == "text" and v == "")
end
-- The config options a node's conditional modifiers depend on, and whether the config meets them now.
-- Some conditions are set by another option (a boss counts as Unique and RareOrUnique): read what the config's modifiers set.
local varIndex
-- A condition as PoB's last calculation set it (a mark the build applies, the weapon it wields)
local function liveCondition(enemy, var)
	local env = build.calcsTab and build.calcsTab.mainEnv
	local actor = env and (enemy and env.enemy or env.player)
	local c = actor and actor.modDB and actor.modDB.conditions
	return type(c) == "table" and c[var] == true
end
local function configFlags()
	local ct, set = build.configTab, { player = {}, enemy = {} }
	for _, pair in ipairs({ { ct.modList, set.player }, { ct.enemyModList, set.enemy } }) do
		for _, m in ipairs(pair[1] or {}) do
			local c = type(m.name) == "string" and m.name:match("^Condition:(.+)$")
			if c and m.type == "FLAG" and m.value then pair[2][c] = true end
		end
	end
	return set
end
local modConditions
nodeConditions = function(node)
	if not node.modList then return nil end
	return modConditions(node.modList)
end
-- Config options a list of modifiers depends on (conditions, charges, thresholds), and whether the config meets them
modConditions = function(mods)
	if not varIndex then
		varIndex = {}
		for _, vd in ipairs(configVars()) do if vd.var and vd.type then varIndex[vd.var] = vd end end
	end
	local out, seen, flags = {}, {}, nil
	for _, mod in ipairs(mods) do
		for _, tag in ipairs(mod) do
			-- Charges: "per Frenzy Charge", "consumes a Frenzy Charge" (RemovableFrenzyCharge)
			local charge = type(tag) == "table" and (tag.type == "Multiplier" or tag.type == "MultiplierThreshold") and not tag.actor
				and type(tag.var) == "string" and tag.var:match("(%u%l+)Charge$")
			local cvd = charge and varIndex["use" .. charge .. "Charges"]
			if cvd then
				if not seen[cvd.var] then
					seen[cvd.var] = true
					local on = configValue(cvd) == true
					out[#out + 1] = { option = cvd.var, charges = charge, needs_at_least = tonumber(tag.threshold) or 1, met = on }
				end
			elseif type(tag) == "table" and (tag.type == "Condition" or (tag.type == "ActorCondition" and tag.actor == "enemy")) then
				flags = flags or configFlags()
				local enemy = tag.type == "ActorCondition"
				local prefix = enemy and "conditionEnemy" or "condition"
				local opts, on, names = {}, {}, {}
				for _, v in ipairs(tag.varList or { tag.var }) do
					local vd = varIndex[prefix .. v]
					local isOn = (vd and configValue(vd) == true) or (enemy and flags.enemy[v]) or (not enemy and flags.player[v])
						or (not vd and liveCondition(enemy, v)) or false
					-- Without a config option the state comes from the build itself (a mark, a weapon, a buff)
					names[#names + 1] = (enemy and "enemy " or "") .. v
					if vd then opts[#opts + 1] = vd.var end
					if isOn then on[#on + 1] = vd and vd.var or ((enemy and "enemy " or "") .. v) end
				end
				local key = table.concat(names, ",") .. tostring(tag.neg)
				if #names > 0 and not seen[key] then
					seen[key] = true
					-- needs true: the condition (or one of the list) must hold; false: it (all of them) must not
					local need = not tag.neg
					out[#out + 1] = { option = #opts == 1 and #names == 1 and opts[1] or nil, any_of = #names > 1 and opts or nil,
						condition = #opts == 0 and names[1] or nil, not_in_config = #opts == 0 or nil, needs = need, on = #names > 1 and #on > 0 and on or nil, met = (#on > 0) == need }
				end
			elseif type(tag) == "table" and tag.type == "MultiplierThreshold" and tag.var and not tag.actor then
				-- e.g. "within 2m": the enemy distance option against a threshold (10 units = 1 metre)
				local vd = varIndex[tag.var] or varIndex["multiplier" .. tag.var]
				local threshold = tonumber(tag.threshold)
				if vd and threshold and not seen[vd.var] then
					seen[vd.var] = true
					local now = tonumber((configValue(vd))) or 0
					-- PoB's placeholder (enemyDistance 20 = 2 m) is not something the player said
					local isDefault = build.configTab.input[vd.var] == nil
					out[#out + 1] = { option = vd.var, needs_at_most = tag.upper and threshold or nil, needs_at_least = (not tag.upper) and threshold or nil,
						now = now, met = (tag.upper and now <= threshold) or ((not tag.upper) and now >= threshold), assumed = isDefault or nil }
				end
			end
		end
	end
	return #out > 0 and out or nil
end
-- Value of an option after a change (custom modifiers have no option entry since PoB 0.24)
local function configNow(var)
	local ok, vd = pcall(findVar, var)
	if ok then return (configValue(vd)) end
	if var == "customMods" then return customModText() end
	return nil
end
-- Config options whose value differs from PoB's default (PoB also stores many default values in the build)
local function changedConfig()
	local out = {}
	for k, v in pairs(build.configTab.input or {}) do
		local okV, vd = pcall(findVar, k)
		if okV and type(v) ~= "table" then
			local val, isDefault = configValue(vd)
			if not isDefault then out[k] = val end
		end
	end
	return out
end
-- The enemy the numbers are computed against (PoB's defaults are a level 82 pinnacle boss with 50% elemental resistances)
local function enemyInfo()
	local function v(var)
		local ok, vd = pcall(findVar, var)
		if ok then local val = configValue(vd); return tonumber(val) or val end
	end
	-- States the config puts on the enemy (Shocked, Ignited, Exposure…): each one can change damage taken
	local conditions = {}
	for k, val in pairs(build.configTab.input or {}) do
		if type(k) == "string" and val == true and k:find("^conditionEnemy") then conditions[#conditions + 1] = k:sub(15) end
	end
	table.sort(conditions)
	-- Evade chance is computed against the enemy's accuracy, which changes with its type and level
	local env = build.calcsTab.mainEnv
	local okA, acc = pcall(function() return round(calcLib.val(env.enemyDB, "Accuracy")) end)
	return {
		type = v("enemyIsBoss"), level = v("enemyLevel"), accuracy = okA and acc or nil,
		-- No value: PoB's default for that enemy, 0 for a map monster
		resist = { fire = v("enemyFireResist") or 0, cold = v("enemyColdResist") or 0, lightning = v("enemyLightningResist") or 0, chaos = v("enemyChaosResist") or 0 },
		armour = v("enemyArmour"), evasion = v("enemyEvasion"), conditions = #conditions > 0 and conditions or nil,
	}
end
-- Can the main skill be cast without stopping? Regeneration and leech against the cost per second
local function manaSustain(o)
	if type(o) ~= "table" then return nil end
	local cost, regen, leech = num(o.ManaPerSecondCost) or 0, num(o.ManaRegenRecovery) or 0, num(o.ManaLeechGainRate) or 0
	if cost <= 0 then return nil end
	local net, pool = regen + leech - cost, num(o.ManaUnreserved) or num(o.Mana) or 0
	return { cost_per_second = cost, regen_per_second = regen, leech_per_second = leech > 0 and leech or nil, net_per_second = num(net),
		seconds_of_casting = net < 0 and num(pool / -net) or nil }
end
-- Mana of the main skill, unless it is a small part of Full DPS (a "Load" skill): its mana says nothing about the damage
local function mainSkillMana(o) if smallMainSkill(o) then return nil end return manaSustain(o) end
local calcsEnvFor, modSourceName, withTemp, unmetRequirements
local Crit -- ailment lines that need a critical hit (defined after withTemp)
-- The skill dealing most of Full DPS, when the main skill is a small part of it (a "Load" skill, a buff); else nil
local function damageSource(o)
	if not smallMainSkill(o) or type(o.SkillDPS) ~= "table" then return nil end
	local best, bi = 0, nil
	for i, sk in ipairs(o.SkillDPS) do
		local v = (sk.dps or 0) * (sk.count or 1)
		if v > best then best, bi = v, i end
	end
	local src = bi and fullDpsSources(o)[bi]
	return src and src.group and src or nil
end
-- A calculator run with another skill as the main one (restored afterwards): its mana, speed and hit
local function calcAsSkill(src, calc, o)
	local g = build.skillsTab.socketGroupList[src.group]
	local sg, sa = build.mainSocketGroup, g.mainActiveSkill
	build.mainSocketGroup, g.mainActiveSkill = src.group, src.active_skill or sa
	local ok, out = pcall(calc, o, false)
	build.mainSocketGroup, g.mainActiveSkill = sg, sa
	if not ok then error(out, 0) end
	return out
end
-- Output of the skill that deals the damage: the main skill, or the biggest Full DPS skill when the main skill is a small part
local function damageSkillOutput(o)
	local mainG = build.skillsTab.socketGroupList[build.mainSocketGroup]
	local mainLabel = mainG and mainG.displaySkillList and mainG.displaySkillList[mainG.mainActiveSkill or 1]
	mainLabel = mainLabel and skillLabel(mainLabel) or "the main skill"
	if not smallMainSkill(o) or type(o.SkillDPS) ~= "table" then return o, mainLabel end
	local best, bi = 0, nil
	for i, sk in ipairs(o.SkillDPS) do
		local v = (sk.dps or 0) * (sk.count or 1)
		if v > best then best, bi = v, i end
	end
	local src = bi and fullDpsSources(o)[bi]
	if not (src and src.group) then return o, mainLabel end
	local ok, env = pcall(calcsEnvFor, src.group, src.active_skill)
	if ok and env and env.player then return env.player.output, src.label end
	return o, mainLabel
end
-- Assumptions to question before trusting the DPS: an enemy state the main skill cannot cause, a skill that cannot be cast nonstop
local AILMENT_SOURCES = {
	Shocked = { "shock", "ShockChance", "ShockChanceOnHit", "ShockChanceOnCrit" }, Ignited = { "ignite", "IgniteChance", "IgniteChanceOnHit", "IgniteChanceOnCrit" },
	Frozen = { "freeze", "FreezeChance", "FreezeChanceOnHit", "FreezeChanceOnCrit" }, Poisoned = { "poison", "PoisonChance", "PoisonChanceOnHit", "PoisonChanceOnCrit" },
	Bleeding = { "bleed", "BleedChance", "BleedChanceOnHit", "BleedChanceOnCrit" },
}
-- Can any skill of the build blind? Blind is the BlindChance modifier, not an output
local function buildCanBlind()
	local env = build.calcsTab.mainEnv
	if not (env and env.player) then return nil end
	for _, sk in ipairs(env.player.activeSkillList or {}) do
		local ok, v = pcall(function() return sk.skillModList:Sum("BASE", sk.skillCfg, "BlindChance") end)
		if ok and (v or 0) > 0 then return true end
	end
	return false
end
-- Groups a scenario turns off (or changes a gem of) that can cause a state the config forces on the enemy:
-- PoB keeps the state without them, so turning them off looks free
local function forcedStates(gems)
	local conds = {}
	for k, val in pairs(build.configTab.input or {}) do
		if type(k) == "string" and val == true and AILMENT_SOURCES[k:match("^conditionEnemy(.+)$") or ""] then conds[#conds + 1] = k:sub(15) end
	end
	if #conds == 0 then return nil end
	table.sort(conds)
	local out, done = {}, {}
	for _, e in ipairs(gems or {}) do
		local gi = tonumber(e.group)
		local g = gi and build.skillsTab.socketGroupList[gi]
		if g and e.enabled == false and not done[gi] then
			done[gi] = true
			local can = {}
			for ai = 1, math.min(3, #(g.displaySkillList or {})) do
				local ok, env = pcall(calcsEnvFor, gi, ai)
				local o = ok and env and env.player and env.player.output
				for _, c in ipairs(conds) do
					local src = AILMENT_SOURCES[c]
					for _, t in ipairs(o and { o, o.MainHand or false, o.OffHand or false } or {}) do
						if type(t) == "table" then for i = 2, #src do if (tonumber(t[src[i]]) or 0) > 0 then can[c] = true end end end
					end
				end
			end
			for _, c in ipairs(conds) do
				if can[c] then out[#out + 1] = string.format("Group %d can make the enemy %s, but the config forces %s: PoB keeps it without this group. Pass config {\"conditionEnemy%s\": false} to the whole pob_what_if call (base and scenarios) to see what the group's %s is worth.", gi, c, c, c, AILMENT_SOURCES[c][1]) end
			end
		end
	end
	return #out > 0 and out or nil
end
local function assumptionChecks(o, enemy)
	local checks = {}
	-- Attacks keep these per weapon (MainHand / OffHand)
	local function chance(out, src)
		local known, any = false, false
		for _, t in ipairs({ out, out.MainHand or false, out.OffHand or false }) do
			if type(t) == "table" then
				for i = 2, #src do
					local v = t[src[i]]
					if v ~= nil then known = true; if (tonumber(v) or 0) > 0 then any = true end end
				end
			end
		end
		return known, any
	end
	-- Skills to check when the main skill cannot cause a state: those counted in Full DPS, then any other skill
	-- that hits (a mark, a herald, a trigger may be what applies it). Computed only when needed.
	local fullOuts, otherOuts
	local function skillOutputs()
		if fullOuts then return fullOuts, otherOuts end
		fullOuts, otherOuts = {}, {}
		local mainG = build.skillsTab.socketGroupList[build.mainSocketGroup]
		local seen = { [tostring(build.mainSocketGroup) .. ":" .. tostring(mainG and mainG.mainActiveSkill or 1)] = true }
		local function add(list, gi, ai, label)
			local key = tostring(gi) .. ":" .. tostring(ai)
			if seen[key] or #otherOuts >= 10 then return end
			seen[key] = true
			local ok, env = pcall(calcsEnvFor, gi, ai)
			if ok and env and env.player then list[#list + 1] = { label = label, env = env, out = env.player.output } end
		end
		if (o.FullDPS or 0) > 0 then
			for i, src in pairs(fullDpsSources(o)) do
				if src.group and (o.SkillDPS[i].dps or 0) > 0 then add(fullOuts, src.group, src.active_skill, src.label) end
			end
		end
		-- Skills that deal damage (attacks, spells), from the calculation's skill list
		local gIndex = {}
		for gi, g in ipairs(build.skillsTab.socketGroupList) do gIndex[g] = gi end
		local env = build.calcsTab.mainEnv
		for _, sk in ipairs(env and env.player and env.player.activeSkillList or {}) do
			local g = sk.socketGroup
			local ge = sk.activeEffect and sk.activeEffect.grantedEffect
			local st = sk.skillTypes or (ge and ge.skillTypes) or {}
			local damaging = type(SkillType) == "table" and (st[SkillType.Damage] or st[SkillType.Attack] or st[SkillType.Spell])
			if damaging and g and gIndex[g] and g.enabled ~= false then
				for ai, d in ipairs(g.displaySkillList or {}) do
					if d == sk or (d.activeEffect and d.activeEffect.grantedEffect == ge and d.activeEffect.srcInstance == sk.activeEffect.srcInstance) then
						add(otherOuts, gIndex[g], ai, skillLabel(d)); break
					end
				end
			end
		end
		return fullOuts, otherOuts
	end
	-- What stops a skill from causing it: "Cannot Shock" from a support or the skill itself
	local function blockers(env, ailment)
		local sk = env and env.player and env.player.mainSkill
		if not (sk and sk.skillModList) then return {} end
		local name = "Cannot" .. ailment:sub(1, 1):upper() .. ailment:sub(2)
		local ok, list = pcall(sk.skillModList.Tabulate, sk.skillModList, "FLAG", sk.skillCfg, name)
		local out, seen = {}, {}
		for _, row in ipairs(ok and list or {}) do
			local _, from = modSourceName(row.mod)
			if from and not seen[from] then seen[from] = true; out[#out + 1] = from end
		end
		return out
	end
	-- A condition that changes nothing in this build (no modifier reads it) needs no warning
	local function matters(cond)
		local full = (o.FullDPS or 0) > 0
		local okM, out = pcall(withTemp, { ["conditionEnemy" .. cond] = false }, nil, function() return miscCalc()({}, full) end)
		if not okM then return true end
		for _, k in ipairs({ full and "FullDPS" or "CombinedDPS", "TotalEHP" }) do
			local a, b = tonumber(o[k]) or 0, tonumber(out[k]) or 0
			if math.abs(a - b) > 5e-4 * math.max(1, math.abs(a)) then return true end
		end
		return false
	end
	for _, cond in ipairs(enemy.conditions or {}) do
		local src = AILMENT_SOURCES[cond]
		if src then
			local known, any = chance(o, src)
			if known and not any and matters(cond) then
				local fulls, rest = skillOutputs()
				local byFull, byOther
				for _, x in ipairs(fulls) do local _, a = chance(x.out, src); if a then byFull = x.label; break end end
				if not byFull then
					-- Every other skill that can cause it: the player may rely on any of them
					local others, seenO = {}, {}
					for _, x in ipairs(rest) do
						local _, a = chance(x.out, src)
						if a and not seenO[x.label] and #others < 5 then seenO[x.label] = true; others[#others + 1] = x.label end
					end
					if #others > 0 then byOther = table.concat(others, ", ") end
					local who = #fulls > 0 and ("no skill counted in Full DPS can " .. src[1]) or ("the main skill has 0% chance to " .. src[1])
					local b = blockers(#fulls > 0 and fulls[1].env or build.calcsTab.mainEnv, src[1])
					local because = #b > 0 and string.format(" (%s: cannot %s)", table.concat(b, ", "), src[1]) or ""
					if byOther then
						checks[#checks + 1] = string.format("The config says the enemy is %s, but %s%s. Only other skills can (%s): the DPS counts on them keeping the enemy %s in every fight. If it does not, compare with config {\"conditionEnemy%s\": false}.",
							cond, who, because, byOther, cond, cond)
					else
						local names = {}
						for _, x in ipairs(rest) do names[#names + 1] = x.label end
						checks[#checks + 1] = string.format("The config says the enemy is %s, but %s%s, and no other skill that PoB computes as a hit can either (%s). Unless something PoB does not model (an ally, a trigger) does it, this inflates DPS: compare with config {\"conditionEnemy%s\": false}.",
							cond, who, because, #names > 0 and ("checked: " .. table.concat(names, ", ")) or "the build has no other", cond)
					end
				end
			end
		end
	end
	-- Blind has no chance in PoB's output: it is a modifier (BlindChance) on the player or on one of its skills
	for _, cond in ipairs(enemy.conditions or {}) do
		if cond == "Blinded" then
			if buildCanBlind() == false then
				checks[#checks + 1] = "The config says the enemy is Blinded, but no skill in the build has a chance to Blind (PoB's BlindChance is 0 everywhere). Unless an ally or something PoB does not model blinds it, the damage and defences that need it are not real: compare with config {\"conditionEnemyBlinded\": false}."
			end
		end
	end
	local custom = customModText()
	if custom:find("%S") then
		local lines = {}
		-- Lines starting with # are comments for PoB
		for line in custom:gmatch("[^\r\n]+") do if line:find("%S") and not line:match("^%s*#") then lines[#lines + 1] = strip(line) end end
		-- A line that repeats a stat of an allocated node counts twice (often a notable typed in by hand)
		local dups = {}
		for _, line in ipairs(lines) do
			local l = line:lower()
			for _, node in pairs(build.spec.allocNodes) do
				for _, sd in ipairs(node.sd or {}) do
					if strip(sd):lower():sub(1, #l) == l then dups[#dups + 1] = string.format("'%s' repeats the allocated node %s (%d): PoB counts both", line, tostring(node.dn), node.id); break end
				end
				if dups[#dups] and dups[#dups]:find(line, 2, true) then break end
			end
		end
		if #lines > 0 then checks[#checks + 1] = "The config adds custom modifiers that PoB counts as real: " .. table.concat(lines, " | ") ..
			". Check that the player really has each one (a buff they lack, a mod PoB does not model); pob_what_if config {\"customMods\": \"\"} measures them." ..
			(#dups > 0 and (" " .. table.concat(dups, "; ") .. ".") or "") end
	end
	-- Mana, attack range: for the skill that deals the damage (the main skill can be a "Load" or a buff)
	local dmgOut, dmgLabel = damageSkillOutput(o)
	local ms = manaSustain(dmgOut)
	if ms and ms.seconds_of_casting then
		checks[#checks + 1] = string.format("Using %s nonstop costs %.0f mana/s for %.0f/s recovered: the mana pool runs dry after about %.1f s (flasks and mana on kill not counted). PoB's DPS assumes nonstop use.",
			dmgLabel, ms.cost_per_second, ms.cost_per_second + ms.net_per_second, ms.seconds_of_casting)
	end
	local input = build.configTab.input
	if input.enemyDistance == nil and type(dmgOut.MainHand) == "table" then
		local okD, vd = pcall(findVar, "enemyDistance")
		local dist = okD and vd and tonumber((configValue(vd))) or 20
		checks[#checks + 1] = string.format("PoB assumes the enemy is %s m away (enemyDistance is not set: PoB uses %d). Attacks lose accuracy with distance, and some modifiers need the enemy close or far: set config enemyDistance to the distance the player fights at (10 = 1 m) before trusting hit chance and 'within N m' gains.", string.format("%g", dist / 10), dist)
	end
	-- An ailment's effect typed in by hand replaces what PoB computes from the build
	local metric = (o.FullDPS or 0) > 0 and "FullDPS" or "CombinedDPS"
	for _, e in ipairs({ { "conditionShockEffect", "shock" }, { "conditionEnemyChilledEffect", "chill" }, { "conditionScorchedEffect", "scorch" }, { "conditionBrittleEffect", "brittle" }, { "conditionSapEffect", "sap" } }) do
		local v = input[e[1]]
		if type(v) == "number" and (o[metric] or 0) ~= 0 then
			local okD, dOut = pcall(withTemp, { [e[1]] = "default" }, nil, function() return miscCalc()({}, metric == "FullDPS") end)
			local d = okD and type(dOut) == "table" and dOut[metric]
			-- PoB shows the shock it computes as CurrentShock
			local own = okD and type(dOut) == "table" and e[2] == "shock" and num(dOut.CurrentShock) or nil
			checks[#checks + 1] = string.format("The config sets the %s effect by hand to %g%%, in place of what PoB computes from the build%s. Check the player's real value; config {\"" .. e[1] .. "\": \"default\"} goes back to PoB's.", e[2], v,
				type(d) == "number" and string.format(" (PoB's own value%s: %s %+.1f%%)", own and string.format(" is %g%%", own) or "", metric, (d - o[metric]) / math.abs(o[metric]) * 100) or "")
		end
	end
	local crit = Crit.check(o)
	if crit then checks[#checks + 1] = crit end
	if enemy and type(enemy.type) == "string" and enemy.type ~= "None" then
		checks[#checks + 1] = string.format("Defences (EHP, maximum hits taken) are computed against the hits of the configured enemy (%s). For survival in maps, compare with enemy \"None\" (the gear tools take an enemy argument; pob_what_if config {\"enemyIsBoss\": \"None\"}).", enemy.type)
	end
	return #checks > 0 and checks or nil
end
local function coerce(vd, val)
	if vd.type == "check" then
		if type(val) == "string" then val = ({ ["true"] = true, yes = true, ["1"] = true, ["false"] = false, no = false, ["0"] = false })[val:lower()] end
		if type(val) ~= "boolean" then error(vd.var .. " expects true or false", 0) end
		return val
	elseif vd.type == "list" then
		local choices = {}
		for _, it in ipairs(vd.list or {}) do
			if tostring(it.val) == tostring(val) or strip(it.label or ""):lower() == tostring(val):lower() then return it.val end
			choices[#choices + 1] = tostring(it.val)
		end
		error(vd.var .. " must be one of: " .. table.concat(choices, ", "), 0)
	elseif vd.type == "text" then return tostring(val) end
	local n = tonumber(val)
	if not n then error(vd.var .. " expects a number", 0) end
	return vd.type == "float" and n or math.floor(n + 0.5)
end
-- Set options (value "default" resets one), recording in saved what is needed to undo it (even after an error).
local function setConfig(map, saved)
	local input = build.configTab.input
	for var, val in pairs(map or {}) do
		local set = configSet()
		if var == "customMods" and type(val) == "string" and val ~= "default" then
			-- PoB skips without a word a modifier it cannot read
			local had = customModText()
			for line in val:gmatch("[^\r\n]+") do
				line = strip(line):match("^%s*(.-)%s*$")
				local okP, mods, extra = pcall(modLib.parseMod, line)
				if line ~= "" and (not okP or not mods or extra) and not had:find(line, 1, true) then noteUnread("customMods: '" .. line .. "'") end
			end
		end
		if var == "customMods" and set.customModsList and not pcall(findVar, var) then
			-- PoB 0.24+: the text replaces every group of custom modifiers
			saved[#saved + 1] = { var = var, value = input[var], list = set.customModsList }
			set.customModsList = { { title = "Default", enabled = true, text = val == "default" and "" or tostring(val) } }
			input[var] = nil
		else
			local vd = findVar(var)
			saved[#saved + 1] = { var = var, value = input[var] }
			if val == "default" then input[var] = nil else input[var] = coerce(vd, val) end
		end
	end
	if #saved > 0 then build.configTab:BuildModList() end
	return saved
end
local function restoreConfig(saved)
	if not saved or #saved == 0 then return end
	for i = #saved, 1, -1 do
		build.configTab.input[saved[i].var] = saved[i].value
		if saved[i].list then configSet().customModsList = saved[i].list end
	end
	build.configTab:BuildModList()
end
local function hasKeys(t) return type(t) == "table" and next(t) ~= nil end

-- After a game patch, PoB's data gets the new skills before the flags (attack, melee, area…) that tell which bonuses
-- apply to them: PoB then leaves those bonuses out, and a Cyclone shows a third of its damage. A skill that deals
-- damage and has no flag at all takes them from its own skill types. On the skills PoB has flags for, this rule gives
-- PoB's own answer more than 9 times out of 10. In memory only; pob_summary says when a skill of the build is concerned.
local filledFlags = {}
do
	local T = SkillType
	for id, ge in pairs(os.getenv("POB_MCP_POB_FLAGS_ONLY") ~= "1" and type(data) == "table" and data.skills or {}) do
		local t = ge.skillTypes
		local deals = type(t) == "table" and not ge.support and (t[T.Attack] or (t[T.Spell] and t[T.Damage]))
			and not t[T.Buff] and not t[T.CrossbowAmmoSkill] and (not t[T.Triggered] or t[T.InbuiltTrigger])
		local empty = deals and type(ge.statSets) == "table" and #ge.statSets > 0
		for _, set in ipairs(empty and ge.statSets or {}) do if type(set.baseFlags) ~= "table" or next(set.baseFlags) ~= nil then empty = false end end
		if empty then
			local flags = { attack = t[T.Attack], spell = t[T.Spell], melee = t[T.Melee], projectile = t[T.Projectile], area = t[T.Area] and not t[T.Projectile] or nil }
			for _, set in ipairs(ge.statSets) do for k in pairs(flags) do set.baseFlags[k] = true end end
			filledFlags[id] = flags
		end
	end
end
-- Damage per second of two kinds of skills PoB leaves out of it. In memory only; pob_summary says when the main skill is concerned.
-- 1. A channelled skill released after several casts (Flameblast) hits once per channel. PoB says so for Detonating Arrow or
-- Supercharged Slam (hitTimeMultiplier) and forgets the others: Full DPS then counts a full release per cast, ten times too many.
-- 2. For a skill the game shows as average damage, PoB makes CombinedDPS one average hit: cast speed and ailments would be
-- worth nothing in every comparison. It gets the same sum as any other skill: hits per second, impale, damage over time.
for id, ge in pairs(type(data) == "table" and data.skills or {}) do
	local pre = ge.preDamageFunc
	if type(pre) == "function" then
		ge.preDamageFunc = function(skill, output, ...)
			local r = pre(skill, output, ...)
			local d = skill and skill.skillData
			local eff = skill and skill.activeEffect or {}
			-- The Calcs tab keeps its own stat set
			local function releases(set) return set and set.skillFlags and set.skillFlags.channelRelease end
			if Skill.on and d and d.channelTimeMultiplier and not d.hitTimeMultiplier and not d.hitTimeOverride and (releases(eff.statSet) or releases(eff.statSetCalcs)) then
				local n, cd = d.channelTimeMultiplier, output and tonumber(output.Cooldown)
				-- PoB multiplies the time between two casts, cooldown included: one release per channel, or per cooldown when that is longer
				if cd and cd > 0 and not skill.skillModList:Flag(skill.skillCfg, "CooldownDoesNotLimitSkillSpeed") then
					local attack = ge.skillTypes and ge.skillTypes[SkillType.Attack] -- its time per cast is the weapon's, not known here
					local cast = not attack and (ge.castTime or 1) / calcLib.mod(skill.skillModList, skill.skillCfg, "Speed") / (output.ActionSpeedMod or 1) or 0
					n = math.max(cast * n, cd) / math.max(cast, cd)
				end
				d.hitTimeMultiplier = n
				Skill.release[id] = true
			end
			return r
		end
	end
end
function Skill.wrap(calcs)
	local raw = type(calcs) == "table" and calcs.offence
	if type(raw) ~= "function" or calcs.skillWrapped == raw then return calcs end
	calcs.offence = function(env, actor, skill, ...)
		local r = raw(env, actor, skill, ...)
		local out, d = actor and actor.output, skill and skill.skillData
		local rate = out and (out.HitSpeed or out.Speed)
		-- Warcries at their maximum hit: the player asked to see one hit
		if Skill.on and d and d.showAverage and type(rate) == "number" and rate > 0 and type(out.TotalDPS) == "number" and out.TotalDPS > 0
			and not (skill.skillModList and skill.skillModList:Flag(nil, "Condition:WarcryMaxHit")) then
			local dps = out.TotalDPS + (out.ImpaleDPS or 0) * rate + (out.TotalDotDPS or 0)
			local cull, reserved = math.max(1, out.CullMultiplier or 1), out.ReservationDpsMultiplier or 1
			out.CullingDPS, out.ReservationDPS = dps * (cull - 1), dps * (reserved - 1)
			out.CombinedDPS = dps * cull * reserved
			out.PerSecondAverage = true
		end
		return r
	end
	calcs.skillWrapped = calcs.offence
	return calcs
end
do
	local load = LoadModule
	LoadModule = function(name, ...)
		if name == "Modules/Calcs" then return Skill.wrap((load(name, ...))) end
		return load(name, ...)
	end
end
-- The skills of the loaded build concerned, for pob_summary: the main one shown as average damage, those released after a channel
function Skill.inBuild(o)
	local out = { average = o.PerSecondAverage and (mainSkillInfo() or {}).skill or nil, release = {} }
	local seen, main = {}, build.skillsTab.socketGroupList[build.mainSocketGroup]
	for _, skill in ipairs(build.calcsTab.mainEnv and build.calcsTab.mainEnv.player.activeSkillList or {}) do
		local ge, g = skill.activeEffect and skill.activeEffect.grantedEffect, skill.socketGroup
		if ge and Skill.release[ge.id] and not seen[ge.id] and g and (g == main or g.includeInFullDPS) then
			seen[ge.id] = true
			out.release[#out.release + 1] = ge.name
		end
	end
	if #out.release > 0 then
		local full = (o.FullDPS or 0) > 0
		Skill.on = false
		local ok, raw = pcall(function() return miscCalc()({}, full) end)
		Skill.on = true
		if ok and type(raw) == "table" then out.pob = raw end
	end
	return out
end
-- False when only buffs, warcries and banners are left: an export can lose a skill the exporting site's PoB did not know
local function hasDamageSkill()
	local T = SkillType
	for _, g in ipairs(build.skillsTab.socketGroupList) do
		for _, gem in ipairs(g.gemList or {}) do
			local ge = gem.grantedEffect or (gem.gemData and gem.gemData.grantedEffect)
			local t = ge and not ge.support and ge.skillTypes
			if (gem.nameSpec or "") ~= "" and not ge then return true end -- a gem this PoB does not know: reported on its own
			-- g.source: the basic attack that comes with the weapon, not from a gem
			if t and not g.source and not t[T.Buff] and not t[T.Herald] and not t[T.Warcry] and not t[T.Banner]
				and (t[T.Attack] or t[T.Minion] or t[T.CreatesMinion] or (t[T.Spell] and t[T.Damage]) or t[T.DamageOverTime]) then return true end
		end
	end
	return false
end
-- What PoB lacks for the skills of the loaded build: { "Cyclone (attack, area, melee)" }
local function filledInBuild()
	local out, seen = {}, {}
	for _, skill in ipairs(build.calcsTab.mainEnv and build.calcsTab.mainEnv.player.activeSkillList or {}) do
		local ge = skill.activeEffect and skill.activeEffect.grantedEffect
		local flags = ge and not seen[ge.id] and filledFlags[ge.id]
		if flags then
			seen[ge.id] = true
			local names = {}
			for k in pairs(flags) do names[#names + 1] = k end
			table.sort(names)
			-- Some skills an item triggers have no name in PoB's data
			if (ge.name or "") ~= "" then out[#out + 1] = ge.name .. " (" .. table.concat(names, ", ") .. ")" end
		end
	end
	return out
end

-- Gems. Groups are addressed by their pob_get_skills index, gems by name.
local function groupAt(i)
	local g = build.skillsTab.socketGroupList[tonumber(i) or -1]
	if not g then error("No skill group #" .. tostring(i) .. " (see pob_get_skills)", 0) end
	return g
end
local function gemName(gem) return gem.gemData and gem.gemData.name or gem.nameSpec or "" end
local function gemIndex(g, name, gi)
	local n = tostring(name):lower()
	for i, gem in ipairs(g.gemList) do
		if gemName(gem):lower() == n or (gem.nameSpec or ""):lower() == n then return i end
	end
	error("No gem named '" .. tostring(name) .. "' in skill group #" .. tostring(gi) .. " (see pob_get_skills)", 0)
end
-- kind "support" or "active": an active skill and its support can share a name (Unleash); default: the support
local function findGemData(name, kind)
	local err, gd = build.skillsTab:FindSkillGem(tostring(name))
	-- PoB also accepts a part of a name ("Malice" gives "Sevira's Malice"): right for an abbreviation, wrong for a skill
	-- that only an item grants
	local asked = tostring(name):lower()
	if (gd and not tostring(gd.name):lower():find(asked:sub(1, 3), 1, true)) or (gd and gd.name:lower() ~= asked and gd.name:lower():sub(1, #asked) ~= asked) or (err and not err:find("^Ambiguous")) then
		for _, ge in pairs(build.data.skills or {}) do
			if type(ge) == "table" and type(ge.name) == "string" and ge.name:lower() == asked and ge.fromItem then
				if not gd or not tostring(gd.name):lower():find(asked, 1, true) or gd.name:lower() ~= asked then error("'" .. ge.name .. "' is no gem: an item grants it. Equip the item with its \"Grants Skill\" line and the skill comes with it (pob_get_skills shows its group, which takes supports)", 0) end
			end
		end
	end
	if err and err:find("^Ambiguous") then
		local want, pick = tostring(name):lower(), nil
		for _, g in pairs(build.data.gems or {}) do
			local sup = g.grantedEffect and g.grantedEffect.support and true or false
			if tostring(g.name):lower() == want and sup == (kind ~= "active") then pick = g end
		end
		if pick then return pick end
	end
	if err or not gd then error(err or ("Unknown gem " .. tostring(name)), 0) end
	return gd
end
local function newGem(gd, level, quality)
	return {
		nameSpec = gd.name, gemId = gd.id, skillId = gd.grantedEffectId, gemData = gd,
		level = level or build.skillsTab:ProcessGemLevel(gd), quality = quality or 0, count = 1,
		enabled = true, enableGlobal1 = true, enableGlobal2 = true, corrupted = false, corruptLevel = 0,
	}
end
-- Apply gem changes in place, recording in state what is needed to undo them exactly (even after an error).
local function applyGems(ops, state)
	local saved, order, done = state.saved, state.order, {}
	for _, op in ipairs(ops or {}) do
		local g = groupAt(op.group)
		if not saved[g] then
			local copy = { groupEnabled = g.enabled }
			for i, gem in ipairs(g.gemList) do
				copy[i] = { ref = gem, level = gem.level, quality = gem.quality, enabled = gem.enabled, part = gem.skillPart, stages = gem.skillStageCount, statSet = gem.statSet and copyTable(gem.statSet) }
			end
			saved[g] = copy; order[#order + 1] = g
		end
		-- remove + add in one change is a swap in place (the add used to be dropped silently)
		if op.remove and op.add and not op.replace and not op.gem then op = { group = op.group, replace = op.remove, with = op.add, level = op.level, quality = op.quality } end
		local kinds = (op.replace and 1 or 0) + (op.remove and 1 or 0) + (op.add and 1 or 0) + (op.gem and 1 or 0)
		if kinds > 1 then error("A gem change does one thing (replace+with, remove, add or gem): split it into several changes", 0) end
		if op.replace then
			local i = gemIndex(g, op.replace, op.group)
			local gd = findGemData(op.with or error("replace needs 'with'", 0))
			local old = gemName(g.gemList[i])
			g.gemList[i] = newGem(gd, op.level, op.quality)
			done[#done + 1] = string.format("group %d: %s -> %s", op.group, old, gd.name)
		elseif op.remove then
			local i = gemIndex(g, op.remove, op.group)
			done[#done + 1] = string.format("group %d: removed %s", op.group, gemName(g.gemList[i]))
			table.remove(g.gemList, i)
		elseif op.add then
			local gd = findGemData(op.add)
			table.insert(g.gemList, newGem(gd, op.level, op.quality))
			done[#done + 1] = string.format("group %d: added %s", op.group, gd.name)
		elseif op.enabled ~= nil and not op.gem and not op.level and not op.quality then
			-- The whole group on or off (a character has a limited number of skill slots)
			if not op.enabled and op.group == build.mainSocketGroup then
				error("Group " .. op.group .. " holds the main skill, which PoB always computes: make another group the main one first (pob_apply main_skill)", 0)
			end
			g.enabled = op.enabled
			done[#done + 1] = string.format("group %d: %s", op.group, op.enabled and "enabled" or "disabled")
		elseif op.gem then
			local gem = g.gemList[gemIndex(g, op.gem, op.group)]
			if op.level then gem.level = op.level end
			if op.quality then gem.quality = op.quality end
			if op.enabled ~= nil then gem.enabled = op.enabled end
			if op.part or op.stages then
				local names, hit = {}, false
				for _, s in ipairs(g.displaySkillList or {}) do
					local c = s.activeEffect and s.activeEffect.srcInstance == gem and Skill.choices(s) or {}
					if op.stages and c.max_stages then gem.skillStageCount = math.max(1, math.min(c.max_stages, op.stages)); hit = true end
					for i, name in ipairs(op.part and c.parts or {}) do
						names[#names + 1] = name
						if name:lower() == op.part:lower() then
							hit = true
							if c.by == "parts" then gem.skillPart = i else gem.statSet = gem.statSet or {}; gem.statSet[c.effect.id] = i end
						end
					end
				end
				if not hit then error(gemName(gem) .. (op.part and " has no part '" .. op.part .. "'" .. (#names > 0 and ". Its parts: " .. table.concat(names, ", ") or "") or " has no stages in PoB"), 0) end
			end
			done[#done + 1] = string.format("group %d: %s level %s quality %s%s%s%s", op.group, gemName(gem), tostring(gem.level), tostring(gem.quality), gem.enabled and "" or " (disabled)",
				op.part and ", part " .. op.part or "", op.stages and ", " .. gem.skillStageCount .. " stages" or "")
		else
			error("Each gem change needs one of: replace (+with), remove, add, gem, or enabled alone for the whole group", 0)
		end
	end
	for _, g in ipairs(order) do build.skillsTab:ProcessSocketGroup(g) end
	return done
end
local function restoreGems(state)
	for _, g in ipairs(state.order) do
		local copy = state.saved[g]
		for i = #g.gemList, 1, -1 do g.gemList[i] = nil end
		for i, s in ipairs(copy) do
			s.ref.level, s.ref.quality, s.ref.enabled, s.ref.skillPart, s.ref.skillStageCount, s.ref.statSet = s.level, s.quality, s.enabled, s.part, s.stages, s.statSet
			g.gemList[i] = s.ref
		end
		g.enabled = copy.groupEnabled
		build.skillsTab:ProcessSocketGroup(g)
	end
end

-- PoB's calculator rewrites each group's displayGemList (tooltip data) in every pass: keep the player's.
local function saveDisplayGems()
	local s = {}
	for i, g in ipairs(build.skillsTab.socketGroupList) do s[i] = { g = g, list = g.displayGemList } end
	return s
end
local function restoreDisplayGems(s) for _, e in ipairs(s) do e.g.displayGemList = e.list end end

-- Run fn with temporary config and gem changes, then undo them whatever happens.
withTemp = function(cfg, gems, fn)
	local savedCfg, savedGems, display = {}, { saved = {}, order = {} }, saveDisplayGems()
	local ok, res = pcall(function()
		setConfig(cfg, savedCfg)
		applyGems(gems, savedGems)
		return fn()
	end)
	restoreGems(savedGems); restoreConfig(savedCfg); restoreDisplayGems(display)
	if not ok then error(res, 0) end
	return res
end
-- PoB computes a skill for one part and a number of stages the player chooses (1 by default): what the other choices give,
-- for the skills that count in the damage shown
function Skill.choiceChecks(o)
	local out, full = {}, (o.FullDPS or 0) > 0
	local metric = full and "FullDPS" or "CombinedDPS"
	local now = tonumber(o[metric]) or 0
	if now <= 0 then return out end
	local list, twice = {}, {}
	if full then
		for i, src in pairs(fullDpsSources(o)) do
			if src.group and (o.SkillDPS[i].dps or 0) > 0 then list[#list + 1] = { src.group, src.active_skill } end
		end
	else
		local g = build.skillsTab.socketGroupList[build.mainSocketGroup]
		list[1] = { build.mainSocketGroup, g and g.mainActiveSkill }
	end
	local found = {}
	for _, e in ipairs(list) do
		local g = build.skillsTab.socketGroupList[e[1]]
		local s = g and g.displaySkillList and g.displaySkillList[e[2] or 1]
		local c = Skill.choices(s)
		local gem = c.effect and s.activeEffect.srcInstance
		-- Two groups with the same skill: each usually counts another part
		if c.effect then twice[c.effect.id] = (twice[c.effect.id] or 0) + 1 end
		if gem and gem.gemData and #found < 4 then found[#found + 1] = { group = e[1], gem = gemName(gem), c = c } end
	end
	for _, f in ipairs(found) do
		local c = f.c
		local function gain(choice)
			choice.group, choice.gem = f.group, f.gem
			local ok, v = pcall(withTemp, nil, { choice }, function() return miscCalc()({}, full)[metric] end)
			return ok and type(v) == "number" and (v - now) / now * 100 or nil
		end
		if c.stages and c.stages < c.max_stages then
			local g = gain({ stages = c.max_stages })
			if g and math.abs(g) > 1 then
				out[#out + 1] = string.format("%s is counted at %d of its %d stages (the player's choice in PoB, 1 when never set). At %d, %s %+.0f%%. Ask how many they charge, then set it: pob_apply gems [{\"group\": %d, \"gem\": \"%s\", \"stages\": %d}].",
					c.effect.name, c.stages, c.max_stages, c.max_stages, metric, g, f.group, f.gem, c.max_stages)
			end
		end
		if c.by and twice[c.effect.id] == 1 then
			local others, differs = {}, false
			for i = 1, math.min(#c.parts, 7) do
				local g = i ~= c.part and gain({ part = c.parts[i] })
				if g then others[#others + 1] = string.format("%s %+.0f%%", c.parts[i], g); differs = differs or math.abs(g) > 5 end
			end
			if differs then
				out[#out + 1] = string.format("PoB computes one part of a skill at a time. %s is counted for its '%s' part; %s with another: %s. A use that lands several parts deals more than the number shown. Other part: pob_apply gems [{\"group\": %d, \"gem\": \"%s\", \"part\": \"…\"}].",
					c.effect.name, tostring(c.parts[c.part]), metric, table.concat(others, ", "), f.group, f.gem)
			end
		end
	end
	return out
end
-- Config that turns off the states the config puts on the enemy (Shocked, Ignited…), to see which gains rest on them
local function enemyConditionsOff()
	local cfg, list = {}, {}
	for k, val in pairs(build.configTab.input or {}) do
		if type(k) == "string" and val == true and k:find("^conditionEnemy") then cfg[k] = false; list[#list + 1] = k:sub(15) end
	end
	table.sort(list)
	return next(cfg) and cfg or nil, list
end

-- "increased Magnitude of Damaging Ailments you inflict with Critical Hits" belongs to the ailments a critical hit inflicted.
-- PoB 0.25 adds it to every ailment (CalcOffence sums AilmentMagnitude once, with the CriticalStrike condition on), so on a
-- build that rarely crits the line looks worth as much as the one without the condition. PoB's own breakdown gives the part
-- of the ailment's damage that comes from critical hits, and the sum is linear in the line's value: counting the line for
-- that part only gives its real worth. Each state is recomputed in PoB with the excess taken off.
-- Nothing is assumed about the PoB version: Crit.overcounts measures it, so all of this goes quiet once PoB gets it right.
Crit = { ailments = { "Ignite", "Bleed", "Poison" }, lines = {}, LINE = "100% increased Magnitude of Damaging Ailments you inflict with Critical Hits" }
-- Reads the line as PoB does; a Time-Lost jewel gives it through the notables in its radius
function Crit.isLine(text)
	text = tostring(text or "")
	local hit = Crit.lines[text]
	if hit == nil then
		hit = false
		local l = strip(text)
		if l:lower():find("critical hit", 1, true) then
			l = l:gsub("^.-[Ii]n [Rr]adius also grant ", ""):gsub("%(([%d%.]+)%-[%d%.]+%)", "%1")
			local ok, mods = pcall(modLib.parseMod, l)
			for _, m in ipairs(ok and type(mods) == "table" and mods or {}) do
				if m.name == "AilmentMagnitude" then
					for _, tag in ipairs(m) do if tag.type == "Condition" and tag.var == "CriticalStrike" and not tag.neg then hit = true end end
				end
			end
		end
		Crit.lines[text] = hit
	end
	return hit
end
function Crit.hasLine(lines)
	for _, l in ipairs(lines or {}) do if Crit.isLine(l) then return true end end
	return false
end
-- Every such line that counts under override o (items, jewels, passives, granted passives, custom modifiers), as one text to compare
function Crit.inPlay(o)
	local t, spec, it = {}, build.spec, build.itemsTab
	local added, removed = o.addNodes or {}, o.removeNodes or {}
	local function on(id)
		local n = spec.nodes[id]
		return n and (n.alloc or added[n]) and not removed[n] and not removed[id] and n or nil
	end
	local function node(n)
		for _, l in ipairs(n.sd or {}) do if Crit.isLine(l) then t[#t + 1] = l .. "|" .. tostring(n.id) end end
	end
	for id, n in pairs(spec.allocNodes) do if not removed[n] and not removed[id] then node(n) end end
	for n in pairs(added) do if type(n) == "table" and not spec.allocNodes[n.id] then node(n) end end
	for name, slot in pairs(it.slots) do
		local item = slot.selItemId and slot.selItemId ~= 0 and it.items[slot.selItemId]
		if item and (not slot.nodeId or on(slot.nodeId)) then
			for _, list in ipairs({ "enchantModLines", "runeModLines", "implicitModLines", "explicitModLines" }) do
				for _, ml in ipairs(item[list] or {}) do
					if Crit.isLine(ml.line) then
						t[#t + 1] = ml.line .. "|" .. tostring(ml.range) .. "|" .. name
						-- Worth one line per notable it reaches
						local sock = slot.nodeId and item.jewelRadiusIndex and spec.nodes[slot.nodeId]
						local around = sock and (sock.nodesInRadius or (spec.tree.nodes[slot.nodeId] or {}).nodesInRadius)
						for id in pairs(around and around[item.jewelRadiusIndex] or {}) do
							local n = on(id)
							if n and n.type == "Notable" then t[#t + 1] = name .. ">" .. tostring(id) end
						end
					end
				end
			end
			for _, m in ipairs(item.modList or {}) do
				if m.name == "GrantedPassive" then
					local okR, nodes = pcall(spec.ResolveGrantedPassiveNodes, spec, m.value)
					for _, n in ipairs(okR and nodes or {}) do node(n) end
				end
			end
		end
	end
	for line in customModText():gmatch("[^\r\n]+") do if Crit.isLine(line) then t[#t + 1] = line .. "|custom" end end
	table.sort(t)
	return table.concat(t, "\n")
end
-- fn with extra ailment magnitude in PoB's config modifiers: { ailment, value (% increased), crit (needs a critical hit) }
function Crit.with(mods, fn)
	local list = build.configTab.modList
	local n = #list
	for _, m in ipairs(mods) do
		if m.crit then list:NewMod("AilmentMagnitude", "INC", m.value, "Config", 0, KeywordFlag[m.ailment], { type = "Condition", var = "CriticalStrike" })
		else list:NewMod("AilmentMagnitude", "INC", m.value, "Config", 0, KeywordFlag[m.ailment]) end
	end
	local ok, res = pcall(fn)
	for i = #list, n + 1, -1 do list[i] = nil end
	if not ok then error(res, 0) end
	return res
end
-- Part of an ailment's damage that critical hits make, from PoB's breakdown of its DPS (source damage x portion of the
-- instances, for critical hits and for the others; one block per weapon). nil when PoB's text is not the one expected.
function Crit.share(p, ailment)
	local chance, crit, other = statOf(p.output, "CritChance") or 0, 0, 0
	if chance <= 0 or chance >= 100 then return chance > 0 and 1 or 0 end
	for _, bd in ipairs({ p.breakdown, p.breakdown.MainHand or false, p.breakdown.OffHand or false }) do
		local src, fromCrit
		for _, line in ipairs(type(bd) == "table" and type(bd[ailment .. "DPS"]) == "table" and bd[ailment .. "DPS"] or {}) do
			local l = type(line) == "string" and strip(line) or ""
			local v, kind = l:match("^([%d%.]+) %(source damage from (%a+%-?%a*)%)")
			if v then src, fromCrit = tonumber(v), kind == "crits" end
			local part = l:match("^x ([%d%.]+) %(portion of instances created by ")
			if part and src then
				if fromCrit then crit = crit + src * tonumber(part) else other = other + src * tonumber(part) end
				src = nil
			end
		end
	end
	if (crit == 0 and statOf(p.output, ailment .. "ChanceOnCrit") ~= 0) or (other == 0 and statOf(p.output, ailment .. "ChanceOnHit") ~= 0) then return nil end
	return crit + other > 0 and crit / (crit + other) or nil
end
-- The damaging ailments of a skill under override o: DPS, part from critical hits, and the magnitude that needs a critical hit
function Crit.read(target, o)
	local p = calcsEnvFor(target.group, target.active_skill, o).player
	local sk = p.mainSkill
	local st = { crit_chance = statOf(p.output, "CritChance"), skill = skillLabel(sk), ailments = {}, dps = 0 }
	for _, a in ipairs(Crit.ailments) do
		local dps = tonumber(p.output[a .. "DPS"]) or 0
		local cfg = sk[a:lower() .. "Cfg"] or sk["OH" .. a:lower() .. "Cfg"]
		if dps > 0 and cfg and sk.skillModList then
			local function sum(isCrit)
				return sk.skillModList:Sum("INC", setmetatable({ skillCond = setmetatable({ CriticalStrike = isCrit }, { __index = cfg.skillCond }) }, { __index = cfg }), "AilmentMagnitude")
			end
			st.ailments[a] = { dps = dps, share = Crit.share(p, a), magnitude = sum(true) - sum(false) }
			st.dps = st.dps + dps
		end
	end
	return st
end
-- Does PoB count such a line for more than the critical hits' part? Measured: the line against the same one without the condition
function Crit.overcounts(target, o, ailment, st)
	local a = st.ailments[ailment]
	local function dps(crit) return (Crit.with({ { ailment = ailment, value = 100, crit = crit } }, function() return Crit.read(target, o) end).ailments[ailment] or a).dps end
	local any = dps(false) - a.dps
	if any <= 1e-6 * a.dps then return false end -- capped: no such line is worth anything here
	return (dps(true) - a.dps) / any > (a.share or 0.97) + 0.02
end
-- calcFunc whose gains count these lines for critical hits only. The build as it is now keeps PoB's numbers; a state with other
-- such lines has its outputs scaled so that its difference with the build is the real one, and carries critOnly (PoB's own
-- output and why). A state with the same lines is PoB's output, untouched. Second result: why the build's own lines count
-- too much (nil when they do not). Third: the scaling alone, for an output already computed.
function Crit.wrap(calcFunc)
	local mine, seen, over, target, ids = Crit.inPlay({}), {}, {}, nil, {}
	-- The skill whose ailments count: the main one, or the Full DPS skill with the strongest ailments
	local function pick(calc, o)
		local out, best = calc(o, true), 0
		local list = { { group = build.mainSocketGroup } }
		for _, src in pairs((out.FullDPS or 0) > 0 and fullDpsSources(out) or {}) do if src.group and #list < 8 then list[#list + 1] = src end end
		target = list[1]
		for _, t in ipairs(list) do
			local ok, st = pcall(Crit.read, t, o)
			if ok and st.dps > best then target, best = t, st.dps end
		end
	end
	-- Output by output, real / PoB, for the lines in play (nil: PoB has nothing wrong here). One measure per set of lines,
	-- critical hit chance and bonus: what the crits' part depends on.
	local function ratios(calc, out, o, lines)
		if lines == "" then return nil end
		if not ids[calc] then ids[calc] = tostring(calc) end
		local k = table.concat({ lines, tostring(statOf(out, "CritChance")), tostring(statOf(out, "CritMultiplier")), tostring(build.mainSocketGroup), ids[calc] }, "\n")
		if seen[k] == nil then
			seen[k] = false
			if not target then pick(calc, o) end
			local okR, st = pcall(Crit.read, target, o)
			if not okR then return nil end -- no skill to read: no ailment either
			local fix, why = {}, { skill = st.skill, crit_chance = st.crit_chance, parts = {}, ratio = {} }
			for a, x in pairs(st.ailments) do
				if x.magnitude ~= 0 and (x.share or 0) < 0.98 then
					if over[a] == nil then over[a] = Crit.overcounts(target, o, a, st) end
					if over[a] then
						why.found = true
						why.parts[a] = x.share and num(x.share * 100)
						if x.share then fix[#fix + 1] = { ailment = a, value = -x.magnitude * (1 - x.share), crit = true } else why.unknown = true end
					end
				end
			end
			if #fix > 0 then
				local real = Crit.with(fix, function() return miscCalc()(o, true) end)
				local pob = calc(o, true)
				for s, v in pairs(pob) do
					if type(v) == "number" and v ~= 0 and type(real[s]) == "number" and math.abs(real[s] - v) > 1e-9 * math.abs(v) then why.ratio[s] = real[s] / v end
				end
			end
			seen[k] = why.found and why or false
		end
		return seen[k] or nil
	end
	local now = mine ~= "" and ratios(calcFunc, calcFunc({}, true), {}, mine) or nil
	local function adjust(out, o, calc)
		local lines = Crit.inPlay(o)
		if lines == mine then return out end
		local r = ratios(calc or calcFunc, out, o, lines)
		if not r and not now then return out end
		local res = {}
		for s, v in pairs(out) do res[s] = v end
		for s, f in pairs(r and r.ratio or {}) do if type(res[s]) == "number" then res[s] = res[s] * f end end
		for s, f in pairs(now and now.ratio or {}) do if type(res[s]) == "number" then res[s] = res[s] / f end end
		res.critOnly = { pob = out, why = r or now }
		return res
	end
	return function(o, full, ...) return adjust(calcFunc(o, full, ...), o or {}) end, now, adjust
end
-- "7% critical hit chance; critical hits make 15% of its Ignite damage"
function Crit.reason(why)
	local t = {}
	for _, a in ipairs(Crit.ailments) do if why.parts[a] then t[#t + 1] = string.format("%.0f%% of its %s damage", why.parts[a], a) end end
	return string.format("%s has a %g%% critical hit chance%s", why.skill, why.crit_chance or 0, #t > 0 and (" and critical hits make about " .. table.concat(t, ", ")) or "")
end
-- The warning for a result, once: what PoB does, what the numbers here are
Crit.NUMBERS = "The gains and worths here count it for the part from critical hits only, and the ranking follows them; crit_only gives PoB's own number next to each one concerned."
function Crit.warning(why, numbers)
	return why and ("Ailment lines 'with Critical Hits' apply only to ailments a critical hit inflicts: " .. Crit.reason(why) ..
		". PoB counts such a line on every ailment, as if it had no condition. " ..
		(why.unknown and "The part that comes from critical hits could not be read, so the numbers here are PoB's, too high for this line: do not recommend it on them." or numbers or Crit.NUMBERS)) or nil
end
-- For one row: PoB's own number next to the real one, when they differ. worth: what is lost from base to out, not gained.
-- ctx.critWhy keeps the reason for the warning.
function Crit.row(ctx, out, base, objective, worth)
	local c = out.critOnly or base.critOnly
	if not c then return nil end
	local function pct(o, b)
		local x, y = tonumber(o[objective]) or 0, tonumber(b[objective]) or 0
		return y ~= 0 and (x - y) / math.abs(y) * (worth and -100 or 100) or 0
	end
	local pob = pct(out.critOnly and out.critOnly.pob or out, base.critOnly and base.critOnly.pob or base)
	if math.abs(pob - pct(out, base)) < 0.005 and not c.why.unknown then return nil end
	ctx.critWhy = ctx.critWhy or c.why
	return { [worth and "pob_worth_pct" or "pob_gain_pct"] = num(pob), crit_chance = c.why.crit_chance, ailment_damage_from_crits_pct = next(c.why.parts) and c.why.parts or nil }
end
-- The warning, for rankings cut to their best rows: only when a row given back is concerned
function Crit.shown(ctx, ...)
	for _, list in ipairs({ ... }) do
		for _, r in ipairs(list) do if r.crit_only or (r.instead_of_weakest or r).crit_only then return Crit.warning(ctx.critWhy) end end
	end
end
-- The build's own lines, for the assumptions to question
function Crit.check()
	if Crit.inPlay({}) == "" then return nil end
	local calc = miscCalc()
	local ok, _, why = pcall(Crit.wrap, calc)
	if not (ok and why) then return nil end
	local t = {}
	for _, s in ipairs({ "IgniteDPS", "BleedDPS", "PoisonDPS", "CombinedDPS", "FullDPS" }) do
		if why.ratio[s] and why.ratio[s] < 0.9995 then t[#t + 1] = string.format("%s %.1f%%", s, (1 / why.ratio[s] - 1) * 100) end
	end
	return "The build has ailment lines 'with Critical Hits', which apply only to ailments a critical hit inflicts: " .. Crit.reason(why) ..
		". PoB counts them on every ailment" .. (#t > 0 and (", so it shows too much: " .. table.concat(t, ", ")) or "") .. "."
end
-- The loaded build's critical hits, for a line not on it yet: nil when the line is worth what PoB says (or nothing at all)
function Crit.forBuild()
	return withTemp({ customMods = customModText() .. "\n" .. Crit.LINE }, nil, function() return select(2, Crit.wrap(miscCalc())) end)
end

-- PoB has no stable API: list every internal this bridge touches, so a PoB update that renames one is
-- reported clearly at startup instead of failing in the middle of a conversation.
-- rank_mods kind anoints / runes: the equipped item with another anoint, or another rune in one socket, as PoB's item editor makes it
local function anointable(item) return item.canBeAnointed or (item.base and item.base.type == "Amulet") end
local function withAnoint(raw, node)
	local it = newItem(raw)
	if #it.enchantModLines >= 1 then table.remove(it.enchantModLines, 1) end
	table.insert(it.enchantModLines, 1, { enchant = true, line = "Allocates " .. node.dn })
	it:BuildAndParseRaw()
	return it
end
local function withRune(raw, k, name)
	local it = newItem(raw)
	it.runes[k] = name
	it:UpdateRunes()
	it:BuildAndParseRaw()
	return it
end
function M.selfcheck()
	local missing = {}
	local function need(ok, what) if not ok then missing[#missing + 1] = what end end
	need(type(newBuild) == "function" and type(loadBuildFromXML) == "function", "HeadlessWrapper helpers")
	local okNew = pcall(newBuild)
	need(okNew and build ~= nil, "build mode")
	do
		-- Skills whose flags PoB's data lacks: read from their skill types
		local cleave
		for _, ge in pairs(type(data) == "table" and data.skills or {}) do if type(ge.statSets) == "table" and ge.statSets[1] and type(ge.statSets[1].baseFlags) == "table" and ge.statSets[1].baseFlags.melee and ge.skillTypes[SkillType.Melee] then cleave = true; break end end
		need(cleave and SkillType.Attack and SkillType.Spell and SkillType.Damage and SkillType.Buff and SkillType.Triggered and SkillType.InbuiltTrigger and SkillType.CrossbowAmmoSkill, "data.skills statSets.baseFlags / SkillType (flags of new skills)")
		need(type(treeVersions) == "table" and next(treeVersions) ~= nil, "treeVersions")
		need(type(latestTreeVersion) == "string" and type(treeVersions) == "table" and treeVersions[latestTreeVersion] ~= nil, "latestTreeVersion")
	end
	if build then
		need(build.calcsTab and type(build.calcsTab.GetMiscCalculator) == "function", "calcsTab:GetMiscCalculator")
		need(build.calcsTab and type(build.calcsTab.mainOutput) == "table", "calcsTab.mainOutput")
		do
			-- Defences by item: a Calcs-tab pass on the empty build still lists the global evasion
			local ok, env = pcall(function() return build.calcsTab.calcs.initEnv(build, "CALCS") end)
			if ok and env then pcall(build.calcsTab.calcs.perform, env) end
			local bd = ok and env and env.player and env.player.breakdown
			need(bd and type(bd.Evasion) == "table" and type(bd.Evasion.slots) == "table", "breakdown.Evasion.slots (defence by item)")
		end
		need(build.calcsTab and type(build.calcsTab.mainOutput) == "table" and build.calcsTab.mainOutput.ReqStrString ~= nil and type(build.calcsTab.mainOutput.Str) == "number", "output ReqStr / Str (attribute requirements)")
		need(build.spec and type(build.spec.AllocNode) == "function" and type(build.spec.DeallocNode) == "function", "spec:AllocNode/DeallocNode")
		need(build.spec and type(build.spec.SelectClass) == "function" and build.spec.tree and build.spec.tree.classes, "spec:SelectClass / tree.classes")
		need(build.itemsTab and type(build.itemsTab.CreateDisplayItemFromRaw) == "function" and type(build.itemsTab.IsItemValidForSlot) == "function", "itemsTab item parsing")
		need(build.itemsTab and build.itemsTab.slots and build.itemsTab.orderedSlots, "itemsTab slots")
		-- parseItem turns off PoB's paste convenience that copies the equipped anoint and runes onto a new item
		need(build.itemsTab and type(build.itemsTab.CopyAnointsAndAugments) == "function", "itemsTab:CopyAnointsAndAugments (item texts taken as written)")
		need(build.spec and type(build.spec.ResolveGrantedPassiveNodes) == "function", "spec:ResolveGrantedPassiveNodes (passives an item grants)")
		need(build.skillsTab and type(build.skillsTab.PasteSocketGroup) == "function", "skillsTab:PasteSocketGroup")
		need(build.controls and build.controls.statBox and build.controls.warnings, "sidebar statBox/warnings")
		need(type(build.SaveDB) == "function", "build:SaveDB")
		need(build.configTab and build.configTab.input, "configTab.input")
		need(build.configTab and type(build.configTab.BuildModList) == "function" and build.configTab.varControls, "configTab:BuildModList / varControls")
		local okVars, vars = pcall(require, "Modules.ConfigOptions")
		need(okVars and type(vars) == "table" and #vars > 0, "Modules.ConfigOptions")
		need(build.skillsTab and type(build.skillsTab.FindSkillGem) == "function" and type(build.skillsTab.ProcessSocketGroup) == "function"
			and type(build.skillsTab.ProcessGemLevel) == "function", "skillsTab gem handling")
		need(type(calcLib) == "table" and type(calcLib.canGrantedEffectSupportActiveSkill) == "function" and type(calcLib.mod) == "function", "calcLib.canGrantedEffectSupportActiveSkill / mod")
		need(build.data and build.data.gems, "build.data.gems")
		do
			-- Blind chance is the BlindChance modifier (summary checks a config that blinds the enemy against it)
			local ok, list = pcall(function() return modLib.parseMod("25% chance to Blind Enemies on hit") end)
			need(ok and type(list) == "table" and list[1] and list[1].name == "BlindChance", "modifier BlindChance")
			-- Ailment lines 'with Critical Hits' (Crit): how PoB reads them, and its config modifiers
			need(Crit.isLine(Crit.LINE) and type(KeywordFlag) == "table" and KeywordFlag.Ignite and KeywordFlag.Bleed and KeywordFlag.Poison
				and build.configTab.modList and type(build.configTab.modList.NewMod) == "function", "modifier AilmentMagnitude on critical hits / KeywordFlag / configTab.modList:NewMod")
			-- explain *Cost names the supports behind the cost multiplier (PoB lists its modifier among the high-precision ones)
			need(type(data) == "table" and type(data.highPrecisionMods) == "table" and data.highPrecisionMods.SupportManaMultiplier ~= nil, "modifier SupportManaMultiplier (cost multiplier of supports)")
			local okS, sl = pcall(function() return modLib.parseMod("Cannot gain Spirit from Equipment") end)
			need(okS and type(sl) == "table" and sl[1] and sl[1].name == "CannotGainSpiritFromEquipment", "flag CannotGainSpiritFromEquipment (rank_mods: Spirit on items)")
			local okE, acc = pcall(function() return calcLib.val(build.calcsTab.mainEnv.enemyDB, "Accuracy") end)
			need(okE and type(acc) == "number" and acc > 0, "enemyDB Accuracy (enemy info: evade chance depends on it)")
			local okB, vd = pcall(findVar, "enemyIsBoss")
			need(okB and vd and configValue(vd) ~= nil, "config enemyIsBoss (supports that need kills against a boss)")
			need(type(SkillType) == "table" and SkillType.HasUsageCondition ~= nil, "SkillType.HasUsageCondition (supports that limit use)")
			-- explain: resistance ignored by critical hits only (a flag with the CriticalStrike condition of PoB's crit pass)
			local okI, il = pcall(function() return modLib.parseMod("Critical Hits Ignore Enemy Monster Lightning Resistance") end)
			local im = okI and type(il) == "table" and il[1]
			need(im and im.name == "IgnoreLightningResistance" and im[1] and im[1].type == "Condition" and im[1].var == "CriticalStrike", "modifier IgnoreLightningResistance on critical hits")
			-- rank_mods: catalyst quality read from the item text
			local okQ, q = pcall(function() return newItem("Rarity: RARE\nTest Ring\nRuby Ring\nQuality (Life Modifiers): 20%\n+50 to maximum Life") end)
			need(okQ and q and q.catalystQuality == 20 and q.catalyst ~= nil, "item.catalyst / catalystQuality")
			-- summary and get_items: lines PoB cannot read carry 'extra'
			local okU, u = pcall(function() return newItem("Rarity: RARE\nTest Ring\nRuby Ring\n+50 to maximum Life\nThis line means nothing to PoB") end)
			-- rank_mods kind anoints / runes: PoB's own anoint and rune selection on an item
			-- Which notables can be anointed is tree data (node.recipe): some tree versions have none yet, so any notable tests the code path
			local anointNode
			for _, node in pairs(build.spec.tree.nodes) do if node.recipe and #node.recipe >= 1 and node.dn then anointNode = node; break end end
			if not anointNode then for _, node in pairs(build.spec.tree.nodes) do if node.isNotable and node.dn then anointNode = node; break end end end
			local okA, am = pcall(function() return anointNode and withAnoint("Rarity: RARE\nTest Amulet\nGold Amulet", anointNode) end)
			need(okA and am and am.enchantModLines[1] and am.enchantModLines[1].line == "Allocates " .. anointNode.dn, "item.enchantModLines and 'Allocates' anoints")
			need(type(build.itemsTab.GetValidRunesForItem) == "function", "itemsTab:GetValidRunesForItem")
			-- jewel_sockets: radii and the nodes around each socket
			local sockNode
			for _, n in pairs(build.spec.nodes) do if n.type == "Socket" and build.itemsTab.sockets[n.id] then sockNode = n; break end end
			need(type(data.jewelRadius) == "table" and data.jewelRadius[1] and data.jewelRadius[1].label, "data.jewelRadius labels")
			need(sockNode and type(sockNode.nodesInRadius or (build.spec.tree.nodes[sockNode.id] or {}).nodesInRadius) == "table", "socket.nodesInRadius")
			-- weapon sets: per-set point counts, set paths, the item set's switch
			local okW, wsr = pcall(function() return { select(5, build.spec:CountAllocNodes()) } end)
			need(okW and type(wsr[1]) == "number" and type(wsr[2]) == "number", "spec:CountAllocNodes weapon set counts")
			need(type(build.maxWeaponSets) == "number", "build.maxWeaponSets")
			need(type(build.spec.GetAllocationPath) == "function" and build.spec.allocMode ~= nil, "spec:GetAllocationPath and spec.allocMode")
			need(build.itemsTab.activeItemSet and (build.itemsTab.activeItemSet.weaponSet or 1) == 1 and Sets.active() == 1
				and (type(build.itemsTab.GetWeaponSetCount) ~= "function" or build.itemsTab.activeItemSet.weaponSet == 1), "item set weaponSet (the weapon set in use)")
			need(build.itemsTab.activeItemSet and build.itemsTab.slots["Weapon 1 Swap"] and build.itemsTab.slots["Weapon 1 Swap"].weaponSet == 2, "item set weapon swap slots")
			local okR, rr = pcall(function() return newItem("Rarity: RARE\nTest Helm\nRusted Greathelm\nSockets: S") end)
			-- Damage per second of average-hit and channel-release skills, parts and stages, the conversion of an old tree
			local calcs = build.calcsTab.calcs
			need(type(calcs) == "table" and calcs.skillWrapped ~= nil and calcs.skillWrapped == calcs.offence, "calcs.offence reached through LoadModule (damage per second of average-hit skills)")
			local blast, ball = data.skills.FlameblastPlayer, data.skills.FireballPlayer
			need(blast and type(blast.preDamageFunc) == "function", "grantedEffect.preDamageFunc (channelled skills that deal their damage at the release)")
			need(ball and type(ball.statSets) == "table" and #ball.statSets > 1 and type(ball.statSets[1].label) == "string", "grantedEffect.statSets labels (the part of a skill PoB computes)")
			need(build.treeTab and type(build.treeTab.ConvertToVersion) == "function", "treeTab:ConvertToVersion (an old tree converted)")
			need(okR and rr and type(rr.runes) == "table" and rr.itemSocketCount == 1 and type(rr.UpdateRunes) == "function", "item.runes, itemSocketCount and item:UpdateRunes")
			-- gear_score trade_search: trade ids in PoB's mod data, resistances read from an item's mods
			need(data.itemMods and data.itemMods.Item and data.itemMods.Item.Strength1 and type(data.itemMods.Item.Strength1.tradeHashes) == "table", "item mods' tradeHashes (trade stat ids)")
			local okT, tr = pcall(function() return newItem("Rarity: RARE\nTest Ring\nRuby Ring\n+30% to Fire Resistance\n+10% to all Elemental Resistances") end)
			local fireMods = 0
			for _, m in ipairs(okT and tr and (tr.modList or (tr.slotModList and tr.slotModList[1])) or {}) do if m.name == "FireResist" or m.name == "ElementalResist" then fireMods = fireMods + 1 end end
			need(fireMods >= 2, "item.modList with FireResist / ElementalResist mods")
			need(build.calcsTab.mainOutput.MissingFireResist ~= nil and build.calcsTab.mainOutput.FireResistOverCap ~= nil, "output MissingFireResist / FireResistOverCap")
			need(okU and u and u.explicitModLines and u.explicitModLines[1] and u.explicitModLines[1].extra == nil and u.explicitModLines[2] and u.explicitModLines[2].extra ~= nil and type(u.runeModLines) == "table" and type(u.implicitModLines) == "table" and type(u.enchantModLines) == "table", "item mod lines: 'extra' marks a line PoB cannot read")
		end
		need(build.spec and type(build.spec.allocNodes) == "table", "spec.allocNodes")
		need(build.spec and type(build.spec.CreateUndoState) == "function" and type(build.spec.RestoreUndoState) == "function", "spec:CreateUndoState/RestoreUndoState")
		need(build.calcsTab.calcs and type(build.calcsTab.calcs.buildOutput) == "function", "calcs.buildOutput (Calcs tab pass)")
		need(build.calcsTab.calcs and type(build.calcsTab.calcs.initEnv) == "function" and type(build.calcsTab.calcs.perform) == "function", "calcs.initEnv and calcs.perform (what_if why)")
		need(build.calcsTab.input and build.calcsTab.input.skill_number ~= nil, "calcsTab.input.skill_number")
		need(pcall(require, "Modules.CalcSections"), "Modules.CalcSections")
		local env = build.calcsTab.mainEnv
		need(env and env.player and env.player.modDB and type(env.player.modDB.Tabulate) == "function", "modDB:Tabulate")
		need(env and env.player and env.player.modDB and type(env.player.modDB.Flag) == "function" and type(env.player.modDB.More) == "function"
			and type(env.player.modDB.mods) == "table", "modDB:Flag / More / mods (what_if why)")
		need(env and env.player and type(env.player.activeSkillList) == "table", "player.activeSkillList (effective gem levels)")
		local nodeMods = false
		for _, n in pairs(build.spec and build.spec.nodes or {}) do if type(n.modList) == "table" and #n.modList > 0 then nodeMods = true; break end end
		need(nodeMods, "passive node modList (node conditions)")
		need(build.configTab.modList and build.configTab.enemyModList, "configTab.modList / enemyModList (node conditions)")
		need(build.spec and type(build.spec.CountAllocNodes) == "function" and type(build.acts) == "table" and build.maxActs, "spec:CountAllocNodes / build.acts (point budget)")
		do
			-- Crafted lines keep their range and roll: the affix split reads them through itemLib.applyRange
			local ok, it = pcall(newItem, "Rarity: RARE\nX\nIron Ring\n{range:0.5}+(10-20) to maximum Life")
			local e = ok and it and it.explicitModLines and it.explicitModLines[1]
			need(e and e.range == 0.5 and e.line:find("%(10%-20%)"), "explicitModLines range/line (affix split)")
		end
		need(build.calcsTab.mainEnv and type(build.calcsTab.mainEnv.itemWarnings) == "table" and build.mainSocketGroup ~= nil, "mainEnv.itemWarnings (gem group count) / build.mainSocketGroup")
		need(build.spec and type(build.spec.SwitchAttributeNode) == "function" and type(build.spec.BuildAllDependsAndPaths) == "function", "spec:SwitchAttributeNode / BuildAllDependsAndPaths")
		need(type(data) == "table" and data.itemMods and data.itemMods.Runes, "data.itemMods.Runes (typed rune lines)")
		need(type(data) == "table" and type(data.essences) == "table" and (function() for _, e in pairs(data.essences) do return type(e.mods) == "table" end end)(), "data.essences[...].mods (essence lines in trade sums)")
		need(type(data) == "table" and data.itemMods and type(data.itemMods.Desecrated) == "table" and type(data.itemMods.Exclusive) == "table", "data.itemMods.Desecrated / Exclusive (desecrated and essence lines)")
		-- PoB 0.24+ data marks the soul cores worn once at most (none in 0.23)
		local atziri = type(data) == "table" and data.itemMods and data.itemMods.Runes and data.itemMods.Runes["Atziri's Soul Core of Vitality"]
		if atziri then need((function() for _, m in pairs(atziri) do if type(m) == "table" and tonumber(m.limit) then return true end end end)(), "rune mods' limit (Limited to: N)") end
		need(type(data) == "table" and type(data.itemBases) == "table" and (function()
			for _, b in pairs(data.itemBases) do if type(b.implicit) == "string" and b.implicit ~= "" then return true end end
		end)(), "itemBases[...].implicit (a base's implicit lines, for trade links)")
		need(type(data) == "table" and type(data.uniques) == "table" and type(data.itemBases) == "table", "data.uniques / data.itemBases")
		need(type(itemLib) == "table" and type(itemLib.applyRange) == "function", "itemLib.applyRange")
		local anyBase = type(data) == "table" and data.itemBases and next(baseIndex())
		local okItem, item = pcall(newItem, "Rarity: RARE\nCheck\n" .. tostring(anyBase), "RARE")
		need(okItem and item and item.base and type(item.BuildRaw) == "function" and type(item.GetModSpawnWeight) == "function" and item.affixes, "Item constructor / affixes")
		need(okItem and item and type(item.UpdateRunes) == "function", "Item:UpdateRunes")
		need(type(build.itemsTab.sockets) == "table", "itemsTab.sockets (jewel sockets)")
		-- Exact tree search and leveling plan
		need(build.spec and type(build.spec.ReplaceNode) == "function" and type(build.spec.DeallocSingleNode) == "function" and type(build.spec.hashOverrides) == "table", "spec:ReplaceNode / DeallocSingleNode / hashOverrides")
		local classStart = false
		for _, n in pairs(build.spec and build.spec.nodes or {}) do if n.type == "ClassStart" and type(n.linked) == "table" then classStart = true; break end end
		need(classStart, "ClassStart nodes and node.linked (tree paths)")
		need(build.calcsTab.mainOutput and type(build.calcsTab.mainOutput.FireResistTotal) == "number", "output.FireResistTotal (uncapped resistance)")
		need(type(data) == "table" and type(data.goldRespecPrices) == "table", "data.goldRespecPrices")
		need(type(data) == "table" and type(data.questRewards) == "table" or #Quest.latest() > 0, "quest rewards (data.questRewards, or nodes with isQuestReward on the tree)")
		for _, q in ipairs(Quest.nodes()) do
			if q.options then need(type(build.spec.SwitchVariantNode) == "function" and q.options[1].effectId ~= nil, "spec:SwitchVariantNode and node.options (a quest reward to choose)"); break end
		end
		need(pcall(LoadModule, "Data/TradeSiteStats"), "Data/TradeSiteStats (lines of the trade site)")
		local maul = baseByName("Grand Maul") or baseByName("Morning Star")
		need(maul and type(maul.socketLimit) == "number", "base.socketLimit (rune sockets of a listing)")
		need(type(data) == "table" and type(data.gameConstants) == "table" and type(data.characterConstants) == "table" and type(data.monsterConstants) == "table" and type(data.misc) == "table", "data.gameConstants / characterConstants / monsterConstants / misc")
		if build.calcsTab and build.calcsTab.GetMiscCalculator then
			local calcFunc = miscCalc()
			need(type(calcFunc) == "function" and pcall(calcFunc, {}), "misc calculator call")
		end
	end
	buildName = nil
	return { compatible = #missing == 0, missing = missing, pob_version = launch and launch.versionNumber }
end

function M.status()
	return {
		pob_version = launch and launch.versionNumber, tree_version = build and build.spec and build.spec.treeVersion,
		build_loaded = buildName,
	}
end

-- The build's passive tree is of an older game version than PoB's newest: PoB still computes it, the game does not have it
local function oldTree()
	local v = build.spec and build.spec.treeVersion
	if not v or type(latestTreeVersion) ~= "string" or v:match("^%d+_%d+") == latestTreeVersion:match("^%d+_%d+") then return nil end
	local now = latestTreeVersion:gsub("_", ".")
	return string.format("This build uses the passive tree of game version %s; the game is on %s. Passives have moved or changed since, so the numbers are those of the old tree, and a plan made on it may not exist in the game. Tell the player first, and offer to convert it: pob_apply {\"convert_tree\": true} does what PoB's \"Convert to %s\" button does, lists the passives lost or changed, and pob_undo takes it back.",
		(v:gsub("_", ".")), now, latestTreeVersion) ..
		(not data.questRewards and #Quest.nodes() == 0 and " Until then this PoB counts no quest reward for this build (it has them on the new tree only): resistances, Life and Spirit read lower than the character's, and the conversion puts them back." or "")
end

-- Items of the build that PoB drops while loading, without a word: it does not know their base (renamed or removed since)
function Skill.droppedItems(xml)
	local set = xml:match('<Items[^>]-activeItemSet="(%d+)"')
	local slotOf = {}
	for tag, body in xml:gmatch("(<ItemSet%f[%s][^>]*>)(.-)</ItemSet>") do
		if not set or tag:match('%sid="(%d+)"') == set then
			for slot in body:gmatch("<Slot%f[%s][^>]*>") do
				local id = slot:match('itemId="(%d+)"')
				if id and id ~= "0" then slotOf[id] = slot:match('%sname="([^"]+)"') end
			end
		end
	end
	local worn, bag = {}, 0
	for id, text in xml:gmatch('<Item%f[%s][^>]-%sid="(%d+)"[^>]*>(.-)</Item>') do
		if text:match("Rarity: ") and not build.itemsTab.items[tonumber(id)] then
			if slotOf[id] then
				local title, base = text:match("Rarity: [^\r\n]*%s*([^\r\n]+)[\r\n]+%s*([^\r\n]*)")
				local name = (title or "?"):gsub("&apos;", "'")
				if base and base ~= "" and not base:match("^[%w ]+: ") then name = name .. ", " .. base:gsub("&apos;", "'") end
				worn[#worn + 1] = slotOf[id] .. ": " .. name
			else bag = bag + 1 end
		end
	end
	table.sort(worn)
	return worn, bag
end
-- The numbers the player's PoB wrote in the build when it was saved, against the ones computed here: the same, or why not
function Skill.savedNumbers(xml, summary)
	local saved = {}
	for tag in xml:gmatch("<PlayerStat%f[%s][^>]*>") do
		local k, v = tag:match('stat="([^"]+)"'), tonumber(tag:match('value="([^"]+)"'))
		if k and v then saved[k] = v end
	end
	local o = build.calcsTab.mainOutput
	if #Skill.inBuild(o).release > 0 or o.PerSecondAverage then
		-- PoB's own numbers, without what this server corrects
		local full = (o.FullDPS or 0) > 0
		Skill.on = false
		local ok, raw = pcall(function() return miscCalc()({}, full) end)
		Skill.on = true
		if ok and type(raw) == "table" then o = raw end
	end
	local same, differ = {}, {}
	-- Damage differs on purpose when this bridge completes the data of a skill (filledInBuild): the summary says so already
	for _, k in ipairs(#filledInBuild() > 0 and { "Life", "EnergyShield", "TotalEHP" } or { "Life", "EnergyShield", "TotalEHP", "AverageDamage", "TotalDPS", "FullDPS" }) do
		local a, b = saved[k], tonumber(o[k])
		-- A few points of damage (a main skill that deals none) say nothing
		if a and b and math.max(math.abs(a), math.abs(b)) >= 100 then
			if math.abs(a - b) <= 0.01 * math.max(math.abs(a), math.abs(b)) then same[#same + 1] = k
			else differ[#differ + 1] = string.format("%s %.0f, now %.0f%s", k, a, b, a ~= 0 and string.format(" (%+.0f%%)", (b - a) / math.abs(a) * 100) or "") end
		end
	end
	local at = oldTree() and 2 or 1
	if #differ > 0 then
		table.insert(summary.checks, at, string.format("Saved in this build by the PoB that made it: %s with PoB %s. The save usually comes from an older PoB. If the player's own PoB, up to date, shows other numbers than here, trust it and tell them.",
			table.concat(differ, "; "), tostring(launch and launch.versionNumber)))
	elseif #same > 0 then summary.saved_numbers = "Same as those saved in the build by the player's PoB: " .. table.concat(same, ", ") end
	local worn = Skill.droppedItems(xml)
	if #worn > 0 then
		table.insert(summary.checks, 1, "PoB dropped worn items while loading, because it does not know their base (the game renamed or removed it): " .. table.concat(worn, "; ") ..
			". Every number here is the build WITHOUT them: say it first. To put them back, the player copies each item in game (Ctrl+C), or gives its text with today's base name: pob_apply equip.")
	end
	return summary
end

function M.load_xml(a)
	-- The active tree comes from a game version this PoB does not know: say so instead of failing inside PoB
	local active = tonumber(a.xml:match("<Tree%f[%s][^>]-activeSpec=\"(%d+)\"")) or 1
	local n = 0
	for spec in a.xml:gmatch("<Spec%f[%s][^>]*>") do
		n = n + 1
		local v = spec:match("treeVersion=\"([%w_]+)\"")
		if n == active and v and type(treeVersions) == "table" and not treeVersions[v] then
			error(string.format("This build uses the passive tree of game version %s, which this Path of Building (%s) does not know yet.", v:gsub("_", "."), tostring(launch and launch.versionNumber)), 0)
		end
	end
	loadBuildFromXML(a.xml, a.name or "build")
	if not build.spec then error("PoB could not load this build", 0) end
	buildName = a.name or "build"
	Quest.restore()
	local summary = M.summary()
	summary.checks = summary.checks or {}
	local ok, with = pcall(Skill.savedNumbers, a.xml, summary)
	return ok and with or summary
end

function M.new_build(a)
	newBuild()
	buildName = a.name or "new build"
	if a.class then
		local id
		for cid, c in pairs(build.spec.tree.classes) do if c.name:lower() == a.class:lower() then id = cid end end
		if not id then
			local names = {}
			for _, c in pairs(build.spec.tree.classes) do names[#names + 1] = c.name end
			table.sort(names)
			error("Unknown class " .. a.class .. ". Classes in this PoB: " .. table.concat(names, ", "), 0)
		end
		build.spec:SelectClass(id)
		if a.ascendancy then
			local found
			for aid, asc in pairs(build.spec.tree.classes[id].classes or {}) do
				if asc.name:lower() == a.ascendancy:lower() then found = aid end
			end
			if not found then
				local names = {}
				for _, asc in pairs(build.spec.tree.classes[id].classes or {}) do if asc.name ~= "None" then names[#names + 1] = asc.name end end
				table.sort(names)
				error("Unknown ascendancy " .. a.ascendancy .. " for " .. a.class .. ". Its ascendancies in this PoB: " .. table.concat(names, ", "), 0)
			end
			build.spec:SelectAscendClass(found)
		end
		build.spec:AddUndoState()
	end
	if a.level then build.characterLevel = math.max(1, math.min(100, a.level)); build.characterLevelAutoMode = false end
	recalc()
	Quest.restore()
	return M.summary()
end

