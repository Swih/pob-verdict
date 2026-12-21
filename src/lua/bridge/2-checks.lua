-- Bridge, after the summary (2-build). What an analyst checks before trusting a build's numbers: does PoB count the
-- skill that kills, which conditions the build is made for are off, what overdraws Spirit, which rewards are unticked.
do
	local function pct(v, base) return base ~= 0 and (v - base) / math.abs(base) * 100 or 0 end

	-- The skills of the build PoB sees damage in, strongest first (per second, and per use)
	function Skill.dealers(limit)
		local rows, calls, seen = {}, 0, {}
		for gi, g in ipairs(build.skillsTab.socketGroupList) do
			for ai, sk in ipairs(g.enabled ~= false and g.displaySkillList or {}) do
				if ai <= 3 and calls < 30 then
					calls = calls + 1
					local ok, env = pcall(calcsEnvFor, gi, ai)
					local out = ok and env and env.player and env.player.output
					-- An attack keeps its hit per weapon
					local dps, hit = out and tonumber(out.CombinedDPS) or 0, out and tonumber(out.AverageHit) or 0
					if hit == 0 and out then for _, hand in ipairs({ "MainHand", "OffHand" }) do hit = math.max(hit, type(out[hand]) == "table" and tonumber(out[hand].AverageHit) or 0) end end
					local label = skillLabel(sk)
					if not label:find("%w") then label = "unnamed skill of group " .. gi .. " (" .. tostring(sk.activeEffect and sk.activeEffect.grantedEffect and sk.activeEffect.grantedEffect.id) .. ")" end
					if (dps > 0 or hit > 0) and not seen[label] then
						seen[label] = true
						rows[#rows + 1] = { skill = label, group = gi, active_skill = ai > 1 and ai or nil, dps = num(dps), average_hit = num(hit), from_item_or_tree = g.source and true or nil }
					end
				end
			end
		end
		table.sort(rows, function(x, y) if x.dps ~= y.dps then return x.dps > y.dps end return x.average_hit > y.average_hit end)
		-- What deals next to nothing beside the strongest (a buff that also hits) is no candidate
		local best, bestHit = rows[1] and rows[1].dps or 0, 0
		for _, r in ipairs(rows) do bestHit = math.max(bestHit, r.average_hit) end
		for i = #rows, 1, -1 do if i > (limit or 5) or (rows[i].dps < best / 200 and rows[i].average_hit < bestHit / 200) then table.remove(rows, i) end end
		return rows
	end

	-- The main skill deals nothing in PoB: every damage ranking on this build would be about nothing
	function Skill.zeroDamage(o)
		if (tonumber(o.FullDPS) or 0) > 0 or (tonumber(o.CombinedDPS) or 0) > 0 or (tonumber(o.AverageHit) or 0) > 0 then return nil end
		local env = build.calcsTab.mainEnv
		local ms = env and env.player and env.player.mainSkill
		if not ms then return nil end
		local dealers = Skill.dealers(5)
		local list = {}
		for i, d in ipairs(dealers) do
			list[i] = string.format("%s (group %d%s: %s DPS, %s per hit%s)", d.skill, d.group, d.active_skill and (", active_skill " .. d.active_skill) or "", tostring(d.dps), tostring(d.average_hit), d.from_item_or_tree and ", from an item or the tree" or "")
		end
		return string.format("PoB counts 0 damage for the main skill (%s%s), so no damage ranking means anything yet. %s. Ask the player which skill kills. If it is one of these, make it the main skill (pob_apply main_skill, main_active_skill). " ..
			"If PoB cannot compute it (a triggered or very new skill), use one of these that hits with the same weapon as a stand-in, with the real skill's supports, compare damage per hit (objective AverageHit or DamagePerUse), judge cooldown and area apart, and say it is a stand-in.",
			skillLabel(ms), ms.disableReason and (": " .. strip(ms.disableReason)) or "", #list > 0 and ("Skills of this build PoB does count: " .. table.concat(list, "; ")) or "It counts no damage for any other skill of the build either"), dealers
	end

	-- Conditions the build's own modifiers ask for and the config leaves off, each measured alone
	function Skill.conditionsOff(o, seconds)
		local env = build.calcsTab.mainEnv
		local actor = env and env.player
		if not (actor and actor.modDB and actor.modDB.mods) then return nil end
		local found, order = {}, {}
		local function read(mod)
			local tagged = false
			for _, tag in ipairs(type(mod) == "table" and mod or {}) do
				if type(tag) == "table" and (tag.type == "Condition" or tag.type == "ActorCondition" or tag.type == "Multiplier" or tag.type == "MultiplierThreshold") then tagged = true end
			end
			if not tagged then return end
			for _, c in ipairs(modConditions({ mod }) or {}) do
				-- Options to switch on only: distances have their own check, and "not while X" already counts
				if c.option and not c.met and c.option ~= "enemyDistance" and (c.charges or c.needs == true) then
					if not found[c.option] then found[c.option] = { option = c.option, charges = c.charges, from = {}, seen = {}, n = 0 }; order[#order + 1] = c.option end
					local f, _, name = found[c.option], modSourceName(mod)
					f.n = f.n + 1
					name = name and strip(name)
					-- "0% Amulet Bonus Effect" and a bare node id say nothing to the player
					if name and (name:find("Bonus Effect$") or name:find("^Tree:%d+$")) then name = nil end
					if name and not f.seen[name] and #f.from < 4 then f.seen[name] = true; f.from[#f.from + 1] = name end
				end
			end
		end
		for _, list in pairs(actor.modDB.mods) do for _, mod in ipairs(list) do read(mod) end end
		for _, mod in ipairs(actor.mainSkill and actor.mainSkill.skillModList or {}) do read(mod) end
		table.sort(order, function(x, y) if found[x].n ~= found[y].n then return found[x].n > found[y].n end return x < y end)
		local full = (o.FullDPS or 0) > 0
		local metric, rows, t0 = full and "FullDPS" or "CombinedDPS", {}, os.clock()
		for i, option in ipairs(order) do
			if i > 24 or os.clock() - t0 > (seconds or 2) then break end
			local okT, vd = pcall(findVar, option)
			if okT and vd.type == "check" then
				local ok, out = pcall(withTemp, { [option] = true }, nil, function() return miscCalc()({}, full) end)
				if ok and type(out) == "table" then
					local d, e = pct(tonumber(out[metric]) or 0, tonumber(o[metric]) or 0), pct(tonumber(out.TotalEHP) or 0, tonumber(o.TotalEHP) or 0)
					-- What only costs, from the game's own rules ("you are Frozen"), is no option of the build
					local own = false
					if #found[option].from == 0 then own = true end
					for _, f in ipairs(found[option].from) do if f ~= "Base" then own = true end end
					if (own or d > 0 or e > 0) and (math.abs(d) >= 1 or math.abs(e) >= 1) then
						table.sort(found[option].from)
						rows[#rows + 1] = { option = option, means = strip(tostring(vd.label or option)):gsub("[:?]%s*$", ""), dps_pct = num(d), ehp_pct = num(e), from = #found[option].from > 0 and found[option].from or nil }
					end
				end
			end
		end
		table.sort(rows, function(x, y)
			local a, b = math.max(math.abs(x.dps_pct), math.abs(x.ehp_pct)), math.max(math.abs(y.dps_pct), math.abs(y.ehp_pct))
			if a ~= b then return a > b end
			return x.option < y.option
		end)
		while #rows > 10 do table.remove(rows) end
		return #rows > 0 and rows or nil
	end

	-- Spirit under zero: what reserves it, so that the player can say which one is not on or costs less in game
	function Skill.spirit(o)
		local free = tonumber(o.SpiritUnreserved)
		if not free or free >= 0 then return nil end
		local rows, total = {}, 0
		local env = build.calcsTab.mainEnv
		for _, sk in ipairs(env and env.player and env.player.activeSkillList or {}) do
			local v = tonumber(sk.skillData and sk.skillData.SpiritReservedBase) or 0
			if v > 0 then rows[#rows + 1] = { name = skillLabel(sk), v = v }; total = total + v end
		end
		if #rows == 0 then return nil end
		table.sort(rows, function(x, y) if x.v ~= y.v then return x.v > y.v end return x.name < y.name end)
		local list = {}
		for i, r in ipairs(rows) do list[i] = string.format("%s %g", r.name, r.v) end
		return string.format("PoB has the build %d Spirit short: %d reserved for %d. Reserved: %s. The game would not allow it, so something differs: a skill that is off or on the other weapon set, or one that costs less in game than PoB counts (an item that makes some skills free). Ask the player; turn off in PoB what is not on (pob_what_if gems enabled false measures it) before judging Spirit.",
			-free, total, tonumber(o.Spirit) or 0, table.concat(list, ", "))
	end

	-- An affinity (Pale Sovereign's Demand) counts the worn items that have a modifier of its tag. The tags come with an
	-- import by PoB 0.27: an older file, or an item pasted as text, has none, and the affinity then gives nothing
	function Skill.affinities(always)
		if type(data.affinities) ~= "table" then return nil end
		local worn, tagged, has = 0, 0, always
		for _, e in ipairs(equippedItems()) do
			local tags = false
			for _, ml in ipairs(e.item.explicitModLines or {}) do
				if #(ml.modTags or {}) > 0 then tags = true end
				if e.active ~= false and strip(ml.line):find("^Grants .+ Affinity$") then has = true end
			end
			if e.item.rarity == "RARE" or e.item.rarity == "MAGIC" then worn = worn + 1; if tags then tagged = tagged + 1 end end
		end
		if not has or worn == 0 or tagged >= worn / 2 then return nil end
		return string.format("Affinities count for nothing here: PoB gives their bonuses by the tags of the modifiers on the worn items, and %d of the %d magic and rare items of this build have none (a file from before PoB 0.27, or items pasted as text). Ask the player to import the character again in Path of Building before judging the affinity jewel.", worn - tagged, worn)
	end

	-- Permanent quest rewards left unticked: a flat loss PoB counts on every number
	function Skill.quests()
		local off, level = {}, build.characterLevel or 1
		local onTree = Quest.nodes()
		for _, q in ipairs(onTree) do
			if level >= 65 and not build.spec.allocNodes[q.id] then off[#off + 1] = string.format("%s%s (%s)", q.from and (q.from[1] .. ", " .. q.from[2] .. ": ") or "", q.name, q.options and "a choice not made" or q.reward) end
		end
		local areas = {}
		for _, q in ipairs(data.questRewards or {}) do areas["quest" .. tostring(q.Description) .. tostring(q.Area) .. tostring(q.Info)] = q end
		for _, vd in ipairs(configVars()) do
			local q = type(vd.var) == "string" and areas[vd.var]
			if q and level >= 65 and level >= (tonumber(q.AreaLevel) or 0) then
				local v = configValue(vd)
				if vd.type == "check" and v == false then off[#off + 1] = string.format("%s, %s (%s)", tostring(q.Description), tostring(q.Area), strip(tostring(q.Stat)):gsub("%s*\n%s*", ", "))
				elseif vd.type == "list" and v == "None" then off[#off + 1] = string.format("%s, %s (a choice not made)", tostring(q.Description), tostring(q.Area)) end
			end
		end
		if #off == 0 then return nil end
		local more = #off > 6 and string.format(" and %d more", #off - 6) or ""
		while #off > 6 do table.remove(off) end
		return "Quest rewards not counted for this character: " .. table.concat(off, "; ") .. more .. ". Ask the player whether they have them (level " .. level .. "), then " ..
			(#onTree > 0 and "take them on the tree (pob_search_tree finds them by name, pob_apply allocate: they cost no point)." or "tick them in PoB's Configuration (pob_config query \"quest\").")
	end
end
