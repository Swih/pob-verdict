-- Weighted trade searches. The trade site can add up the lines of an item, each multiplied by a weight, and filter on
-- that sum. Here a weight is what one point of the line gives this build in % (computed in PoB), so the sum the site
-- shows on a listing is close to the gain itself, and the player can raise the minimum by hand.
-- Nothing here contacts the site: the result is the query, the server turns it into a link the player opens.
do
	-- Bases in PoB's data that the game does not have yet: the trade site does not know their names (its own item list,
	-- December 2026) and refuses a search for them
	local NOT_IN_GAME = {}
	for name in ("Golden Hoop,Golden Obi,Golden Blade,Ethereal Blade,Greatbow,Double Limb Bow,Cumbrous Crossbow,Dedalian Crossbow,Esoteric Crossbow,Runeforged Sturdy Crossbow," ..
		"Runeforged Bombard Crossbow,Lumen Mace,Greatmace,Precise Greathammer,Anima Quarterstaff,Graceful Quarterstaff,Roaring Talisman,Wingbeat Talisman,Condemned Talisman," ..
		"Crude Claw,Pict Claw,Wolfbone Claw,Forked Claw,Plated Claw,Edged Claw,Arced Claw,Hooked Claw,Razorglass Claw,Sharktooth Claw,Armoured Claw,Piercing Claw,Talon Claw"):gmatch("[^,]+") do NOT_IN_GAME[name] = true end
	-- Weapons that hit: their damage lines multiply the base's own damage, so a sum holds for one base (other_bases)
	local function martial(item) return item.base ~= nil and item.base.weapon ~= nil end

	-- The site refuses a query above 200 points: 54 for a weighted group, 4 per stat filter, 3 per property filter (PoB's own figures)
	local BUDGET, PER_STAT, PER_FILTER = 200 - 54 - 8, 4, 3
	local MAX_WEIGHTS = 28

	-- An id the site does not know makes it refuse the whole search
	local function siteKnows(id) local k = Trade.siteStats(); return not k or k[id] ~= nil end

	-- What the site reads on a line: the number, or the average of the two in "Adds # to #"
	local function siteValue(line)
		local n = lineNums(line)
		if #n == 1 then return n[1] elseif #n == 2 and line:find("%d+ to %d+") then return (n[1] + n[2]) / 2 end
		return nil
	end
	local function round(v, digits)
		if v == 0 then return 0 end
		local p = 10 ^ (digits - 1 - math.floor(math.log(math.abs(v)) / math.log(10)))
		return math.floor(v * p + 0.5) / p
	end
	local function shown(text) return (strip(text):gsub("%s+", " ")) end
	-- PoB keeps the charms in use active all the time; in game one lasts a few seconds: those lines would be overpaid
	local function leftOut(line) return line:find("active Charm") ~= nil end
	-- Lines the player has no use for, by text: attack speed for someone who fires one shot and waits
	local function ignored(line, list)
		for _, t in ipairs(list or {}) do if strip(line):lower():find(t:lower(), 1, true) then return true end end
		return false
	end
	-- The condition in a line's text: PoB counts it when the config says so, the player knows if it holds
	local function condition(line)
		for _, p in ipairs({ " while .+$", " if you.+$", " during .+$", " when .+$", " against .+$", " for each .+$", " per .+$", " to .+ within .+$" }) do
			local c = line:match(p)
			if c then return (c:gsub("^ ", "")) end
		end
	end

	-- Rune sockets an ordinary rare of this base can have: PoB's limit counts the one a corruption adds and the one of
	-- an exceptional base (one-handed weapons and small armour 1, body armour and two-handed weapons 2)
	function Trade.sockets(base) return base and base.socketLimit and math.max(0, base.socketLimit - 2) or nil end
	function Trade.setRunes(item, names)
		item.sockets, item.itemSocketCount, item.runes = {}, #names, {}
		for k, name in ipairs(names) do item.sockets[k] = { group = 0 }; item.runes[k] = name end
		if type(item.UpdateRunes) == "function" then item:UpdateRunes() end
		item:BuildAndParseRaw()
		return item
	end
	-- The runes of the current item that go on one with n sockets: those that give the most when it cannot take them all
	function Trade.runesFor(ctx, slotName, cur, n)
		local all = {}
		for k = 1, (cur and cur.itemSocketCount or 0) do
			local r = cur.runes and cur.runes[k]
			if r and r ~= "None" then all[#all + 1] = { name = r, k = k } end
		end
		if n and #all > n then
			local raw = cur:BuildRaw()
			for _, r in ipairs(all) do
				local ok, v = pcall(ctx.evaluate, { { item = withRune(raw, r.k, "None"), slot = slotName } })
				r.left, r.needed = ok and v.objective_value or 0, ok and not v.ok
			end
			-- First the runes a constraint rests on (a resistance at its cap), then the ones the objective loses most without
			table.sort(all, function(x, y)
				if x.needed ~= y.needed then return x.needed end
				if x.left ~= y.left then return x.left < y.left end
				return x.k < y.k
			end)
			while #all > n do table.remove(all) end
		end
		local names = {}
		for i, r in ipairs(all) do names[i] = r.name end
		return names
	end

	-- A base with nothing on it but its implicit, as the reference every line is measured on. The runes and the anoint
	-- of the current item go on it: the player puts them on the new item too.
	local function blankRaw(blank, radius, cur, ctx, slotName)
		local lines = { "Rarity: RARE", "Test Item", blank.baseName }
		local imp = {}
		if cur and cur.type == blank.type and cur.type ~= "Jewel" then
			for line in cur:BuildRaw():gmatch("[^\n]+") do
				if line:find("^Sockets: ") or line:find("^Rune: ") then lines[#lines + 1] = line
				-- The anoint, not a corruption: that one stays on the old item
				elseif line:find("^{enchant}") and (line:find("{rune}", 1, true) or line:find("Allocates ", 1, true)) then imp[#imp + 1] = line end
			end
		end
		if radius then lines[#lines + 1] = "Radius: Small" end
		for line in tostring(blank.base.implicit or ""):gmatch("[^\n]+") do imp[#imp + 1] = itemLib.applyRange(line, 0.5) end
		lines[#lines + 1] = "Implicits: " .. #imp
		for _, l in ipairs(imp) do lines[#lines + 1] = l end
		if radius and radius ~= "Small" then lines[#lines + 1] = "Upgrades Radius to " .. radius end
		local item, room = newItem(table.concat(lines, "\n"), "RARE"), Trade.sockets(blank.base)
		-- An ordinary rare has fewer sockets than a unique, a corrupted or an exceptional item
		if room and (item.itemSocketCount or 0) > room then
			local key = slotName .. ":" .. room
			ctx.kept = ctx.kept or {}
			ctx.kept[key] = ctx.kept[key] or Trade.runesFor(ctx, slotName, cur, room)
			Trade.setRunes(item, ctx.kept[key])
		end
		return item:BuildRaw()
	end

	-- The tier of an affix on a rare one can find and pay: the best one an item of three quarters of the level can have
	-- (61 for 82). The tiers above need the highest item levels, and four of them on one item is a near-perfect item.
	local function commonTier(item, mod, ilvl)
		local best
		for _, m in pairs(item.affixes or {}) do
			if m.type == mod.type and m.group == mod.group and (m.level or 0) <= ilvl * 0.75 and (not best or (m.level or 0) > (best.level or 0)) and item:GetModSpawnWeight(m) > 0 then best = m end
		end
		return best
	end
	-- Affixes PoB gives no spawn weight that a rare still gets: from an essence (its mod for this item type, as PoB's
	-- crafting list has it), or as its one desecrated line (Ulaman, Amanamu, Kurgal). Best tier per group.
	function Trade.special(item, ilvl)
		local groups, list = {}, {}
		local function add(id, mod, source)
			if type(mod) == "table" and (mod.type == "Prefix" or mod.type == "Suffix") and (mod.level or 0) <= ilvl then
				local k = mod.type .. ":" .. tostring(mod.group)
				if not groups[k] or (mod.level or 0) > (groups[k].mod.level or 0) then groups[k] = { id = id, mod = mod, source = source } end
			end
		end
		local kind = (item.type == "Staff" and item.base.subType) or item.type
		for _, e in pairs(data.essences or {}) do
			local id = type(e.mods) == "table" and e.mods[kind]
			local mod = id and ((item.affixes or {})[id] or (data.itemMods.Exclusive or {})[id])
			if mod and mod.weightKey and item:GetModSpawnWeight(mod) == 0 then add(id, mod, "essence") end
		end
		for id, mod in pairs(data.itemMods.Desecrated or {}) do
			local tagged = false
			for _, t in ipairs(mod.modTags or {}) do if t == "ulaman_mod" or t == "amanamu_mod" or t == "kurgal_mod" then tagged = true end end
			if tagged and mod.weightKey and item:GetModSpawnWeight(mod) > 0 then add(id, mod, "desecrated") end
		end
		for _, g in pairs(groups) do list[#list + 1] = g end
		table.sort(list, function(x, y) return x.id < y.id end)
		return list
	end
	-- The affixes of the base (best tier of each group) and the trade stats they carry. Two affixes can carry the same
	-- stat (a hybrid and a pure one): the site adds them up, so a stat has one weight, measured on its highest line.
	-- Wands, staves and sceptres of one kind do not share the same affixes (a Withered Wand has no fire spell line): the
	-- link covers them all, so their affixes are put together.
	local function pool(blank, ilvl, oneBase, ignore)
		local affixes, stats, out, unwanted = {}, {}, {}, {}
		local groups = affixTiers(blank, ilvl)
		if not oneBase and not martial(blank) and Trade.categoryOf(blank):find("^weapon") then
			local byGroup, merged = {}, {}
			local function add(list, item) for _, g in ipairs(list) do
				local k = g.mod.type .. ":" .. tostring(g.mod.group)
				if not byGroup[k] or (g.mod.level or 0) > (byGroup[k].mod.level or 0) then g.item = item; byGroup[k] = g end
			end end
			add(groups, blank)
			for key, b in pairs(data.itemBases) do
				local name = b.name or key
				if b.type == blank.type and b.subType == blank.base.subType and not b.hidden and not NOT_IN_GAME[name] then
					local ok, item = pcall(baseItem, name)
					if ok then add(affixTiers(item, ilvl), item) end
				end
			end
			for _, g in pairs(byGroup) do merged[#merged + 1] = g end
			table.sort(merged, function(x, y) return x.id < y.id end)
			groups = merged
		end
		-- Lines a rare gets only from an essence, or as its desecrated line: the listings have them, the sum counts them
		local have = {}
		for _, g in ipairs(groups) do have[g.mod.type .. ":" .. tostring(g.mod.group)] = true end
		for _, g in ipairs(Trade.special(blank, ilvl)) do
			local k = g.mod.type .. ":" .. tostring(g.mod.group)
			if not have[k] then have[k] = true; groups[#groups + 1] = g end
		end
		for _, g in ipairs(groups) do if leftOut(table.concat(g.mod, " ")) then out[#out + 1] = shown(table.concat(g.mod, " / "))
		elseif ignored(table.concat(g.mod, " "), ignore) then unwanted[#unwanted + 1] = shown(table.concat(g.mod, " / ")) else
			local aff = { id = g.id, kind = g.mod.type, mod = g.mod, source = g.source, common = not g.source and commonTier(g.item or blank, g.mod, ilvl) or nil, stats = {} }
			for hash, texts in pairs(type(g.mod.tradeHashes) == "table" and g.mod.tradeHashes or {}) do
				local line = type(texts) == "table" and texts[1]
				local id = "explicit.stat_" .. tostring(hash)
				local low, mid, top = line and siteValue(itemLib.applyRange(line, 0)), line and siteValue(itemLib.applyRange(line, 0.5)), line and siteValue(itemLib.applyRange(line, 1))
				if mid and top and mid > 0 and not line:find("reduced") and not line:find(" less ") and siteKnows(id) then
					aff.stats[#aff.stats + 1] = { id = id, line = line, mid = mid, top = math.max(top, low or top) }
					local s = stats[id]
					if not s or s.mid < mid then stats[id] = { id = id, line = line, lines = texts, mid = mid, top = math.max(top, low or top), kind = g.mod.type } end
				end
			end
			affixes[#affixes + 1] = aff
		end end
		return affixes, stats, out, unwanted
	end

	-- What the build loses when the current item leaves and that the new one must bring: resistances under their caps,
	-- attributes an item or a gem needs, the movement speed of the boots
	local function keeps(w)
		local need, texts, short = {}, {}, {}
		local function add(id, v, text)
			v = math.floor(v * 10 + 1e-6) / 10
			if v <= 0 or not siteKnows(id) then return end
			-- A filter above what the slot can roll finds nothing: ask for an average roll and say what is left to find elsewhere
			local own, all = nil, 0
			local name = id:match("^pseudo%.pseudo_(.+)$")
			for sid, st in pairs(w.stats) do
				local sig = modSig(st.line)
				local ps = Trade.PSEUDO[sig]
				if sid == id or (name and ps and name == (ps:find("^increased") and "" or "total_") .. ps) then if not own or st.top > own.top then own = st end
				elseif name and ((sig == "+#% to all elemental resistances" and name:find("_resistance$")) or (sig == "+# to all attributes" and not name:find("_resistance$") and not name:find("speed"))) then all = math.max(all, st.top) end
			end
			local said = text:format(fmtNum(v))
			if not own then short[#short + 1] = said .. ": no affix of this slot gives it"; return end
			if v > own.top + all then
				local least = math.floor(own.mid)
				short[#short + 1] = said .. ": one item gives about " .. fmtNum(least) .. " to " .. fmtNum(own.top + all)
				v = least; said = text:format(fmtNum(v))
			end
			need[#need + 1] = { id = id, value = { min = v } }; texts[#texts + 1] = said
		end
		if not w.cur then return need, texts, short end
		local res = itemResists(w.cur)
		for _, e in ipairs({ "Fire", "Cold", "Lightning" }) do
			local atCap = (w.now["Missing" .. e .. "Resist"] or 1) == 0
			add("pseudo.pseudo_total_" .. e:lower() .. "_resistance", atCap and res[e] - (w.now[e .. "ResistOverCap"] or 0) or res[e], "%s%% " .. e:lower() .. " resistance")
		end
		-- (against what the build needs now: the base used for the test can ask for more than the one the player buys)
		for stat, n in pairs({ Str = "strength", Dex = "dexterity", Int = "intelligence" }) do
			local req, have = w.now["Req" .. stat] or 0, w.now[stat] or 0
			if have >= req and (w.outEmpty[stat] or 0) < req then add("pseudo.pseudo_total_" .. n, req - (w.outEmpty[stat] or 0), "%s " .. n) end
		end
		if w.cur.type == "Boots" then
			for _, e in ipairs(w.cur.explicitModLines or {}) do
				local v = rolledLine(e):match("^(%d+)%% increased Movement Speed")
				if v then add("pseudo.pseudo_increased_movement_speed", tonumber(v), "%s%% movement speed"); break end
			end
		end
		-- Spirit the reserved skills need
		local lack = (w.now.SpiritUnreserved or 0) >= 0 and -(w.outEmpty.SpiritUnreserved or 0) or 0
		if lack > 0 then for id, s in pairs(w.stats) do if modSig(s.line) == "+# to spirit" then add(id, lack, "%s Spirit") end end end
		return need, texts, short
	end

	-- Lines the player requires, by text: "maximum life" 100
	local function required(w, list)
		local need, texts = {}, {}
		for _, r in ipairs(list or {}) do
			local want = tostring(r.line):lower()
			local id, label
			local short = want:gsub("^[+#%%%d ]+", ""):gsub("^to ", "")
			for sig, ps in pairs(Trade.PSEUDO) do
				local s2 = sig:gsub("^[+#%% ]+", ""):gsub("^to ", "")
				if s2 == short or s2:gsub("^increased ", ""):gsub("^maximum ", "") == short then
					local rolls = false
					for _, st in pairs(w.stats) do if modSig(st.line) == sig then rolls = true end end
					for l in tostring(w.blank.base.implicit or ""):gmatch("[^\n]+") do if modSig(l) == sig then rolls = true end end
					if not rolls then error("require: '" .. tostring(r.line) .. "' cannot roll on this item: the search would be empty", 0) end
					id, label = "pseudo.pseudo_" .. (ps:find("^increased") and "" or "total_") .. ps, sig
				end
			end
			if not id then
				local found = {}
				for sid, s in pairs(w.stats) do if s.line:lower():find(want, 1, true) or modSig(s.line):find(modSig(want), 1, true) then found[#found + 1] = { sid, shown(s.line) } end end
				table.sort(found, function(x, y) if #x[2] ~= #y[2] then return #x[2] < #y[2] end return x[1] < y[1] end)
				if found[1] then id, label = found[1][1], found[1][2] end
			end
			if not id then error("require: no affix of this base reads '" .. tostring(r.line) .. "' (pob_rank_mods lists them)", 0) end
			need[#need + 1] = { id = id, value = r.min and { min = r.min } or nil }
			texts[#texts + 1] = label .. (r.min and (" (at least " .. fmtNum(r.min) .. ")") or "")
		end
		return need, texts
	end

	-- What the new item must have, and the affixes that takes: they leave less room for the rest
	local function needs(a, w, affixes)
		local need, texts, short = {}, {}, {}
		if a.keep ~= false then need, texts, short = keeps(w) end
		local req, reqTexts = required(w, a.require)
		for i, r in ipairs(req) do
			-- The higher of what the player asks and what the build would lose
			local same
			for k, n in ipairs(need) do if n.id == r.id then same = k end end
			if not same then need[#need + 1] = r; texts[#texts + 1] = reqTexts[i]
			elseif r.value and r.value.min > ((need[same].value or {}).min or 0) then need[same], texts[same] = r, reqTexts[i] end
		end
		local taken = { count = { Prefix = 0, Suffix = 0 }, list = {}, stats = {} }
		for _, n in ipairs(need) do
			local st = w.stats[n.id]
			for _, s in pairs(w.stats) do
				local ps = Trade.PSEUDO[modSig(s.line)]
				if not st and ps and n.id == "pseudo.pseudo_" .. (ps:find("^increased") and "" or "total_") .. ps then st = s end
			end
			local kind = st and st.kind or "Suffix"
			if taken.count[kind] < w.room[kind] then
				taken.count[kind] = taken.count[kind] + 1
				local aff
				for _, x in ipairs(st and affixes or {}) do
					if #x.stats == 1 and x.stats[1].id == st.id and (not aff or x.stats[1].mid > aff.stats[1].mid) then aff = x end
				end
				if st then taken.stats[st.id] = { stat = st, min = n.value and n.value.min or 0 } end
				if aff then taken.list[#taken.list + 1] = aff end
			end
		end
		return need, texts, taken, short
	end

	-- One slot: weights, the best item, what the current item is worth, the query. 'radius' is for Time-Lost jewels.
	local function weigh(a, ctx, slotName, blank, radius, oneBase, bases)
		local obj, ehpW = ctx.objective, a.ehp_weight or 0
		local full = ctx.useFull
		local cur = build.itemsTab.slots[slotName].selItemId and build.itemsTab.items[build.itemsTab.slots[slotName].selItemId]
		local now = full and ctx.baseFull or ctx.base
		local b0, e0 = now[obj] or 0, now.TotalEHP or 0
		if b0 == 0 then error("PoB shows 0 " .. obj .. " for this build: choose an objective it has (pob_summary key_stats)", 0) end
		local evaluated = 0
		local function calc(item)
			evaluated = evaluated + 1
			return withEquips({ { item = item, slot = slotName } }, function() return ctx.calcFunc({}, full) end)
		end
		-- Worth of a result against the build as it is, in %: the objective, plus the share of EHP the player asked for
		local function worth(out)
			local v = ((out[obj] or 0) - b0) / math.abs(b0) * 100
			if ehpW ~= 0 and e0 ~= 0 then v = v + ehpW * ((out.TotalEHP or 0) - e0) / e0 * 100 end
			return v
		end
		local raw0 = blankRaw(blank, radius, cur, ctx, slotName)
		local outEmpty = calc(newItem(raw0))
		local w0 = worth(outEmpty)
		-- Under level 80 the search asks for items the character can wear: an affix needs 80% of its level
		local level = build.characterLevel or 100
		local ilvl = a.item_level or (level < 80 and math.min(82, math.floor(level / 0.8)) or 82)
		local affixes, stats, charmLines, unwanted = pool(blank, ilvl, oneBase, a.ignore)
		-- A jewel search covers Ruby, Emerald and Sapphire: each affix is on the bases that can have it
		if bases then
			local items = {}
			for _, b in ipairs(bases) do items[b] = baseItem(b) end
			for _, x in ipairs(affixes) do
				x.on = {}
				for _, b in ipairs(bases) do x.on[b] = items[b]:GetModSpawnWeight(x.mod) > 0 end
			end
		end
		-- A radius above Small is a prefix of the jewel: it takes one of the prefixes
		local per = blank.type == "Jewel" and 2 or 3
		local room = { Prefix = per - ((radius and radius ~= "Small") and 1 or 0), Suffix = per }
		local function isRadiusUpgrade(x) return x.mod[1] and x.mod[1]:find("^Upgrades Radius") ~= nil end
		local function rawWith(list, roll)
			local r = raw0
			for _, x in ipairs(list) do r = withExtraLines(r, modLines(x.mod, roll), x.mod.modTags):BuildRaw() end
			return r
		end
		-- 1. Each affix alone on the empty base, at an average roll
		local useful = {}
		for _, x in ipairs(affixes) do
			if not isRadiusUpgrade(x) then
				local ok, out = pcall(function() return calc(newItem(rawWith({ x }, 0.5))) end)
				x.alone = ok and worth(out) - w0 or 0
				if x.alone > 0.05 then useful[#useful + 1] = x end
			end
		end
		local need, needTexts, taken, short = needs(a, { cur = cur, now = now, outEmpty = outEmpty, stats = stats, room = room, blank = blank }, affixes)
		-- The bases a jewel search measures on: those that can have what the build must keep
		if bases then
			local fit = {}
			for _, b in ipairs(bases) do
				local ok = true
				for _, x in ipairs(taken.list) do if not x.on[b] then ok = false end end
				if ok then fit[#fit + 1] = b end
			end
			bases = #fit > 0 and fit or nil
		end
		-- The best affixes within the room there is, by the value 'key' gives, on 'base' when given. One essence line and
		-- one desecrated line at most.
		local function best(key, base)
			table.sort(useful, function(x, y) if x[key] ~= y[key] then return x[key] > y[key] end return x.id < y.id end)
			local left, list, once = { Prefix = room.Prefix - taken.count.Prefix, Suffix = room.Suffix - taken.count.Suffix }, {}, {}
			for _, x in ipairs(useful) do
				local own = (base and not x.on[base]) or (x.source and once[x.source]) or false
				for _, st in ipairs(x.stats) do if taken.stats[st.id] then own = true end end
				if not own and left[x.kind] > 0 and x[key] > 0 then
					left[x.kind] = left[x.kind] - 1; list[#list + 1] = x
					if x.source then once[x.source] = true end
				end
			end
			return list
		end
		-- 2. Each stat twice: alone on the empty base, and last on (or off) the best item. Gains that multiply each other
		-- are worth more on a good item and some (penetration, caps) less: the middle of the two keeps the sum honest.
		-- On a jewel, the best item of the base that can have the line.
		local ideals = {}
		local function idealOf(base)
			local k = base or ""
			if not ideals[k] then
				local list = best("alone", base)
				for _, x in ipairs(taken.list) do list[#list + 1] = x end
				local raw = rawWith(list, 0.5)
				ideals[k] = { list = list, raw = raw, w = worth(calc(newItem(raw))) }
			end
			return ideals[k]
		end
		local weights, byId = {}, {}
		for id, s in pairs(stats) do
			local lines = {}
			for _, l in ipairs(s.lines) do lines[#lines + 1] = itemLib.applyRange(l, 0.5) end
			local ok1, o1 = pcall(function() return calc(withExtraLines(raw0, lines, {})) end)
			local g1 = ok1 and worth(o1) - w0 or 0
			if g1 > 0.02 then
				local g2, ideal, carrier
				for _, b in ipairs(bases or { false }) do
					local can = not b
					for _, x in ipairs(affixes) do for _, st in ipairs(x.stats) do if st.id == id and b and x.on[b] then can = true end end end
					local i = can and idealOf(b or nil)
					if i and (not ideal or i.w > ideal.w) then ideal = i end
				end
				for _, x in ipairs(ideal.list) do for _, st in ipairs(x.stats) do if st.id == id then carrier = x end end end
				if carrier then
					local rest = {}
					for _, x in ipairs(ideal.list) do if x ~= carrier then rest[#rest + 1] = x end end
					local base = rawWith(rest, 0.5)
					local wRest = worth(calc(newItem(base)))
					g2 = worth(calc(withExtraLines(base, lines, {}))) - wRest
				else
					g2 = worth(calc(withExtraLines(ideal.raw, lines, {}))) - ideal.w
				end
				local w = (g1 + g2) / 2 / s.mid
				if w > 0 then
					local row = { id = id, line = s.line, kind = s.kind, weight = round(w, 3), gain = w * s.mid, top = w * s.top, max = s.top }
					-- A line that counts for critical hits only (Crit): its weight is the real one, the player is told why
					if o1.critOnly and Crit.isLine(s.line) then row.crit = true; ctx.critWhy = ctx.critWhy or o1.critOnly.why end
					-- Worth much less on a good item than alone: a cap or penetration, the player should know
					if g2 < g1 * 0.7 then row.fades = true end
					weights[#weights + 1] = row; byId[id] = row
				end
			end
		end
		table.sort(weights, function(x, y) if x.top ~= y.top then return x.top > y.top end return x.id < y.id end)
		local w = { cur = cur, now = now, outEmpty = outEmpty, w0 = w0, calc = calc, worth = worth, raw0 = raw0, affixes = affixes, useful = useful,
			best = best, need = need, needTexts = needTexts, taken = taken, short = short, weights = weights, byId = byId, stats = stats, room = room, ilvl = ilvl,
			count = function() return evaluated end, radius = radius, blank = blank, slot = slotName, left = charmLines, unwanted = unwanted, bases = bases }
		-- What the current item is worth over the empty one, without the lines the player has no use for
		w.target = cur and -w0 or 0
		if cur and a.ignore then
			local copy, keep = newItem(cur:BuildRaw()), {}
			for _, e in ipairs(copy.explicitModLines or {}) do if not ignored(e.line, a.ignore) then keep[#keep + 1] = e end end
			if #keep < #(copy.explicitModLines or {}) then
				copy.explicitModLines = keep
				w.target = worth(calc(newItem(copy:BuildRaw()))) - w0
			end
		end
		-- The sum does not see the defences of the base: when they count for the objective, the search asks for at least this base's
		local arm = blank.base.armour
		if arm and ((arm.Armour or 0) > 0 or (arm.Evasion or 0) > 0 or (arm.EnergyShield or 0) > 0) then
			local bare = newItem(raw0)
			for _, d in ipairs({ "Armour", "Evasion", "EnergyShield", "Ward" }) do if bare.armourData and bare.armourData[d] then bare.armourData[d] = 0 end end
			if w0 - worth(calc(bare)) > 0.5 then
				w.floor = {}
				for k, d in pairs({ ar = "Armour", ev = "Evasion", es = "EnergyShield" }) do if (arm[d] or 0) > 0 then w.floor[k] = { min = math.floor(arm[d]) } end end
			end
		end
		-- What each affix adds to the sum, at an average and at the top roll; 'scale' changes every weight first
		function w.sums(scale)
			for _, x in ipairs(weights) do
				local s = stats[x.id]
				if scale then x.weight = round(x.weight * scale, 3) end
				x.gain, x.top = x.weight * s.mid, x.weight * s.top
			end
			for _, x in ipairs(affixes) do
				x.sum, x.sumTop = 0, 0
				for _, s in ipairs(x.stats) do
					local st = byId[s.id]
					if st then x.sum = x.sum + st.weight * s.mid; x.sumTop = x.sumTop + st.weight * s.top end
				end
				x.sum, x.sumTop = math.max(0, x.sum), math.max(0, x.sumTop)
			end
		end
		w.sums()
		return w
	end

	local function searchQuery(a, w, min, need)
		local budget = BUDGET - PER_STAT * #need
		local filters = { type_filters = { filters = { category = { option = w.category }, rarity = { option = "nonunique" } } } }
		if w.floor then
			filters.equipment_filters = { filters = w.floor }
			for _ in pairs(w.floor) do budget = budget - PER_FILTER end
		end
		if a.budget then
			filters.trade_filters = { filters = { price = { max = a.budget.max, option = a.budget.currency } } }
			budget = budget - PER_FILTER
		end
		if (build.characterLevel or 100) < 80 then
			filters.req_filters = { filters = { lvl = { max = build.characterLevel } } }
			budget = budget - PER_FILTER
		end
		local list = {}
		for i = 1, math.min(#w.weights, MAX_WEIGHTS, math.floor(budget / PER_STAT)) do
			local x = w.weights[i]
			if x.top >= 0.1 then list[#list + 1] = { id = x.id, value = { weight = x.weight } } end
		end
		if #list == 0 then return nil end
		local stats2 = { { type = "weight", value = { min = min }, filters = list } }
		if #need > 0 then stats2[2] = { type = "and", filters = need } end
		return { status = { option = a.in_person and "available" or "securable" }, stats = stats2, filters = filters }
	end

	-- The result for one slot
	local function report(a, w, ctx, brief)
		-- Realistic items drawn from the useful affixes, from poor to full, with PoB's own result: gains that multiply each
		-- other (a weapon's lines) make the gain a curve of the sum. The weights are scaled and the sum to beat read on
		-- that curve, so that "Sum - sum_to_beat" is the gain where the listings are.
		local seed, seen = 7, {}
		local function rnd() seed = (seed * 16807) % 2147483647; return seed / 2147483647 end
		-- The sum and the gain of the affixes of 'list', each at the roll 'rollOf' gives
		local function sample(list, rollOf)
			local raw, sum = w.raw0, 0
			for _, x in ipairs(list) do
				local roll = rollOf()
				raw = withExtraLines(raw, modLines(x.mod, roll), x.mod.modTags):BuildRaw()
				for _, s in ipairs(x.stats) do
					if w.byId[s.id] then sum = sum + w.byId[s.id].weight * (siteValue(itemLib.applyRange(s.line, roll)) or 0) end
				end
			end
			return { sum = sum, pob = w.worth(w.calc(newItem(raw))) - w.w0 }
		end
		for n = 1, (#w.useful > 0 and 10 or 0) do
			-- A jewel: Ruby, Emerald and Sapphire in turn, each with its own affixes
			local base = w.bases and w.bases[1 + (n - 1) % #w.bases]
			local left, list, used, once = { Prefix = w.room.Prefix - w.taken.count.Prefix, Suffix = w.room.Suffix - w.taken.count.Suffix }, {}, {}, {}
			for _, x in ipairs(w.taken.list) do list[#list + 1] = x end
			for _ = 1, 60 do
				local x = w.useful[1 + math.floor(rnd() * math.min(#w.useful, 14))]
				local own = #x.stats == 0 or (base and not x.on[base]) or (x.source and once[x.source]) or false
				for _, st in ipairs(x.stats) do if w.taken.stats[st.id] then own = true end end
				if not own and not used[x] and left[x.kind] > 0 then
					used[x] = true; left[x.kind] = left[x.kind] - 1; list[#list + 1] = x
					if x.source then once[x.source] = true end
				end
				if left.Prefix + left.Suffix <= (n % 5) then break end
			end
			seen[n] = sample(list, rnd)
		end

		-- What the new item must have: the sum counts it when the line has a weight
		local need, needTexts = w.need, w.needTexts
		local function fixedSums()
			local mid, top = 0, 0
			for id, t in pairs(w.taken.stats) do
				local x = w.byId[id]
				if x then mid = mid + x.weight * math.min(math.max(t.stat.mid, t.min), math.max(t.stat.mid, x.max)); top = top + x.top end
			end
			return mid, top
		end
		if w.radius and w.radius ~= "Small" then
			local id = "explicit.stat_3891355829|" .. (w.radius == "Medium" and 1 or 2)
			if siteKnows(id) then need[#need + 1] = { id = id }; needTexts[#needTexts + 1] = "Upgrades Radius to " .. w.radius end
		end

		local function sumOf(list, key) local t = 0; for _, x in ipairs(list) do t = t + x[key] end return t end
		local target = w.target
		local _, fixedTop = fixedSums()
		-- The best item, and a good one, of each base a jewel search covers (one base for any other item). Sums in the
		-- weights before scaling: the scale is read at the good one
		local function forBase(base)
		local ideal = w.best("sumTop", base)
		local perfect, reach = fixedTop, {}
		if fixedTop > 0 then reach[1] = fixedTop end
		for _, x in ipairs(ideal) do perfect = perfect + x.sumTop; reach[#reach + 1] = perfect end
		-- The gain of that item itself in PoB, with its 'count' best affixes
		local function measured(roll, count)
			local raw, n = w.raw0, 0
			for _, list in ipairs({ w.taken.list, ideal }) do for _, x in ipairs(list) do
				n = n + 1
				if n <= count then raw = withExtraLines(raw, modLines(x.mod, roll), x.mod.modTags):BuildRaw() end
			end end
			return w.worth(w.calc(newItem(raw))) - w.w0 - target
		end
		-- A good rare a player can find: two thirds of its affixes are the right ones, of common tiers, at average rolls
		local function goodRare()
			local raw, sum, left = w.raw0, 0, math.floor((w.room.Prefix + w.room.Suffix) * 2 / 3 + 0.5)
			for i, list in ipairs({ w.taken.list, ideal }) do for _, x in ipairs(list) do
				-- What must be kept is kept, whatever its tier
				local mod = x.common or (i == 1 and x.mod)
				if mod and left > 0 then
					left = left - 1
					local lines = modLines(mod, 0.5)
					raw = withExtraLines(raw, lines, mod.modTags):BuildRaw()
					for hash, texts in pairs(type(mod.tradeHashes) == "table" and mod.tradeHashes or {}) do
						local row = w.byId["explicit.stat_" .. tostring(hash)]
						if row and type(texts) == "table" and texts[1] then sum = sum + row.weight * (siteValue(itemLib.applyRange(texts[1], 0.5)) or 0) end
					end
				end
			end end
			return w.worth(w.calc(newItem(raw))) - w.w0 - target, sum
		end
		local typicalGain, typicalSum = goodRare()
		return { base = base, ideal = ideal, perfect = perfect, reach = reach, typicalGain = typicalGain, typicalSum = typicalSum, perfectGain = measured(1, 99) }
		end
		local byBase = {}
		for _, b in ipairs(w.bases or { false }) do byBase[#byBase + 1] = forBase(b or nil) end
		table.sort(byBase, function(x, y) if x.typicalGain ~= y.typicalGain then return x.typicalGain > y.typicalGain end return x.perfect > y.perfect end)
		local chosen = byBase[1]
		local scale, beat = 1, math.max(target, 0)
		if #seen > 0 then
			-- gain = p * sum + q * sum^2, through the empty item, by least squares
			-- The best item is on the curve too: the current one can be better than every item drawn
			local points = { unpack(seen) }
			for _, b in ipairs(w.bases or { false }) do
				local full = { unpack(w.taken.list) }
				for _, x in ipairs(w.best("sumTop", b or nil)) do full[#full + 1] = x end
				for _, roll in ipairs({ 0, 0.5, 1 }) do points[#points + 1] = sample(full, function() return roll end) end
			end
			local s2, s3, s4, y1, y2, hi = 0, 0, 0, 0, 0, 0
			for _, t in ipairs(points) do
				local x, y = t.sum, t.pob
				s2, s3, s4, y1, y2, hi = s2 + x ^ 2, s3 + x ^ 3, s4 + x ^ 4, y1 + x * y, y2 + x ^ 2 * y, math.max(hi, x)
			end
			local det = s2 * s4 - s3 ^ 2
			local p, q = s2 > 0 and y1 / s2 or 1, 0
			if det > 1e-6 * s2 * s4 then
				local p2, q2 = (y1 * s4 - y2 * s3) / det, (s2 * y2 - s3 * y1) / det
				if p2 > 0 and p2 + 2 * q2 * hi > 0 then p, q = p2, q2 end
			end
			if p <= 0 then p, q = 1, 0 end
			local function gain(x) return p * x + q * x ^ 2 end
			local function sumFor(y)
				if y <= 0 then return y / p end
				local lo, up = 0, hi
				if gain(up) < y then return up + (y - gain(up)) / (p + 2 * q * up) end
				for _ = 1, 40 do local m = (lo + up) / 2; if gain(m) < y then lo = m else up = m end end
				return up
			end
			local typical = chosen.typicalSum
			if chosen.typicalGain > 0 and typical > 0 and p + 2 * q * typical > 0.05 then
				-- Most listings a search finds are near a good rare: the sum reads its gain exactly, with the slope of the
				-- curve there (a curve through the empty item and a line through the item to beat were off by 6 to 14
				-- points on real listings)
				scale = p + 2 * q * typical
				beat = scale * typical - chosen.typicalGain
			else
				-- No good rare beats the current item: read from it, towards the perfect one
				local start = sumFor(target)
				local _, top = fixedSums()
				local best = 0
				for _, b in ipairs(w.bases or { false }) do best = math.max(best, top + sumOf(w.best("sumTop", b or nil), "sumTop")) end
				local s0 = math.min(math.max(start, 0), best)
				local from, to = math.min(s0, best / 2), (s0 + best) / 2
				scale = to > from and (gain(to) - gain(from)) / (to - from) or p
				if not (scale > 0.05) then scale = p end
				beat = start * scale
			end
			w.sums(scale)
		end
		for _, r in ipairs(byBase) do
			r.perfect, r.typicalSum = r.perfect * scale, r.typicalSum * scale
			for i, v in ipairs(r.reach) do r.reach[i] = num(v * scale) end
		end
		if math.abs(beat) < 0.05 then beat = 0 end
		local gap = 0
		table.sort(seen, function(x, y) return x.sum > y.sum end)
		for i, t in ipairs(seen) do
			t.read, t.real = t.sum * scale - beat, t.pob - target
			-- An item worse than the current one on both counts misleads nobody
			if t.read > 0 or t.real > 0 or i <= 3 then gap = math.max(gap, math.abs(t.read - t.real)) end
		end
		local ideal, perfect, reach, typicalGain, typicalSum, perfectGain = chosen.ideal, chosen.perfect, chosen.reach, chosen.typicalGain, chosen.typicalSum, chosen.perfectGain
		-- Default minimum: halfway between the current item and a good rare, so that the search finds listings to choose from
		local min = a.min_sum or math.max(beat + 0.5, (beat + typicalSum) / 2)
		if not a.min_sum and min > perfect * 0.9 then min = math.max(perfect * 0.9, beat) end
		min = math.max(0.1, math.floor(min * 10 + 0.5) / 10)
		local curName = w.cur and tostring(w.cur.name)
		local out = {
			slot = w.slot, radius = w.radius, item_type = w.blank.type == "Jewel" and (chosen.base or w.blank.baseName) or w.blank.type, base = chosen.base or w.blank.baseName, other_bases = w.otherBases,
			current = curName or "empty", sum_to_beat = w.cur and num(beat) or nil, min_sum = num(min), perfect_sum = num(perfect), best_sum_by_affix_count = reach,
			typical_gain_pct = num(typicalGain), perfect_gain_pct = num(perfectGain),
			must_have = #needTexts > 0 and needTexts or nil, cannot_keep = #w.short > 0 and w.short or nil,
			base_defences_at_least = w.floor and { armour = w.floor.ar and w.floor.ar.min, evasion = w.floor.ev and w.floor.ev.min, energy_shield = w.floor.es and w.floor.es.min } or nil,
			trade_search = searchQuery(a, w, min, need),
		}
		if #byBase > 1 then
			out.by_base = {}
			for i, r in ipairs(byBase) do out.by_base[i] = { base = r.base, perfect_sum = num(r.perfect), typical_gain_pct = num(r.typicalGain), perfect_gain_pct = num(r.perfectGain) } end
		end
		if perfect <= 0 then
			out.verdict = (#w.weights == 0 and "No line this slot can roll raises " .. ctx.objective .. " on this build" or "What the build must keep (must_have) takes the affixes that raise " .. ctx.objective .. " on this slot") .. ": search it for defence (objective \"TotalEHP\")."
			out.trade_search = nil
			out.min_sum, out.perfect_sum, out.best_sum_by_affix_count, out.typical_gain_pct, out.perfect_gain_pct, out.sum_to_beat = nil, nil, nil, nil, nil, nil
		elseif w.cur and perfectGain <= 0 then
			out.verdict = string.format("Keep %s: no rare beats it here (it counts for %.1f, the best possible sum is %.1f).", curName, beat, perfect)
		elseif w.cur and typicalGain <= 0 then
			out.verdict = string.format("%s already counts for %.1f: a good rare does not beat it, only one with high tiers does (the best possible sum is %.1f).", curName, beat, perfect)
		end
		-- What PoB does not count, or counts under a condition, on the current item: its worth can be wrong
		local doubts = {}
		for _, e in ipairs(w.cur and w.cur.explicitModLines or {}) do
			local text = shown(rolledLine(e))
			if e.extra ~= nil then doubts[#doubts + 1] = text .. " (PoB cannot read it)"
			elseif condition(text) then doubts[#doubts + 1] = text .. " (" .. condition(text) .. ": as the config has it)" end
		end
		out.current_unsure = #doubts > 0 and doubts or nil
		local lines = {}
		for i = 1, math.min(brief and 4 or (a.limit or 12), #w.weights) do
			local x = w.weights[i]
			lines[i] = brief and shown(x.line) or { line = shown(x.line), type = x.kind, weight = x.weight, gain_at_top_roll_pct = num(x.top), fades = x.fades, critical_hits_only = x.crit, only = condition(shown(x.line)) }
		end
		out[brief and "look_for" or "lines"] = lines
		if brief then return out end
		out.ideal_item = {}
		for i, x in ipairs(ideal) do out.ideal_item[i] = { affix = shown(table.concat(x.mod, " / ")), type = x.kind, source = x.source, sum_at_top_roll = num(x.sumTop) } end
		-- Affixes that help but that the site's search has no number for
		local missing = {}
		for _, x in ipairs(w.useful) do if #x.stats == 0 then missing[#missing + 1] = shown(table.concat(x.mod, " / ")) .. string.format(" (%+.1f%%)", x.alone) end end
		out.not_in_the_search = #missing > 0 and missing or nil
		out.left_out = #w.left > 0 and { lines = w.left, why = "PoB counts charms as always active; in game one lasts a few seconds" } or nil
		out.ignored = #w.unwanted > 0 and w.unwanted or nil
		local rows = {}
		for i, t in ipairs(seen) do rows[i] = { gain_from_sum = num(t.read), gain_in_pob = num(t.real) } end
		out.check = { test_items = rows, largest_gap = num(gap) }
		out.evaluated = w.count()
		return out
	end

	-- A jewel socket for a search that names none: an empty one, else the one whose jewel gives least
	local function pickSocket(ctx, timeLost)
		local it, bestId, bestW = build.itemsTab, nil, nil
		for id, sock in pairs(it.sockets) do
			local node = build.spec.nodes[id]
			if node and node.alloc then
				local item = sock.selItemId and sock.selItemId ~= 0 and it.items[sock.selItemId]
				local w
				if timeLost then
					-- A radius jewel lives from the passives around it
					local n = 0
					for nid in pairs((node.nodesInRadius or (build.spec.tree.nodes[id] or {}).nodesInRadius or {})[1] or {}) do if build.spec.allocNodes[nid] then n = n + 1 end end
					w = -n + ((item and item.jewelRadiusIndex) and -1000 or 0)
				elseif not item then w = -1e9
				else
					local ok, out = pcall(withEquips, { { slot = "Jewel " .. id, item = newItem("Rarity: RARE\nTest Item\nRuby\nImplicits: 0") } }, function() return ctx.calcFunc({}, ctx.useFull) end)
					w = ok and ctx.b0 - (out[ctx.objective] or 0) or 1e9
					if item.rarity == "UNIQUE" or item.jewelRadiusIndex then w = w + 1e8 end
				end
				if not bestW or w < bestW or (w == bestW and id < bestId) then bestId, bestW = id, w end
			end
		end
		if not bestId then error("No allocated jewel socket on this tree", 0) end
		return "Jewel " .. bestId
	end
	Trade.pickSocket = pickSocket
	-- pob_rank_uniques takes "Jewel" too: the socket a jewel search would take
	Trade.rankUniques = M.rank_uniques
	function M.rank_uniques(a)
		local s = type(a.slot) == "string" and a.slot:lower() or ""
		if s:match("^jewels?$") or s:match("^time%-?%s?lost") then
			needBuild()
			a.slot = withTemp(gearConfig(a), nil, function() return pickSocket(gearContext(a), s:match("^time") ~= nil) end)
		end
		return Trade.rankUniques(a)
	end

	local NOTE = "Each weight is the % this build gains per point of the line (PoB, this objective, enemy and config, measured on poor to good items with the current runes). So on the page, the Sum of a listing minus sum_to_beat is about its gain in % over the current item. " ..
		"best_sum_by_affix_count: the highest sum possible with 1, 2, 3… affixes, so a minimum above one of them asks for one more; perfect_sum: every affix at its top roll, nothing is above. min_sum is already in the link; the player can raise it on the page and keep it open as a live search. Listings come cheapest first. " ..
		"base: the base the weights are measured on. The link covers its whole category (the site finds nothing when a search names a base); a base given for its implicit (a quiver, a ring) is asked by that implicit. A weapon's lines multiply its base damage: a listing on another base counts its Sum plus that base's add_to_sum (other_bases has every base the link finds); always tell the player. by_base: a jewel search covers Ruby, Emerald and Sapphire, whose affixes differ; ideal_item, perfect_sum and the gains are for base, the best of them. source on an ideal affix: only an essence gives it, or it is the item's one desecrated line. base_defences_at_least: the sum does not count the base's own defences, the link asks for this much. sum_to_beat: Sum - sum_to_beat is the gain, exact for a good rare (typical_gain_pct) and close around it. check: test items, gain over the current item read from the sum against PoB; largest_gap is the error to expect, in %: wider on weapons, whose lines multiply each other, so there pob_compare_gear decides. typical_gain_pct: PoB's own result for a good rare a player can find (4 right affixes, 3 on a jewel, of the tiers an item of level 61 can have, at average rolls); perfect_gain_pct: for ideal_item, every affix at its best, which hardly exists: never present it as what the player will get. must_have: what the build would lose with the current item. cannot_keep: what must come from another piece. fades: worth less on a good item than alone (a cap, penetration). only: the condition of the line, counted as the config has it: check with the player that it holds. current_unsure: lines that make the current item's worth doubtful: settle them before advising to replace it. " ..
		"The explicit ids of the sum also match crafted, desecrated and fractured lines: never add those ids, it would count them twice. Give trade_search to the player as a link, never fetch it. Before they buy, pob_compare_gear with the item's Ctrl+C text confirms the gain."

	-- The base a rare would have. A weapon that hits: the best of its kind for this build at its level, among those with
	-- the damage types of the current one (a runeforged base with fire damage only makes every physical line worth 0).
	-- An empty ring, amulet or belt: any base. Else the current one.
	local function defaultBase(ctx, slotName, cur)
		local it = build.itemsTab
		local weapon = cur ~= nil and martial(cur)
		if cur and not weapon then return cur.baseName end
		local kind = cur and cur.type or slotName:match("^Ring") or slotName:match("^Amulet") or slotName:match("^Belt")
		if not kind then error("Nothing in " .. slotName .. ": give a base type (pob_find_items kind 'base')", 0) end
		local function damageTypes(b)
			local t = {}
			for _, d in ipairs({ "Physical", "Fire", "Cold", "Lightning", "Chaos" }) do if ((b.weapon or {})[d .. "Max"] or 0) > 0 then t[#t + 1] = d end end
			return table.concat(t, "+")
		end
		local list = {}
		for key, b in pairs(data.itemBases) do
			local name, level = b.name or key, b.req and b.req.level or 0
			if b.type == kind and not b.hidden and not NOT_IN_GAME[name] and level <= (build.characterLevel or 100) and (not cur or b.subType == cur.base.subType) and
				(not weapon or (b.weapon and damageTypes(b) == damageTypes(cur.base))) then list[#list + 1] = { name = name, level = level, rune = name:find("^Rune%a+ed ") ~= nil } end
		end
		table.sort(list, function(x, y)
			if x.level ~= y.level then if weapon then return x.level > y.level end return x.level < y.level end
			return x.name < y.name
		end)
		if not weapon then return list[1] and list[1].name end
		local ranked = {}
		for i = 1, math.min(#list, 24) do
			local ok, v = pcall(function()
				local item = newItem(blankRaw(baseItem(list[i].name), nil, cur, ctx, slotName))
				if not it:IsItemValidForSlot(item, slotName) then return nil end
				return withEquips({ { item = item, slot = slotName } }, function() return ctx.calcFunc({}, ctx.useFull) end)[ctx.objective]
			end)
			if ok and v then ranked[#ranked + 1] = { name = list[i].name, v = v, rune = list[i].rune } end
		end
		table.sort(ranked, function(x, y) if x.v ~= y.v then return x.v > y.v end return x.name < y.name end)
		-- The base changes nothing for this objective: search them all
		if not ranked[1] or ranked[1].v - ranked[#ranked].v < 1e-3 * math.abs(ranked[1].v) then return cur.baseName, nil, true end
		-- Runeforged bases are few on the market: first only for a player who already has one
		local wantRune = cur.baseName:find("^Rune%a+ed ") ~= nil
		for i, x in ipairs(ranked) do if x.rune == wantRune then table.insert(ranked, 1, table.remove(ranked, i)); break end end
		-- Every base the link finds gets its offset, whatever its damage types
		local others = {}
		for key, b in pairs(data.itemBases) do
			local name = b.name or key
			if b.type == kind and b.subType == cur.base.subType and not b.hidden and not NOT_IN_GAME[name] and name ~= ranked[1].name and (b.req and b.req.level or 0) <= (build.characterLevel or 100) then others[#others + 1] = name end
		end
		table.sort(others)
		return ranked[1].name, others
	end

	Trade.siteValue = siteValue
	function M.trade_search(a)
		if a.unique then return Trade.uniqueSearch(a) end
		needBuild()
		local it = build.itemsTab
		-- A weapon slot of a set the main skill does not use (Weapon 1 Swap): measured with the main skill moved to that set
		local main = build.skillsTab.socketGroupList[build.mainSocketGroup]
		local to, from = a.slot and Sets.ofSlot(a.slot), main and groupWeaponSet(main)
		if to and from and to ~= from and to <= Sets.count() and it.slots[a.slot] then
			local saved, restoreSet = { main.set1, main.set2, main.set3 }, Sets.use(to)
			main.set1, main.set2, main.set3 = nil, nil, nil
			local ok, res = pcall(function()
				if groupWeaponSet(main) ~= to then error("PoB cannot put the main skill on weapon set " .. to, 0) end
				return M.trade_search(a)
			end)
			main.set1, main.set2, main.set3 = saved[1], saved[2], saved[3]
			restoreSet()
			if not ok then error(res, 0) end
			res.weapon_set_note = string.format("The main skill is on weapon set %d: %s was measured with the main skill moved to set %d.", from, a.slot, to)
			return res
		end
		return withTemp(gearConfig(a), nil, function()
			local ctx = gearContext(a)
			local head = { objective = ctx.objective, ehp_weight = a.ehp_weight, enemy = enemyInfo() }
			local function finish()
				head.crit_only_warning = Crit.warning(ctx.critWhy, "The weights here count it for the part from critical hits only.")
				return head
			end
			-- One slot of the build: the base that stands for the category, then the weights. The link covers the category:
			-- a base given for its implicit (a quiver) is asked by that implicit, and a weapon's other bases say what they
			-- add to the sum (its lines multiply the base's damage)
			local function one(slotName, baseName, radius, args, context)
				local a, ctx = args or a, context or ctx
				local cur = it.slots[slotName].selItemId and it.items[it.slots[slotName].selItemId]
				local given, others, anyBase = a.base ~= nil and baseName == a.base, nil, nil
				if not baseName then baseName, others, anyBase = defaultBase(ctx, slotName, cur) end
				local blank = baseItem(baseName)
				if not it:IsItemValidForSlot(blank, slotName) then error("A " .. blank.baseName .. " cannot go in slot '" .. slotName .. "'", 0) end
				local category = Trade.categoryOf(blank)
				if not category then error("No weighted search for a " .. tostring(blank.type), 0) end
				local oneBase = (given or (martial(blank) and not anyBase)) and not NOT_IN_GAME[blank.baseName]
				-- No rare Diamond drops: a jewel search covers the three colours, each with its own affixes
				local bases
				if blank.type == "Jewel" and blank.baseName:find("Diamond$") then
					bases = {}
					for _, c in ipairs({ "Ruby", "Emerald", "Sapphire" }) do bases[#bases + 1] = blank.baseName:gsub("Diamond$", c) end
				end
				local w = weigh(a, ctx, slotName, blank, radius, oneBase, bases)
				w.category = category
				if given and not martial(blank) then
					local _, implicit = Trade.baseFilters(blank)
					for _, f in ipairs(implicit) do w.need[#w.need + 1] = f; w.needTexts[#w.needTexts + 1] = "Implicit of " .. blank.baseName end
				end
				-- A listing on another base: the ideal item's lines, of common tiers at an average roll, on that base against
				-- the same on this one
				if others and #others > 0 then
					local function on(raw)
						for _, x in ipairs(w.best("sumTop")) do
							local m = x.common or x.mod
							raw = withExtraLines(raw, modLines(m, 0.5), m.modTags):BuildRaw()
						end
						return w.worth(w.calc(newItem(raw)))
					end
					local here = on(w.raw0)
					w.otherBases = {}
					for _, name in ipairs(others) do
						local ok, v = pcall(on, blankRaw(baseItem(name), radius, cur, ctx, slotName))
						if ok then w.otherBases[#w.otherBases + 1] = { base = name, add_to_sum = num(v - here) } end
					end
					table.sort(w.otherBases, function(x, y) if x.add_to_sum ~= y.add_to_sum then return x.add_to_sum > y.add_to_sum end return x.base < y.base end)
				end
				return w
			end
			local mainGroup = build.skillsTab.socketGroupList[build.mainSocketGroup]
			local mainSet = mainGroup and groupWeaponSet(mainGroup) or 1
			local slotName = a.slot
			local timeLost = a.jewel == "time_lost" or a.radius ~= nil or (a.base ~= nil and a.base:find("^Time%-Lost") ~= nil)
			if not slotName and (timeLost or a.jewel) then slotName = "Jewel" end
			if slotName then
				if slotName:lower():match("^jewels?$") or slotName:lower():match("^time%-?%s?lost") then
					timeLost = timeLost or slotName:lower():match("^time") ~= nil
					slotName = pickSocket(ctx, timeLost)
				elseif mainSet > 1 and Sets.ofSlot(slotName) == mainSet and it.slots[slotName] then
					-- PoB hides the other set's slots, but the main skill uses them
				else
					slotName = slotOrError(slotName).slotName
					local socket = tonumber(slotName:match("^Jewel (%d+)$"))
					local node = socket and build.spec.nodes[socket]
					if socket and not (node and node.alloc) then error("Jewel socket " .. socket .. " is not allocated on this tree: a jewel there does nothing (pob_jewel_sockets lists the sockets)", 0) end
				end
				if slotName:match("^Weapon") then
					if mainSet > 1 and Sets.ofSlot(slotName) == 1 then head.weapon_set_warning = string.format("The main skill uses weapon set %d: search '%s%s' for it. This slot only counts for skills on set 1.", mainSet, slotName, Sets.SUFFIX[mainSet])
					else head.weapon_set_warning = swapNote({ slotName }) end
				end
			end
			if slotName and slotName:match("^Jewel") then
				if not timeLost then
					head.result = report(a, one(slotName, a.base or "Diamond"), ctx)
				else
					-- The radius decides how many passives the lines reach, and a larger one costs a prefix: one search each
					local rows = {}
					for _, r in ipairs({ "Small", "Medium", "Large" }) do
						if not a.radius or a.radius:lower() == r:lower() then rows[#rows + 1] = report(a, one(slotName, a.base or "Time-Lost Diamond", r), ctx) end
					end
					table.sort(rows, function(x, y) return (x.perfect_sum or 0) > (y.perfect_sum or 0) end)
					head.result, head.other_radius = rows[1], #rows > 1 and { rows[2], rows[3] } or nil
					for i, r in ipairs(head.other_radius or {}) do
						head.other_radius[i] = { radius = r.radius, min_sum = r.min_sum, perfect_sum = r.perfect_sum, sum_to_beat = r.sum_to_beat, typical_gain_pct = r.typical_gain_pct, must_have = r.must_have, trade_search = r.trade_search }
					end
				end
				head.note = NOTE
				return finish()
			elseif slotName then
				head.result = report(a, one(slotName, a.base), ctx)
				head.note = NOTE
				return finish()
			end
			-- No slot: every slot of the main skill's weapon set, the biggest gain first
			local t0, budget, rows, skipped = os.clock(), a.time_budget_s or 120, {}, {}
			local names = {}
			for _, n in ipairs(GEAR_SLOTS) do
				if (Sets.ofSlot(n) or mainSet) == mainSet and it.slots[n] then names[#names + 1] = n end
			end
			names[#names + 1] = "Jewel"
			-- A slot with no line for the objective (boots, belt, body armour under a damage objective) is searched for EHP
			local defence, ctxE, aE = {}, nil, setmetatable({ objective = "TotalEHP", ehp_weight = 0 }, { __index = a })
			for _, n in ipairs(names) do
				if os.clock() - t0 > budget then skipped[#skipped + 1] = n .. ": time budget reached"
				else
					local ok, row = pcall(function()
						if n == "Jewel" then return report(a, one(pickSocket(ctx, false), "Diamond"), ctx, true) end
						if not it.slots[n] then error("not available", 0) end
						return report(a, one(n), ctx, true)
					end)
					if ok and not row.trade_search and ctx.objective ~= "TotalEHP" then
						ctxE = ctxE or gearContext(aE)
						local okE, rowE = pcall(function() return report(aE, one(n, nil, nil, aE, ctxE), ctxE, true) end)
						if okE and rowE.trade_search then defence[#defence + 1] = rowE else rows[#rows + 1] = row end
					elseif ok then rows[#rows + 1] = row else skipped[#skipped + 1] = n .. ": " .. tostring(row):gsub("^.-:%d+: ", "") end
				end
			end
			table.sort(rows, function(x, y) return (x.typical_gain_pct or 0) > (y.typical_gain_pct or 0) end)
			table.sort(defence, function(x, y) return (x.typical_gain_pct or 0) > (y.typical_gain_pct or 0) end)
			head.defence_results = #defence > 0 and defence or nil
			head.results, head.skipped = rows, #skipped > 0 and skipped or nil
			head.note = "Slots by what a good rare that keeps must_have (4 right affixes, 3 on a jewel, of common tiers at average rolls) gives over the current item in PoB (typical_gain_pct). Offer the player the links of the first ones; call again with one slot for the weights, the ideal item and the check against PoB. Gains of several slots do not add up. defence_results: slots with no line for the objective, weighted by TotalEHP instead (% of EHP). " .. NOTE
			return finish()
		end)
	end

	-- The PoB internals used only here, added to the bridge's own check
	local coreCheck = M.selfcheck
	function M.selfcheck()
		local r = coreCheck()
		local function need(ok, what) if not ok then r.missing[#r.missing + 1] = what; r.compatible = false end end
		need(type(data.itemBases) == "table" and next(data.itemBases) ~= nil, "data.itemBases")
		local jewel = data.itemMods and data.itemMods.Jewel
		local _, jm = next(type(jewel) == "table" and jewel or {})
		need(type(jm) == "table" and type(jm.tradeHashes) == "table", "jewel mods' tradeHashes (trade stat ids)")
		need(pcall(function() assert(type(baseItem("Rusted Cuirass").armourData) == "table") end), "item.armourData (defences of a base)")
		need(pcall(function() assert(next(baseItem("Time-Lost Diamond").affixes)) end), "Time-Lost jewel bases and their affixes")
		return r
	end
end
