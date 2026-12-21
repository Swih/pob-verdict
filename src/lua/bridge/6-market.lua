-- Bridge. What is for sale: listings the player copied, notables on a Megalomaniac, one unique's rolls.
-- Listings (src/listings.mjs reads the text): each one is built as an item and computed in PoB in place of the current
-- one, with the runes the player would put in it, not those it is sold with.
do
	-- Lines of a unique that are its story, not its modifiers
	local flavour
	local function isFlavour(line)
		if not flavour then
			flavour = {}
			for _, e in ipairs(type(data.flavourText) == "table" and data.flavourText or {}) do
				-- The page can put the whole text on one line
				local text = type(e.text) == "table" and e.text or {}
				for _, t in ipairs(text) do flavour[strip(tostring(t)):lower()] = true end
				flavour[strip(table.concat(text, " ")):lower()] = true
			end
		end
		return flavour[line:lower()] or false
	end
	-- Runes that cannot be taken out: they allow one more affix, and keep their socket
	local function locksSocket(line) return line:find("additional Crafted Modifier") ~= nil or line:find("^%+%d+ %a+ Modifiers? allowed") ~= nil end

	local uniques
	local function uniqueNamed(name)
		if not uniques then uniques = {}; for _, u in ipairs(uniqueList()) do uniques[u.name:lower()] = u end end
		return name and uniques[name:lower()] or nil
	end

	-- The item of a listing, with no rune of its own. Returns the item, its sockets, and those a rune keeps for good
	local function listingItem(l)
		if l.item_text then
			local item = parseItem(l.item_text)
			local locked = 0
			for _, ml in ipairs(item.runeModLines or {}) do if locksSocket(strip(ml.line)) then locked = locked + 1 end end
			return item, item.itemSocketCount or 0, locked
		end
		local unique = uniqueNamed(l.name)
		local base = l.base and baseByName(l.base) and baseItem(l.base)
		-- Magic items carry their affixes in the name: "Pyromaniac's Tribal Bow of Haste"
		if not base and l.base then
			local best
			for name in pairs(baseIndex()) do if l.base:find(name, 1, true) and (not best or #name > #best) then best = name end end
			base = best and baseItem(best)
		end
		if not base then error("unknown base '" .. tostring(l.base) .. "'", 0) end
		local raw = { "Rarity: " .. (unique and "UNIQUE" or "RARE"), l.name or "Listing", base.baseName }
		if l.item_level then raw[#raw + 1] = "Item Level: " .. l.item_level end
		if l.radius then raw[#raw + 1] = l.radius end
		-- PoB counts an item that can still be improved at 20% quality
		if base.base.weapon or base.base.armour then raw[#raw + 1] = "Quality: " .. ((l.corrupted or l.mirrored) and (l.quality or 0) or math.max(l.quality or 0, 20)) end
		local lines, sigs, implicits = {}, {}, 0
		for line in tostring(base.base.implicit or ""):gmatch("[^\n]+") do sigs[modSig(line)] = true end
		for _, line in ipairs(l.lines or {}) do
			if not (unique and isFlavour(line)) then
				lines[#lines + 1] = line
				if #lines == implicits + 1 and (sigs[modSig(line)] or line:find("^Grants Skill") or line:find("^Allocates ") and base.type == "Amulet") then implicits = implicits + 1 end
			end
		end
		raw[#raw + 1] = "Implicits: " .. implicits
		for i, line in ipairs(lines) do raw[#raw + 1] = (i <= implicits and line:find("^Allocates ") and "{enchant}" or "") .. line end
		if l.corrupted then raw[#raw + 1] = "Corrupted" end
		local item = newItem(table.concat(raw, "\n"), unique and "UNIQUE" or "RARE")
		local own, locked = 0, 0
		for _, line in ipairs(l.runes or {}) do if line:find("^Bonded:") then own = own + 1 elseif locksSocket(line) then locked = locked + 1 end end
		local normal = unique and newItem(unique.raw, "UNIQUE", true).itemSocketCount or Trade.sockets(base.base) or 0
		if unique and normal == 0 then normal = Trade.sockets(base.base) or 0 end
		-- The page shows sockets as pictures, so the text only tells of those that hold a rune
		return item, math.max(normal, math.min(own + locked, base.base.socketLimit or 0)), locked
	end

	function M.rank_listings(a)
		needBuild()
		local it = build.itemsTab
		return withTemp(gearConfig(a), nil, function()
			local ctx = gearContext(a)
			local main = build.skillsTab.socketGroupList[build.mainSocketGroup]
			local mainSet = main and groupWeaponSet(main) or 1
			local function current(slot) local s = it.slots[slot]; return s and s.selItemId and it.items[s.selItemId] or nil end
			local jewelSlot
			local function slotsFor(item)
				if a.slot and not a.slot:lower():match("^jewels?$") then return { slotOrError(a.slot).slotName } end
				if item.type == "Jewel" then
					-- The socket that holds the same unique, else the one whose jewel gives least
					for id, sock in pairs(it.sockets) do
						local worn = sock.selItemId and it.items[sock.selItemId]
						if worn and worn.title and worn.title == item.title and build.spec.allocNodes[id] then return { "Jewel " .. id } end
					end
					local kind = item.baseName:find("^Time%-Lost") and "lost" or "plain"
					jewelSlot = jewelSlot or {}
					jewelSlot[kind] = jewelSlot[kind] or Trade.pickSocket(ctx, kind == "lost")
					return { jewelSlot[kind] }
				end
				local out = {}
				for _, n in ipairs(GEAR_SLOTS) do
					if (Sets.ofSlot(n) or mainSet) == mainSet and it.slots[n] and it:IsItemValidForSlot(item, n) then out[#out + 1] = n end
				end
				return out
			end
			local ehpW, e0 = a.ehp_weight or 0, ctx.baseFull.TotalEHP or 0
			local t0, budget = os.clock(), a.time_budget_s or 90
			local rows, failed, unread, slotsUsed, done = {}, {}, {}, {}, 0
			for i, l in ipairs(a.listings) do
				if os.clock() - t0 > budget then break end
				done = done + 1
				local ok, r = pcall(function()
					local item, sockets, locked = listingItem(l)
					local missing = {}
					for _, line in ipairs(unsupportedLines(item)) do
						if not isFlavour(line) then missing[#missing + 1] = line; unread[line] = (unread[line] or 0) + 1 end
					end
					local slots, best = slotsFor(item), nil
					if #slots == 0 then error("no slot of this build takes a " .. tostring(item.type), 0) end
					local raw = item:BuildRaw()
					for _, slot in ipairs(slots) do
						local cur = current(slot)
						local x = newItem(raw, item.rarity)
						local free = math.max(0, sockets - locked)
						local key = slot .. ":" .. free
						ctx.kept = ctx.kept or {}
						ctx.kept[key] = ctx.kept[key] or Trade.runesFor(ctx, slot, cur, free)
						-- With no rune to move over, the item keeps the ones it is sold with
						if #ctx.kept[key] > 0 then Trade.setRunes(x, ctx.kept[key]) end
						if cur and x.type == "Amulet" then
							local anoint = cur.enchantModLines[1] and strip(cur.enchantModLines[1].line)
							if anoint and anoint:find("^Allocates ") then
								local had = x.enchantModLines[1] and strip(x.enchantModLines[1].line):find("^Allocates ")
								if had then table.remove(x.enchantModLines, 1) end
								table.insert(x.enchantModLines, 1, { enchant = true, line = anoint })
								x:BuildAndParseRaw()
							end
						end
						local res = ctx.evaluate({ { item = x, slot = slot } })
						res.slot, res.runes = slot, #ctx.kept[key] > 0 and ctx.kept[key] or nil
						local ehp = res.changes and res.changes.TotalEHP and res.changes.TotalEHP.pct or 0
						res.ehp_pct = ehp
						res.score = (res.objective_gain_pct or 0) + (e0 ~= 0 and ehpW * ehp or 0)
						if not best or (res.ok and not best.ok) or (res.ok == best.ok and res.score > best.score) then best = res end
					end
					slotsUsed[best.slot] = (slotsUsed[best.slot] or 0) + 1
					local breaks, stats = {}, {}
					for _, v in ipairs(best.violations or {}) do if not v.already then breaks[#breaks + 1] = v.text; stats[#stats + 1] = v.stat end end
					local level = l.required_level or (item.requirements and item.requirements.level) or 0
					if level > (build.characterLevel or 100) then stats[#stats + 1] = "level" end
					local worn = current(best.slot)
					return {
						n = i, name = l.name or item.title or item.name, stats = stats, worn_now = worn and item.rarity == "RARE" and worn.title == item.title and worn.baseName == item.baseName or nil, base = item.baseName, price = l.price, slot = best.slot, gain_pct = num(best.objective_gain_pct), ehp_pct = num(best.ehp_pct), score = best.score,
						breaks = #breaks > 0 and breaks or nil, corrupted = l.corrupted or nil, in_demand = l.in_demand or nil,
						too_high_level = level > (build.characterLevel or 100) and level or nil, not_counted = #missing > 0 and missing or nil,
						runes = best.runes, locked_sockets = locked > 0 and locked or nil, crit_only = best.crit_only,
						loses = best.loses_passives or best.loses_skills, removes = best.removes, lines = l.lines, site_sum = l.site_sum, item_text = raw,
					}
				end)
				if ok then rows[#rows + 1] = r else failed[#failed + 1] = string.format("%d %s: %s", i, tostring(l.name or "?"), (tostring(r):gsub("^.-:%d+: ", ""))) end
			end
			table.sort(rows, function(x, y) if x.score ~= y.score then return x.score > y.score end return x.n < y.n end)
			-- A listing the player can wear now: nothing broken, level high enough
			local function usable(r) return not r.breaks and not r.too_high_level end
			-- Per currency, the listings that no cheaper one beats: what each step up in price really buys
			local steps, byCur, order = {}, {}, {}
			for _, r in ipairs(rows) do
				if r.price and usable(r) and r.score > 0 then
					local c = r.price.currency
					if not byCur[c] then byCur[c] = {}; order[#order + 1] = c end
					table.insert(byCur[c], r)
				end
			end
			for _, c in ipairs(order) do
				table.sort(byCur[c], function(x, y) if x.price.amount ~= y.price.amount then return x.price.amount < y.price.amount end return x.score > y.score end)
				local top
				for _, r in ipairs(byCur[c]) do
					if not top or r.score > top + 0.05 then top = r.score; steps[#steps + 1] = { n = r.n, name = r.name, price = r.price, gain_pct = r.gain_pct, ehp_pct = r.ehp_pct } end
				end
			end
			-- Nearly as good for much less, in the best one's currency
			local bestRow, near
			for _, r in ipairs(rows) do if usable(r) then bestRow = r; break end end
			for _, r in ipairs(bestRow and bestRow.price and byCur[bestRow.price.currency] or {}) do
				if r ~= bestRow and r.score >= bestRow.score * 0.9 and r.price.amount <= bestRow.price.amount * 0.7 then
					near = string.format(" n°%d %s gives %+.1f%% for %g %s: nearly as much for less.", r.n, r.name, r.gain_pct or 0, r.price.amount, r.price.currency); break
				end
			end
			local limit, shown, breaking, better = a.limit or 8, {}, {}, 0
			for _, r in ipairs(rows) do
				if r.score > 0 and usable(r) then better = better + 1 end
				if usable(r) and #shown < limit then shown[#shown + 1] = r end
			end
			-- What the others miss, counted by constraint: one that stops most of them is worth solving elsewhere
			local why, reasons = {}, {}
			for _, r in ipairs(rows) do
				if not usable(r) then
					if #breaking < 5 and (not shown[1] or r.score > shown[1].score) then breaking[#breaking + 1] = r end
					for _, stat in ipairs(r.stats) do why[stat] = (why[stat] or 0) + 1 end
				end
				r.stats = nil
			end
			for stat, n in pairs(why) do reasons[#reasons + 1] = { constraint = stat, listings = n } end
			table.sort(reasons, function(x, y) if x.listings ~= y.listings then return x.listings > y.listings end return x.constraint < y.constraint end)
			for i, r in ipairs(shown) do if i > 3 then r.item_text = nil end end
			for _, r in ipairs(breaking) do r.item_text = nil end
			for _, r in ipairs(rows) do r.score = ehpW ~= 0 and num(r.score) or nil end
			local missing = {}
			for line, n in pairs(unread) do missing[#missing + 1] = { line = line, listings = n } end
			table.sort(missing, function(x, y) if x.listings ~= y.listings then return x.listings > y.listings end return x.line < y.line end)
			while #missing > 12 do table.remove(missing) end
			local worn = {}
			for slot in pairs(slotsUsed) do local cur = current(slot); worn[slot] = cur and (cur.title or cur.name) or "empty" end
			local top = shown[1]
			return {
				verdict = top and (top.gain_pct or 0) > 0 and string.format("Best of the page: n°%d %s (%+.1f%% %s, %+.1f%% EHP)%s. %s %d of %d beat the current item and keep the constraints.", top.n, top.name, top.gain_pct, ctx.objective, top.ehp_pct or 0,
					top.price and string.format(", listed %g %s", top.price.amount, top.price.currency) or "", near or "", better, #rows) or string.format("None of these %d listings beats the current item while keeping the constraints.", #rows),
				objective = ctx.objective, base_value = num(ctx.b0), enemy = enemyInfo(), listings = #a.listings, computed = done, replaces = worn,
				ranking = shown, better_but_break = #breaking > 0 and breaking or nil, left_out_by = #reasons > 0 and reasons or nil, price_steps = #steps > 0 and steps or nil,
				not_counted = #missing > 0 and missing or nil, not_computed = #failed > 0 and failed or nil, crit_only_warning = Crit.shown(ctx, shown, breaking),
				note = (done < #a.listings and "Time budget reached: not every listing was computed. " or "") ..
					"Each listing was computed in PoB in place of the current item. n: its place on the page. Its own runes are left out and the current item's go in its sockets (runes; an ordinary rare has 1, 2 on body armour and two-handed weapons), so a listing does not look better for the runes it is sold with; an item that is not corrupted counts at 20% quality. " ..
					"price: as the seller wrote it. price_steps: in each currency, the listings that no cheaper one beats; the best buy is often the last step that still gains much. better_but_break: stronger, but a constraint breaks or the level is too high; left_out_by: how many listings each constraint stops (another piece may bring what they lack). worn_now: the item the player already wears. not_counted: lines PoB cannot read, worth nothing here: say it to the player. in_demand: someone else is buying it. " ..
					"Before they buy, pob_compare_gear with item_text (and 'owned' items) checks the first ones; the page may have changed since it was copied. Nothing was changed.",
			}
		end)
	end
end

-- Notables an anoint or a Megalomaniac can give, and one unique's variable lines, weighted for this build
do
	local ALLOCATES = "enchant.stat_2954116742|"
	local MAX_FILTERS = 33 -- 200 points for a search, 54 of them for the weighted group, 4 per line
	-- The trade site knows them all; PoB's recipes do not cover the newest tree
	function Trade.notables()
		local list, known = {}, Trade.siteStats()
		for id, node in pairs(build.spec.tree.nodes) do
			local listed = known and known[ALLOCATES .. id] or (not known and node.recipe and #node.recipe >= 1)
			if listed and node.dn and build.spec.nodes[id] then list[#list + 1] = { id = id, name = node.dn, node = node } end
		end
		table.sort(list, function(x, y) return x.name < y.name end)
		return list
	end
	local function pct(v, base) return base ~= 0 and (v - base) / math.abs(base) * 100 or 0 end

	-- pob_rank_mods kind 'notables': each notable the tree does not have, alone, and a search for a Megalomaniac that has them
	function M.rank_notables(a)
		needBuild()
		return withTemp(gearConfig(a), nil, function()
			local ctx = gearContext(a)
			local full, e0, w = ctx.useFull or ctx.fullBuild, ctx.baseFull.TotalEHP or 0, a.ehp_weight or 0
			local now = full and ctx.baseFull or ctx.base
			-- Those an item gives already count for nothing more
			local given = {}
			for _, e in ipairs(equippedItems()) do
				if e.active then for _, m in ipairs(e.item.modList or (e.item.slotModList and e.item.slotModList[1]) or {}) do
					if m.name == "GrantedPassive" then
						local ok, nodes = pcall(build.spec.ResolveGrantedPassiveNodes, build.spec, m.value)
						for _, node in ipairs(ok and nodes or {}) do given[node.id] = e.slot end
					end
				end end
			end
			local all, rows, t0, done, freed = Trade.notables(), {}, os.clock(), 0, {}
			for _, x in ipairs(all) do
				if os.clock() - t0 > (a.time_budget_s or 60) then break end
				done = done + 1
				if given[x.id] then freed[#freed + 1] = { id = x.id, name = x.name, slot = given[x.id] }
				elseif not build.spec.allocNodes[x.id] then
					local ok, out = pcall(ctx.calcFunc, { addNodes = { [build.spec.nodes[x.id]] = true } }, full)
					if ok then
						local r = ctx.result(out, full)
						local ehp = e0 ~= 0 and pct(out.TotalEHP or 0, e0) or 0
						rows[#rows + 1] = { node_id = x.id, name = x.name, gain_pct = num(pct(out[ctx.objective] or 0, now[ctx.objective] or 0)), ehp_pct = num(ehp),
							score = pct(out[ctx.objective] or 0, now[ctx.objective] or 0) + w * ehp, effect = strip(table.concat(x.node.sd or {}, " / ")),
							conditions = nodeConditions(build.spec.nodes[x.id]), breaks = not r.ok and r.violations or nil, crit_only = r.crit_only }
					end
				end
			end
			table.sort(rows, function(x, y) if x.score ~= y.score then return x.score > y.score end return x.name < y.name end)
			local top = rows[1] and rows[1].score or 0
			local filters = {}
			local function add(id, weight) if #filters < MAX_FILTERS then filters[#filters + 1] = { id = ALLOCATES .. id, value = { weight = math.floor(weight * 10 + 0.5) / 10 } } end end
			-- A notable the anoint gives now: on the jewel it frees the anoint for the best one of the list
			for _, x in ipairs(freed) do if x.slot == "Amulet" and top >= 0.1 then add(x.id, top) end end
			for _, r in ipairs(rows) do if r.score >= 0.1 and not r.breaks then add(r.node_id, r.score) end end
			local shown = {}
			for i = 1, math.min(#rows, a.limit or 15) do if rows[i].score > 0 then shown[#shown + 1] = rows[i] end end
			for _, r in ipairs(rows) do r.score = w ~= 0 and num(r.score) or nil end
			local min = math.floor(top * 0.75 * 10 + 0.5) / 10
			return {
				objective = ctx.objective, base_value = num(ctx.b0), enemy = enemyInfo(), candidates = #all, evaluated = done, results = shown, given_by_items = #freed > 0 and freed or nil,
				min_sum = #filters > 0 and min or nil,
				trade_search = #filters > 0 and { status = { option = "securable" }, name = "Megalomaniac", type = "Diamond", stats = { { type = "weight", value = { min = min }, filters = filters } } } or nil,
				crit_only_warning = Crit.shown(ctx, shown),
				note = (done < #all and "Time budget reached: not every notable was computed. " or "") ..
					"Each notable an anoint or a Megalomaniac can give, added alone in PoB (no path, no point). trade_search: Megalomaniacs, the sum of the gains of their notables here (min_sum: three quarters of the best one). given_by_items: already on an item; the anoint's own one is in the search at the best notable's worth, since it frees the anoint. " ..
					"conditions: what must hold for it to count. PoB gives nothing for recovery on kill or leech, area cleared and similar effects: a notable absent here is not proven useless. Gains of several notables do not add up: test the jewel with pob_compare_gear.",
			}
		end)
	end

	-- The explicit stat ids of the site by text, as an item shows it. The text has "(Local)" on the ones a weapon or an
	-- armour applies to itself.
	local explicit
	local function statIds(line, isLocal)
		if not explicit then
			explicit = {}
			for id, text in pairs(Trade.siteStats() or {}) do
				if id:find("^explicit%.") then
					local key = tostring(text):lower():gsub("^%+", ""):gsub("%s+", " ")
					if not explicit[key] or id < explicit[key] then explicit[key] = id end
				end
			end
		end
		local key = modSig(line):gsub("^%+", ""):gsub("%s+", " ")
		return isLocal and explicit[key .. " (local)"] or explicit[key] or explicit[key .. " (local)"]
	end

	-- pob_trade_search unique: the unique's name, and a sum that weighs the lines that vary from one copy to another
	function Trade.uniqueSearch(a)
		needBuild()
		local it, found = build.itemsTab, nil
		for _, u in ipairs(uniqueList()) do if u.name:lower() == a.unique:lower() then found = u end end
		-- A unique this PoB does not know yet, but that the build has: its own lines, with rolls 15% around them
		local guessed = false
		for _, item in pairs(not found and it.items or {}) do
			if (item.rarity == "UNIQUE" or item.rarity == "RELIC") and tostring(item.title):lower() == a.unique:lower() and item.baseName then
				local raw = { "Rarity: UNIQUE", item.title, item.baseName, "Implicits: " .. #(item.implicitModLines or {}) }
				for _, ml in ipairs(item.implicitModLines or {}) do raw[#raw + 1] = strip(ml.line) end
				for _, ml in ipairs(item.explicitModLines or {}) do
					raw[#raw + 1] = (strip(ml.line):gsub("%d+%.?%d*", function(n)
						local v = tonumber(n)
						if n:find("%.") then return string.format("(%.1f-%.1f)", v * 0.85, v * 1.15) end
						return v >= 4 and string.format("(%d-%d)", math.floor(v * 0.85), math.ceil(v * 1.15)) or n
					end))
				end
				found, guessed = { name = item.title, base = item.baseName, raw = table.concat(raw, "\n") }, true
			end
		end
		if not found then uniqueItem(a.unique) end
		return withTemp(gearConfig(a), nil, function()
			local ctx = gearContext(a)
			local item = newItem(found.raw, "UNIQUE", true)
			local slot = a.slot and not a.slot:lower():match("^jewels?$") and slotOrError(a.slot).slotName
			if not slot and item.type == "Jewel" then slot = Trade.pickSocket(ctx, item.baseName:find("^Time%-Lost") ~= nil) end
			slot = slot or itemSlot(item)
			local cur = it.slots[slot] and it.items[it.slots[slot].selItemId]
			-- Variants are either versions of the unique (the current one counts) or lines a copy draws among many
			local picks = item.hasAltVariant and 2 or 1
			for _, k in ipairs({ "hasAltVariant2", "hasAltVariant3", "hasAltVariant4", "hasAltVariant5" }) do if item[k] then picks = picks + 1 end end
			if item.variantGroups and next(item.variantGroups) then picks = 0; for _ in pairs(item.variantGroups) do picks = picks + 1 end end
			local versions = false
			for _, v in ipairs(item.variantList or {}) do if tostring(v):find("^Pre ") or tostring(v):find("^Current") then versions = true end end
			local draws = item.variantList and #item.variantList > 1 and not versions
			local fixed, vary, seen = {}, {}, {}
			for _, ml in ipairs(item.explicitModLines or {}) do
				local line = strip(ml.line)
				if line == "" or (ml.versionList and not ml.versionList[item.selectedVersion or 0]) then -- PoB's "None" choice, a line of an older version
				elseif ml.variantList and draws then
					if not seen[line] then seen[line] = true; vary[#vary + 1] = { line = line, drawn = true, group = ml.variantGroupList and next(ml.variantGroupList) or nil } end
				elseif Skill.lineOn(item, ml) then
					local at = #fixed + 1
					fixed[at] = line
					if line:find("%(%-?[%d%.]+%-%-?[%d%.]+%)") then vary[#vary + 1] = { line = line, at = at } end
				end
			end
			local imp = {}
			for _, ml in ipairs(item.implicitModLines or {}) do if Skill.lineOn(item, ml) then imp[#imp + 1] = itemLib.applyRange(strip(ml.line), 0.5) end end
			local isLocal = item.base.weapon ~= nil or item.base.armour ~= nil
			local names = cur and cur.type == item.type and Trade.runesFor(ctx, slot, cur, item.itemSocketCount or 0) or {}
			local function make(lines)
				local raw = { "Rarity: UNIQUE", found.name, found.base, "Item Level: 80", isLocal and "Quality: 20" or "Implicits: " .. #imp }
				if isLocal then raw[#raw + 1] = "Implicits: " .. #imp end
				for _, l in ipairs(imp) do raw[#raw + 1] = l end
				for _, l in ipairs(lines) do raw[#raw + 1] = l end
				local x = newItem(table.concat(raw, "\n"), "UNIQUE")
				if #names > 0 then Trade.setRunes(x, names) end
				return x
			end
			local ehpW, e0 = a.ehp_weight or 0, ctx.baseFull.TotalEHP or 0
			local last
			local function worth(lines)
				last = ctx.evaluate({ { item = make(lines), slot = slot } })
				return (last.objective_gain_pct or 0) + (ehpW ~= 0 and last.changes and last.changes.TotalEHP and ehpW * (last.changes.TotalEHP.pct or 0) or 0)
			end
			-- The fixed lines at average rolls; 'over' puts one of them at another roll, 'extra' adds drawn lines
			local function lines(over, roll, extra)
				local out = {}
				for i, l in ipairs(fixed) do out[i] = itemLib.applyRange(l, over == i and roll or 0.5) end
				for _, l in ipairs(extra or {}) do out[#out + 1] = l end
				return out
			end
			local value = Trade.siteValue
			local base = worth(lines())
			local weighted, unknown = {}, {}
			for _, v in ipairs(vary) do
				local id = statIds(v.line, isLocal)
				local top, low = itemLib.applyRange(v.line, 1), itemLib.applyRange(v.line, 0)
				local hi, lo, w = value(top) or 1, value(low) or 0, 0
				if v.drawn then w = (worth(lines(nil, nil, { itemLib.applyRange(v.line, 0.5) })) - base) / (value(itemLib.applyRange(v.line, 0.5)) or 1)
				elseif hi ~= lo then w = (worth(lines(v.at, 1)) - worth(lines(v.at, 0))) / (hi - lo) end
				local best = math.max(hi * w, lo * w)
				if not id or not (value(top) or v.drawn) then unknown[#unknown + 1] = v.line
				elseif math.abs(w * (v.drawn and hi or hi - lo)) >= 0.1 then
					weighted[#weighted + 1] = { line = v.line, id = id, weight = w, drawn = v.drawn, group = v.group, spread = math.abs(w * (v.drawn and hi or hi - lo)), mid = value(itemLib.applyRange(v.line, 0.5)) or 1, best = best }
				end
			end
			table.sort(weighted, function(x, y) if x.spread ~= y.spread then return x.spread > y.spread end return x.line < y.line end)
			while #weighted > MAX_FILTERS do table.remove(weighted) end
			-- The sum that equals the build as it is now: read on an average copy (with its best drawn lines)
			local extra, midSum, perfect, n, full = {}, 0, 0, 0, {}
			for _, x in ipairs(weighted) do
				if not x.drawn then midSum, perfect = midSum + x.weight * x.mid, perfect + x.best
				elseif x.weight > 0 and n < picks and not (x.group and full[x.group]) then n = n + 1; if x.group then full[x.group] = true end; extra[n] = itemLib.applyRange(x.line, 0.5); midSum, perfect = midSum + x.weight * x.mid, perfect + x.best end
			end
			local average = worth(lines(nil, nil, extra))
			local typical = last
			local beat = midSum - average
			local min = a.min_sum or math.max(0, math.floor((draws and midSum * 0.6 or midSum) * 10 + 0.5) / 10)
			local filters, rows = {}, {}
			for i, x in ipairs(weighted) do
				local wgt = tonumber(string.format("%.3g", x.weight))
				filters[i] = { id = x.id, value = { weight = wgt } }
				rows[i] = { line = x.line, weight = wgt, worth_of_the_spread_pct = num(x.spread) }
			end
			local query = { status = { option = a.in_person and "available" or "securable" }, name = found.name, type = found.base }
			if #filters > 0 then query.stats = { { type = "weight", value = { min = min }, filters = filters } } else query.stats = { { type = "and", filters = {} } } end
			if a.budget then query.filters = { trade_filters = { filters = { price = { max = a.budget.max, option = a.budget.currency } } } } end
			local breaks = {}
			for _, v in ipairs(typical.violations or {}) do if not v.already then breaks[#breaks + 1] = v.text end end
			return {
				objective = ctx.objective, enemy = enemyInfo(), unique = found.name, base = found.base, slot = slot, replaces = cur and (cur.title or cur.name) or nil,
				average_copy_gain_pct = num(average), breaks = #breaks > 0 and breaks or nil, lines_drawn = draws and picks or nil,
				affinities_not_counted = vary[1] and vary[1].line:find("Affinity$") and Skill.affinities(true) or nil,
				rolls_guessed = guessed and "This PoB has no data for this unique: the lines are those of the player's own copy, with rolls guessed 15% around them. The weights are right, average_sum and perfect_sum are only an idea." or nil,
				lines = rows, sum_to_beat = num(beat), min_sum = #filters > 0 and min or nil, average_sum = num(midSum), perfect_sum = num(perfect), not_in_the_search = #unknown > 0 and unknown or nil, trade_search = query,
				note = "The search names the unique; its Sum adds the lines that vary, weighted by their worth to this build in PoB. A listing's Sum minus sum_to_beat is about its gain in % over the item worn now. average_copy_gain_pct: PoB's result for an average copy" .. (draws and " with the best lines a copy can draw" or "") .. ". " ..
					"Lines left out are fixed, worth nothing in PoB, or unknown to the site (not_in_the_search): a line PoB does not count can still matter to the player. Give trade_search as a link, never fetch it; pob_rank_listings then ranks the page the player copies.",
			}
		end)
	end
end
