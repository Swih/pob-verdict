-- Bridge. Plans: tree respec, explain, config, support gems, build comparison, export, the JSON entry point.
-- The parts run as one Lua chunk in file order (engine-worker.mjs), so each sees the locals of the earlier ones.
-- Passive tree respec: free the points that are worth least, then spend them (and any extra points) where they are
-- worth most, step by step on the real tree, each step computed in PoB. Greedy with lazy re-evaluation, so it is
-- fast enough on endgame builds; it finds good respecs, not a proven optimum.
-- A tree given as nodes to take and nodes to free (the exact optimizer's answer), set as is: no path search.
-- PoB drops the nodes it cannot connect to the class start: then the tree is refused.
local function applySelection(spec, sel)
	local freedN, addedN = 0, 0
	for _, id in ipairs(sel.remove or {}) do
		local n = spec.nodes[tonumber(id)]
		if n and n.alloc then
			if n.isAttribute then spec.hashOverrides[n.id] = nil end
			spec:DeallocSingleNode(n)
			freedN = freedN + 1
		end
	end
	for _, id in ipairs(sel.add or {}) do
		local n = spec.nodes[tonumber(id)]
		if not n then error("Unknown node id " .. tostring(id), 0) end
		if not n.alloc then
			n.alloc, n.allocMode = true, 0
			spec.allocNodes[n.id] = n
			if n.isAttribute then spec:SwitchAttributeNode(n.id, spec.attributeIndex or 1) end
			addedN = addedN + 1
		end
	end
	local want = {}
	for id, n in pairs(spec.allocNodes) do want[id] = n end
	spec:BuildAllDependsAndPaths()
	-- PoB drops nodes it cannot connect to the class start: the tree asked for must survive whole
	local dropped = {}
	for id, n in pairs(want) do if not spec.allocNodes[id] then dropped[#dropped + 1] = tostring(n.dn) .. " (" .. id .. ")" end end
	if #dropped > 0 then error("PoB cannot connect this tree to the class start; it drops " .. #dropped .. " nodes: " .. table.concat(dropped, ", ", 1, math.min(#dropped, 12)), 0) end
	return freedN, addedN
end

function M.optimize_tree(a)
	needBuild()
	local spec = build.spec
	local startKey, startNodes = treeKey(), {}
	for id, node in pairs(spec.allocNodes) do startNodes[id] = node end
	local removeN, extraN = a.remove_points or 0, a.extra_points or 0
	local forcing = a.allocate and #a.allocate > 0
	if removeN + extraN <= 0 and not forcing then error("Give remove_points (points to free and spend again), extra_points (new points to spend) and/or allocate (nodes to take)", 0) end
	local state = spec:CreateUndoState()
	local prevMode, prevAttr = spec.allocMode, spec.attributeIndex
	local keep = {}
	for _, id in ipairs(a.keep or {}) do keep[tonumber(id)] = true end
	local avoid = {}
	for _, id in ipairs(a.avoid or {}) do avoid[tonumber(id)] = true end
	local function nb(node)
		local stats, cond = {}, false
		for _, line in ipairs(node.sd or {}) do stats[#stats + 1] = strip(line); cond = cond or isConditional(stats[#stats]) end
		local needs = nodeConditions(node)
		return { id = node.id, name = node.dn, type = node.type, stats = #stats > 0 and stats or nil, conditional = (cond or needs) and true or nil, conditions = needs }
	end
	-- Described now: a freed attribute node loses its choice (Intelligence…) and reads "+5 to any Attribute"
	local startBrief = {}
	for id, node in pairs(startNodes) do startBrief[id] = nb(node) end
	-- Plan the tree around items the player will equip (they stay equipped during the whole search)
	local equips = a.equip and override({ equip = a.equip }).equips or nil
	local equipped
	if equips then
		equipped = {}
		for _, e in ipairs(equips) do equipped[#equipped + 1] = tostring(e.item.name):gsub(",.*$", "") .. " (" .. tostring(e.slot) .. ")" end
	end
	local preEquipOut -- the stats before the items to equip: a minimum they break is named as such
	local ok, res = pcall(withTemp, gearConfig(a), a.gems, function() local function search()
		spec.allocMode = 0
		spec.attributeIndex = attributeIndex(a.attribute) or attributeIndex(lackingAttribute()) or prevAttr or 1
		-- By default a respec may not cost defences: Life, Energy Shield and EHP stay within defence_tolerance_pct
		local tol = a.defence_tolerance_pct or 0
		local ctx0 = gearContext(a)
		-- With a defensive objective, damage nodes all cost 0 of it: break ties by the damage they carry
		-- (Full DPS when the build uses it: the main skill can be a small part of the damage)
		local secondary = a.protect
		if not secondary and not ctx0.objective:find("DPS") then secondary = ctx0.fullBuild and "FullDPS" or "CombinedDPS" end
		local cons, userMin = {}, (a.constraints or {}).min or {}
		for k, v in pairs(a.constraints or {}) do cons[k] = v end
		cons.min = {}
		for k, v in pairs(userMin) do cons.min[k] = v end
		if tol < 100 then
			for _, stat in ipairs({ "Life", "EnergyShield", "TotalEHP" }) do
				local v0 = ctx0.baseFull[stat]
				if type(v0) == "number" and v0 > 0 and not cons.min[stat] then cons.min[stat] = v0 * (1 - tol / 100) - 0.5 end
			end
		end
		-- protect_tolerance_pct turns the protected stat into a floor: no step may take it below that share of its start
		if secondary and a.protect_tolerance_pct and not cons.min[secondary] then
			local v0 = ctx0.baseFull[secondary]
			if type(v0) == "number" and v0 > 0 then cons.min[secondary] = v0 * (1 - a.protect_tolerance_pct / 100) - 0.5 end
		end
		a.constraints = cons
		local ctx = gearContext(a)
		local objective, useFull, c = ctx.objective, ctx.useFull, ctx.c
		local useFull2 = useFull or secondary == "FullDPS" or cons.min.FullDPS ~= nil
		local startOut = useFull2 and ctx.baseFull or ctx.base
		-- A step may not break a constraint that held at the start, nor go further below a minimum already missed
		local startBad = {}
		for _, v in ipairs(violations(startOut, c)) do startBad[v.stat] = v.value or 0 end
		local function worse(out)
			for _, v in ipairs(violations(out, c)) do
				if not startBad[v.stat] or (v.value or 0) < startBad[v.stat] - 1e-6 then return true end
			end
			return false
		end
		-- Screening: many candidates are ranked with a calc without Full DPS (one skill instead of all, 3 to 5 times
		-- cheaper), then the best are computed exactly. With a Full DPS objective the screen makes the skill that deals
		-- the most Full DPS the main skill for that calc.
		local screening, screenSkill = useFull2, nil
		if screening and objective == "FullDPS" then
			local o0, bestV = ctx.baseFull, 0
			for i, src in pairs(fullDpsSources(o0)) do
				local e = o0.SkillDPS and o0.SkillDPS[i]
				local v = e and (e.dps or 0) * (e.count or 1) or 0
				if src.group and v > bestV then bestV, screenSkill = v, src end
			end
			if not screenSkill then screening = false end
		end
		local function screenCalc(calc, o)
			if not screenSkill then return calc(o, false) end
			local g = build.skillsTab.socketGroupList[screenSkill.group]
			local sg, sa = build.mainSocketGroup, g.mainActiveSkill
			build.mainSocketGroup, g.mainActiveSkill = screenSkill.group, screenSkill.active_skill or sa
			local okS, out = pcall(calc, o, false)
			build.mainSocketGroup, g.mainActiveSkill = sg, sa
			if not okS then error(out, 0) end
			return out
		end
		local function screenValue(out) return (screenSkill and out.CombinedDPS or out[objective]) or 0 end
		-- Constraints the screen can check (Full DPS minimums wait for the exact calc)
		local function screenWorse(out)
			for _, v in ipairs(violations(out, c)) do
				if out[v.stat] ~= nil and (not startBad[v.stat] or (v.value or 0) < startBad[v.stat] - 1e-6) then return true end
			end
			return false
		end
		local unmetMin = {}
		for stat, min in pairs(userMin) do
			if startBad[stat] and stat ~= objective then
				local pv = preEquipOut and (stat == "ManaNetPerSecond" and ((preEquipOut.ManaRegenRecovery or 0) + (preEquipOut.ManaLeechGainRate or 0) - (preEquipOut.ManaPerSecondCost or 0)) or preEquipOut[stat])
				if type(pv) == "number" and pv >= min then
					unmetMin[#unmetMin + 1] = string.format("%s is %.1f with the items to equip (%.1f without them, minimum %.1f): the equip breaks it. The search will not lower it further, but does not try to raise it: to find the nodes that restore it, run pob_optimize_tree with the same equip and objective %s, then compare the plans with pob_what_if (same equip).", stat, startBad[stat], pv, min, stat)
				else
					unmetMin[#unmetMin + 1] = string.format("%s is %.1f, already below the minimum %.1f: the search will not lower it further, but does not try to raise it (repair: true fixes it)", stat, startBad[stat], min)
				end
			end
		end
		local t0, budget = os.clock(), a.time_budget_s or 60
		local function timeLeft() return os.clock() - t0 < budget end
		local function near(x, y, b) return math.abs(x - y) <= 1e-6 * math.max(1, math.abs(b)) end
		local offCfg, offList = enemyConditionsOff()
		local function offValue()
			return withTemp(offCfg, nil, function() return miscCalc()({}, useFull)[objective] or 0 end)
		end
		local offBefore = offCfg and offValue()

		-- 0. Nodes the player wants (a jewel socket, a notable): taken first with their path, then kept.
		-- By default as many points are freed as they cost, so the plan fits the points the tree had.
		local forced, allocCost, freed, stopped, points, used, swaps = {}, 0, 0, {}, 0, 0, 0
		if a.selection then
			-- The exact optimizer's tree, computed and reported like the greedy one
			freed, used = applySelection(spec, a.selection)
			points = freed + extraN
			for _, id in ipairs(a.allocate or {}) do
				local node = spec.nodes[tonumber(id)]
				if node and node.alloc then forced[#forced + 1] = node.dn end
			end
		else
		for _, id in ipairs(a.allocate or {}) do
			local node = spec.nodes[tonumber(id)]
			if not node then error("Unknown node id " .. tostring(id) .. " (pob_search_tree finds ids)", 0) end
			if not node.alloc then
				if not node.path or #node.path == 0 then error("Node " .. tostring(id) .. " (" .. tostring(node.dn) .. ") cannot be reached from this tree", 0) end
				allocCost = allocCost + #node.path
				for _, p in ipairs(node.path) do keep[p.id] = true end
				spec:AllocNode(node)
			end
			keep[node.id] = true
			forced[#forced + 1] = node.dn
		end
		if forcing and a.remove_points == nil then removeN = allocCost end

		-- 1. Free points: lowest loss per point first; constraints must not get worse.
		local est, est2 = {}, {}
		-- Removing a node also frees the nodes that hang on it (leavesWith): none of them may be kept,
		-- and keystones stay unless allowed (PoB often gives them no value, yet they define the build)
		local function removable(node)
			if not (node.alloc and node.type ~= "ClassStart" and node.type ~= "AscendClassStart" and not node.isFreeAllocate
				and not node.isMultipleChoiceOption and (node.allocMode or 0) == 0
				and (a.include_ascendancy or not node.ascendancyName) and node.depends and #node.depends > 0) then return false end
			for _, dep in ipairs(leavesWith(node)) do
				if keep[dep.id] or (dep.type == "Keystone" and not a.allow_keystone_removal) or (dep.ascendancyName and not a.include_ascendancy) then return false end
			end
			return true
		end
		local first = true
		local refunds = 0
		while refunds < removeN and timeLeft() do
			local calc = Crit.wrap(miscCalc())
			local base = calc({}, useFull2)
			local b, b2 = base[objective] or 0, secondary and base[secondary] or 0
			local function lossOf(node)
				local o = { removeNodes = {} }
				for _, dep in ipairs(leavesWith(node)) do o.removeNodes[dep] = true; o.removeNodes[dep.id] = true end
				local out = calc(o, useFull2)
				if worse(out) then return math.huge, math.huge end
				return (b - (out[objective] or 0)) / #node.depends, secondary and (b2 - (out[secondary] or 0)) / #node.depends or 0
			end
			local function less(x, y)
				local lx, ly = est[x] or math.huge, est[y] or math.huge
				if lx ~= math.huge and ly ~= math.huge and near(lx, ly, b) then return (est2[x] or 0) < (est2[y] or 0) end
				return lx < ly
			end
			local cands = {}
			for _, node in pairs(spec.allocNodes) do
				if removable(node) and #leavesWith(node) <= removeN - refunds then cands[#cands + 1] = node end
			end
			if #cands == 0 then
				stopped[#stopped + 1] = string.format("Freed %d of %d points: no other node can be removed (keystones, ascendancy, kept nodes and nodes that others hang on stay, and a removal must fit the points left)", freed, removeN)
				break
			end
			if first then
				for _, node in ipairs(cands) do if timeLeft() then est[node], est2[node] = lossOf(node) end end
				first = false
			end
			table.sort(cands, less)
			-- Lazy: losses rarely drop, so re-check the few cheapest and take the best of them
			local best
			for i = 1, math.min(8, #cands) do
				est[cands[i]], est2[cands[i]] = lossOf(cands[i])
				if not best or less(cands[i], best) then best = cands[i] end
			end
			if not best or est[best] == math.huge then
				-- What the next removal would cost: the one that loses least, and the constraint it breaks
				local nextNote = ""
				local nb_, nl_, nv_
				for i = 1, math.min(8, #cands) do
					local o = { removeNodes = {} }
					for _, dep in ipairs(leavesWith(cands[i])) do o.removeNodes[dep] = true; o.removeNodes[dep.id] = true end
					local okN, out = pcall(calc, o, useFull2)
					if okN then
						local l = b - (out[objective] or 0)
						if not nl_ or l < nl_ then
							local t = {}
							for _, v in ipairs(violations(out, c)) do if not startBad[v.stat] or (v.value or 0) < startBad[v.stat] - 1e-6 then t[#t + 1] = v.text end end
							nb_, nl_, nv_ = cands[i], l, t
						end
					end
				end
				if nb_ and nv_ and #nv_ > 0 then
					nextNote = string.format(". Next would be %s (%d, %s %+.1f%%), which breaks: %s", tostring(nb_.dn), nb_.id, objective,
						b ~= 0 and -nl_ / math.abs(b) * 100 or 0, table.concat(nv_, "; "))
				end
				stopped[#stopped + 1] = string.format("Freed %d of %d points: every other removal breaks a constraint%s%s", freed, removeN,
					secondary and (" or lowers " .. secondary .. " below its floor (protect_tolerance_pct)") or "", nextNote)
				break
			end
			-- A weapon set's node that goes too is one more refund, but gives no point for the rest of the tree
			refunds, freed = refunds + #leavesWith(best), freed + #best.depends
			spec:DeallocNode(best)
		end

		-- 2. Spend points: best gain per point, re-evaluating nodes whose path changed and the current leaders.
		points, used = freed + extraN - allocCost, 0
		if points < 0 then
			stopped[#stopped + 1] = string.format("The allocated nodes cost %d points and only %d were freed: the plan is %d points over the tree's budget", allocCost, freed + extraN, -points)
		end
		local gains, sgains = {}, {}
		local function addable(node)
			if node.alloc or not node.path or #node.path == 0 or node.type == "ClassStart" or node.type == "AscendClassStart"
				or node.isAttribute or node.isQuestReward or node.isMultipleChoiceOption or (not a.include_ascendancy and node.ascendancyName) then return false end
			for _, p in ipairs(node.path) do if avoid[p.id] then return false end end
			return true
		end
		while used < points and timeLeft() do
			local calc = Crit.wrap(miscCalc())
			local base = calc({}, useFull2)
			local b, b2 = base[objective] or 0, secondary and base[secondary] or 0
			local function gainOf(node)
				local set = {}
				for _, p in ipairs(node.path) do set[p] = true end
				local out = calc({ addNodes = set }, useFull2)
				local g = worse(out) and -math.huge or ((out[objective] or 0) - b) / #node.path
				-- A tiny share of the secondary gain breaks ties between equal nodes
				if g > -math.huge and secondary then g = g + 1e-9 * math.max(1, math.abs(b)) * ((out[secondary] or 0) - b2) / math.max(1, math.abs(b2)) end
				gains[node] = { g = g, len = #node.path }
				return g
			end
			local cands = {}
			for _, node in pairs(spec.nodes) do
				-- A path to a small node further than 2 points is rarely worth its points: the greedy steps still take
				-- small nodes one by one when they are close
				if addable(node) and #node.path <= points - used and (node.type ~= "Normal" or #node.path <= 2) then cands[#cands + 1] = node end
			end
			table.sort(cands, function(x, y) return #x.path < #y.path end)
			local best
			if screening then
				-- Relative gain per point from the screen; values of paths that did not change are kept between steps
				local sb = screenValue(screenCalc(calc, {}))
				for _, node in ipairs(cands) do
					local s0 = sgains[node]
					if (not s0 or s0.len ~= #node.path) and timeLeft() then
						local set = {}
						for _, p in ipairs(node.path) do set[p] = true end
						local out = screenCalc(calc, { addNodes = set })
						sgains[node] = { len = #node.path, g = screenWorse(out) and -math.huge or (screenValue(out) - sb) / math.max(1e-9, math.abs(sb)) / #node.path }
					end
				end
				table.sort(cands, function(x, y)
					local gx, gy = sgains[x] and sgains[x].g or -math.huge, sgains[y] and sgains[y].g or -math.huge
					if gx ~= gy then return gx > gy end
					return x.id < y.id
				end)
				local bestG
				for i = 1, math.min(16, #cands) do
					if not sgains[cands[i]] or sgains[cands[i]].g == -math.huge or not timeLeft() then break end
					local g = gainOf(cands[i])
					if g > 0 and (not bestG or g > bestG + 1e-12) then best, bestG = cands[i], g end
				end
			else
				for _, node in ipairs(cands) do
					local g = gains[node]
					if (not g or g.len ~= #node.path) and timeLeft() then gainOf(node) end
				end
				table.sort(cands, function(x, y)
					local gx, gy = gains[x] and gains[x].g or -math.huge, gains[y] and gains[y].g or -math.huge
					if gx ~= gy then return gx > gy end
					return x.id < y.id
				end)
				for i = 1, #cands do
					local g = gainOf(cands[i])
					local nextG = cands[i + 1] and gains[cands[i + 1]] and gains[cands[i + 1]].g or -math.huge
					if g > 0 and g >= nextG then best = cands[i]; break end
					if i >= 12 or not timeLeft() then break end
				end
			end
			if not best then
				for _, node in ipairs(cands) do
					if gains[node] and gains[node].g > 0 and (not best or gains[node].g > gains[best].g) then best = node end
				end
			end
			if not best then
				stopped[#stopped + 1] = string.format("Spent %d of %d points: no reachable node raises %s without breaking a constraint", used, points, objective)
				break
			end
			used = used + #best.path
			spec:AllocNode(best)
		end

		-- 3. Polish: one-point swaps between an allocated leaf and a node next to the tree, while one raises the objective.
		-- The greedy steps cannot undo an early choice; this catches the cheap cases.
		if removeN > 0 then
			for _ = 1, 4 do
				if not timeLeft() then break end
				local calc = Crit.wrap(miscCalc())
				local base = calc({}, useFull2)
				local b = base[objective] or 0
				-- Leaf losses and neighbour gains are ranked (screened when that is cheaper); each swap is then computed exactly
				local function rank(o)
					if screening then local out = screenCalc(calc, o); return screenValue(out), screenWorse(out) end
					local out = calc(o, useFull2)
					return out[objective] or 0, worse(out)
				end
				local rb = rank({})
				local refunded = 0
				for id in pairs(startNodes) do if not spec.allocNodes[id] then refunded = refunded + 1 end end
				-- Leaves that free one point, cheapest first. A swap may not refund a node the tree had unless it takes back
				-- one: the respec stays within the points the player asked to change.
				local leaves = {}
				for _, node in pairs(spec.allocNodes) do
					if removable(node) and #leavesWith(node) == 1 and not node.isAttribute then
						local v, bad = rank({ removeNodes = { [node] = true, [node.id] = true } })
						if not bad then leaves[#leaves + 1] = { node = node, loss = (rb - v) / math.max(1e-9, math.abs(rb)) } end
					end
					if not timeLeft() then break end
				end
				table.sort(leaves, function(x, y) if x.loss ~= y.loss then return x.loss < y.loss end return x.node.id < y.node.id end)
				-- Nodes one point away, best first
				local adds = {}
				for _, node in pairs(spec.nodes) do
					if addable(node) and #node.path == 1 and not node.isAttribute then
						local v, bad = rank({ addNodes = { [node] = true } })
						if not bad then adds[#adds + 1] = { node = node, gain = (v - rb) / math.max(1e-9, math.abs(rb)) } end
					end
					if not timeLeft() then break end
				end
				table.sort(adds, function(x, y) if x.gain ~= y.gain then return x.gain > y.gain end return x.node.id < y.node.id end)
				local done = false
				for i = 1, math.min(5, #leaves) do
					for j = 1, math.min(5, #adds) do
						local l, n = leaves[i].node, adds[j].node
						-- The added node must not hang on the removed one
						local hangs = false
						for _, p in ipairs(n.linked or {}) do if p == l then hangs = true end end
						local refunds = startNodes[l.id] and not startNodes[n.id]
						if not hangs and (not refunds or refunded < removeN) and adds[j].gain > leaves[i].loss + 1e-9 then
							local out = calc({ addNodes = { [n] = true }, removeNodes = { [l] = true, [l.id] = true } }, useFull2)
							if not worse(out) and (out[objective] or 0) > b + 1e-6 * math.max(1, math.abs(b)) then
								spec:DeallocNode(l)
								if n.path and #n.path == 1 then spec:AllocNode(n); swaps = swaps + 1; done = true
								else spec:AllocNode(l) end
							end
						end
						if done then break end
					end
					if done then break end
				end
				if not done then break end
			end
		end

		end
		local calc = miscCalc()
		local reportFull = useFull2 or ctx.fullBuild
		local out = calc({}, reportFull)
		local reportBase = reportFull and ctx.baseFull or ctx.base
		local v = violations(out, c)
		for _, x in ipairs(v) do if startBad[x.stat] and (x.value or 0) >= startBad[x.stat] - 1e-6 then x.already = true end end
		-- Net change: a node removed then taken again is not a change
		local netRemove, netAdd = {}, {}
		for id in pairs(startNodes) do if not spec.allocNodes[id] then netRemove[#netRemove + 1] = startBrief[id] end end
		for id, node in pairs(spec.allocNodes) do if not startNodes[id] then netAdd[#netAdd + 1] = nb(node) end end
		local byName = function(x, y) return tostring(x.name) < tostring(y.name) end
		table.sort(netRemove, byName); table.sort(netAdd, byName)
		if #netRemove == 0 and #netAdd == 0 and freed > 0 then
			stopped[#stopped + 1] = string.format("The %d freed points went back to the same nodes: no better use for %s was found within the constraints (the tree is already good for it at this size; try more points or another objective)", freed, objective)
		end
		treePlanSeq = treePlanSeq + 1
		local planAlloc = {}
		for id in pairs(spec.allocNodes) do planAlloc[id] = true end
		treePlans[treePlanSeq] = { from = startKey, state = spec:CreateUndoState(), alloc = planAlloc }
		local gain = (out[objective] or 0) - ctx.b0
		if (#netRemove > 0 or #netAdd > 0) and math.abs(gain) <= 1e-6 * math.max(1, math.abs(ctx.b0)) then
			stopped[#stopped + 1] = "The plan swaps nodes for no gain in " .. objective .. ": keep the current tree"
		end
		local offAfter = offCfg and offValue()
		local keystones, keystonesOut = {}, {}
		for _, n in ipairs(netAdd) do if n.type == "Keystone" then keystones[#keystones + 1] = n.name end end
		for _, n in ipairs(netRemove) do if n.type == "Keystone" then keystonesOut[#keystonesOut + 1] = n.name end end
		-- What the plan's value rests on: added nodes whose bonus needs a config option, and removed nodes that cause an
		-- enemy state the config does not set (PoB gives that state no value, so the search frees them for nothing)
		local dependsOn = {}
		for _, n in ipairs(netAdd) do
			local opts = {}
			for _, cnd in ipairs(n.conditions or {}) do
				if cnd.met then
					local what = cnd.option or (cnd.any_of and #cnd.any_of > 0 and ("one of " .. table.concat(cnd.any_of, ", "))) or cnd.condition or "a condition"
					if cnd.needs == false then what = "no " .. what end
					opts[#opts + 1] = tostring(what) .. (cnd.assumed and " (PoB's default, not set by the player)" or "")
				end
			end
			if #opts > 0 then dependsOn[#dependsOn + 1] = string.format("added %s (%d) counts only with %s", tostring(n.name), n.id, table.concat(opts, ", ")) end
		end
		-- The search counts these nodes for critical hits only; before and after are PoB's numbers
		local critNodes = {}
		for _, n in ipairs(netAdd) do if Crit.hasLine(n.stats) then critNodes[#critNodes + 1] = string.format("%s (%d)", tostring(n.name), n.id) end end
		local critWhy = #critNodes > 0 and select(2, Crit.wrap(calc)) or nil
		if critWhy then dependsOn[#dependsOn + 1] = "added " .. table.concat(critNodes, ", ") .. ": " .. Crit.warning(critWhy, "The search counted it for the part from critical hits only, but the gain shown is PoB's, too high for these nodes.") end
		local stateOf = { BlindChance = "Blinded" }
		for st, src in pairs(AILMENT_SOURCES) do for i = 2, #src do stateOf[src[i]] = st end end
		-- Accuracy matters only past some distance: at PoB's default distance a plan frees accuracy nodes for nothing
		if build.configTab.input.enemyDistance == nil then
			local acc = {}
			for _, n in ipairs(netRemove) do
				local node = spec.nodes[n.id]
				for _, m in ipairs(node and node.modList or {}) do
					if m.name == "Accuracy" then acc[#acc + 1] = string.format("%s (%d)", tostring(n.name), n.id); break end
				end
			end
			if #acc > 0 then dependsOn[#dependsOn + 1] = string.format("removed accuracy (%s) while the enemy distance is PoB's default: hit chance drops with distance, so measure the plan at the distance the player fights (pob_what_if config {\"enemyDistance\": 60} for 6 m, with tree_plan)", table.concat(acc, ", ")) end
		end
		for _, n in ipairs(netRemove) do
			local node = spec.nodes[n.id]
			local states = {}
			for _, m in ipairs(node and node.modList or {}) do
				local st = stateOf[m.name]
				if st and not build.configTab.input["conditionEnemy" .. st] and not states[st] then states[st] = true; states[#states + 1] = st end
			end
			if #states > 0 then dependsOn[#dependsOn + 1] = string.format("removed %s (%d) makes the enemy %s, which PoB values only when the config says so: measure with config %s before accepting",
				tostring(n.name), n.id, table.concat(states, ", "), "conditionEnemy" .. states[1] .. " true") end
		end
		return {
			old_tree = oldTree(), depends_on_config = #dependsOn > 0 and dependsOn or nil,
			objective = objective, before = num(ctx.b0), after = num(out[objective]), gain = num(gain),
			gain_pct = ctx.b0 ~= 0 and objective ~= "ManaNetPerSecond" and num(gain / math.abs(ctx.b0) * 100) or nil,
			points_freed = freed, points_spent = used + allocCost,
			-- What PoE2 charges to refund the passives this plan removes (PoB's table at the build's level)
			respec_gold = #netRemove > 0 and data.goldRespecPrices and data.goldRespecPrices[build.characterLevel] and #netRemove * data.goldRespecPrices[build.characterLevel] or nil, polish_swaps = swaps > 0 and swaps or nil, points_unspent = math.max(0, points - used), net_removed = #netRemove, net_added = #netAdd,
			allocated = #forced > 0 and forced or nil, allocate_cost = allocCost > 0 and allocCost or nil, over_budget = points < 0 and -points or nil,
			remove = netRemove, add = netAdd, plan_id = treePlanSeq, constraints_ok = #v == 0, no_new_violations = not worse(out), violations = #v > 0 and v or nil, changes = deltas(reportBase, out),
			stopped = #stopped > 0 and stopped or nil,
			unmet_minimums = #unmetMin > 0 and unmetMin or nil,
			defence_tolerance_pct = tol, protected = secondary and { stat = secondary, before = num(reportBase[secondary]), after = num(out[secondary]),
				floor = cons.min[secondary] and num(cons.min[secondary]) or nil } or nil,
			unspent_reason = (points - used) > 0 and ("No remaining node raises " .. objective .. " within the points left and the constraints") or nil,
			without_enemy_conditions = offCfg and { conditions = offList, before = num(offBefore), after = num(offAfter),
				gain_pct = offBefore ~= 0 and num((offAfter - offBefore) / math.abs(offBefore) * 100) or nil } or nil,
			keystones_taken = #keystones > 0 and keystones or nil, keystones_removed = #keystonesOut > 0 and keystonesOut or nil, gems = a.gems,
			note = (timeLeft() and "" or "Time budget reached: the search stopped early. ") ..
				(a.selection and "" or "Greedy search computed in PoB, then one-point swaps while one helps (polish_swaps): a good respec, not a proven optimum. ") .. "Life, Energy Shield and EHP may not drop by more than defence_tolerance_pct (raise it to trade defence for damage). " ..
				"Between nodes of equal value for the objective, the one that keeps more of 'protected' wins; protect_tolerance_pct makes it a floor. Allocated keystones are kept unless allow_keystone_removal. " ..
				"constraints_ok: every constraint holds after the plan; no_new_violations: none is worse than at the start (violations marked 'already' were broken before the plan and are not fixed by it; repair: true fixes them). 'stopped' says why fewer points were freed or spent than asked. Nodes marked conditional depend on a config condition: 'conditions' names the option and whether the config meets it (met). " ..
				"without_enemy_conditions repeats the objective with the enemy states of the config off: a smaller gain there means the plan rests on them. Keystones change the rules of the game: read their drawbacks before recommending one. " ..
				"remove and add are net lists (a node freed and taken back is not listed): net_removed and net_added count them, and pob_what_if tree_plan reports net_added as passive_points. " ..
				"New points count for both weapon sets; weapon set passives are left alone. " ..
				(#forced > 0 and "The nodes in 'allocated' were taken first with their path (allocate_cost points, included in points_spent) and kept. " or "") ..
				"Nothing was changed: to apply this exact tree, call pob_apply with tree_plan = plan_id." ..
				(equipped and " Every number includes the items in 'equipped': apply them too (pob_apply equip), or the plan is not what was computed." or ""),
			equipped = equipped,
		}
	end
	if equips then preEquipOut = miscCalc()({}, true); return withEquips(equips, search) end
	return search() end)
	spec.allocMode, spec.attributeIndex = prevMode, prevAttr
	spec:RestoreUndoState(state)
	recalc()
	if not ok then error(res, 0) end
	return res
end

-- An attribute node not yet taken reads "+5 to any Attribute", which PoB values at nothing; once taken it gives the
-- chosen attribute. Measure it as taken: switch it for the call, then put its stats back exactly.
local NODE_FIELDS = { "dn", "sd", "mods", "modKey", "modList", "keystoneMod", "overlay", "icon", "activeEffectImage", "reminderText" }
local function asTaken(spec, n, fn)
	if not (n.isAttribute and not n.alloc) then return fn() end
	local saved, override = {}, spec.hashOverrides[n.id]
	for _, k in ipairs(NODE_FIELDS) do saved[k] = n[k] end
	spec:SwitchAttributeNode(n.id, spec.attributeIndex or 1)
	if spec.hashOverrides[n.id] then spec:ReplaceNode(n, spec.hashOverrides[n.id]) end
	local ok, r = pcall(fn)
	for _, k in ipairs(NODE_FIELDS) do n[k] = saved[k] end
	spec.hashOverrides[n.id] = override
	if not ok then error(r, 0) end
	return r
end

-- The exact optimizer's model (solved by the server with HiGHS): every node within reach of the tree, what it is
-- worth alone (an allocated node: what removing it costs; another: what adding it gives), its links, and the floors
-- the plan must keep. Values are measured in PoB around a tree (the current one, or a plan given in 'around').
-- Nothing is changed.
function M.tree_model(a)
	needBuild()
	local spec = build.spec
	local state = spec:CreateUndoState()
	local prevMode, prevAttr = spec.allocMode, spec.attributeIndex
	local start = {}
	for id in pairs(spec.allocNodes) do start[id] = true end
	local equips = a.equip and override({ equip = a.equip }).equips or nil
	local ok, res = pcall(withTemp, gearConfig(a), a.gems, function() local function run()
		spec.allocMode = 0
		spec.attributeIndex = attributeIndex(a.attribute) or attributeIndex(lackingAttribute()) or prevAttr or 1
		local ctx = gearContext(a)
		local objective, c = ctx.objective, ctx.c
		local useFull = ctx.useFull or (c.min and c.min.FullDPS ~= nil)
		local function val(out, st)
			if st == "ManaNetPerSecond" then return (out.ManaRegenRecovery or 0) + (out.ManaLeechGainRate or 0) - (out.ManaPerSecondCost or 0) end
			return tonumber(out[st]) or 0
		end
		-- Floors, from the tree the player has: defences within defence_tolerance_pct, constraints that hold stay held,
		-- the others get no worse. Resistances use PoB's total before the cap, which adds up node by node.
		local s0 = miscCalc()({}, useFull)
		local stats, floors = {}, {}
		local function floor(st, f) if floors[st] == nil or f > floors[st] then if floors[st] == nil then stats[#stats + 1] = st end floors[st] = f end end
		local tol = a.defence_tolerance_pct or 0
		if tol < 100 then
			for _, st in ipairs({ "Life", "EnergyShield", "TotalEHP" }) do
				local v0 = val(s0, st)
				if v0 > 0 then floor(st, v0 * (1 - tol / 100)) end
			end
		end
		-- repair: a constraint broken now gets its target as the floor (the cap, the requirement, 0 Spirit, the minimum)
		local broken, chosenAttr = {}, nil
		-- repair_skip: targets no passive within reach can give, left as they are so the others still get repaired
		local skip = {}
		for _, st in ipairs(a.repair_skip or {}) do skip[st] = true end
		local function hold(st, now, want)
			local fix = a.repair and not skip[st]
			if fix and now < want - 1e-6 then broken[#broken + 1] = { stat = st, value = num(now), target = num(want) } end
			floor(st, fix and want or math.min(want, now))
		end
		local function resist(e) hold(e .. "ResistTotal", val(s0, e .. "Resist"), val(s0, e .. "Resist") + val(s0, "Missing" .. e .. "Resist")) end
		if c.res_cap ~= false then for _, e in ipairs(RES) do resist(e) end end
		if c.chaos_cap then resist("Chaos") end
		if c.keep_spirit ~= false and s0.SpiritUnreserved then hold("SpiritUnreserved", val(s0, "SpiritUnreserved"), 0) end
		if c.requirements ~= false then
			local short, worst = 0, nil
			for _, at in ipairs({ "Str", "Dex", "Int" }) do
				local req = tonumber(s0["Req" .. at]) or 0
				if req > 0 then hold(at, val(s0, at), req) end
				if req - val(s0, at) > short then short, worst = req - val(s0, at), at end
			end
			-- Attribute nodes to take are measured with the choice the repair needs most
			if a.repair and worst and not a.attribute then spec.attributeIndex = attributeIndex(worst) or spec.attributeIndex; chosenAttr = worst end
		end
		for st, m in pairs(c.min or {}) do hold(st, val(s0, st), m) end
		if a.protect and a.protect_tolerance_pct then floor(a.protect, val(s0, a.protect) * (1 - a.protect_tolerance_pct / 100)) end
		-- Linearize around a plan the server found
		if a.around then applySelection(spec, a.around) end
		local now = {}
		for id in pairs(spec.allocNodes) do now[id] = true end
		local keep, avoid = {}, {}
		for _, id in ipairs(a.keep or {}) do keep[tonumber(id)] = true end
		for _, id in ipairs(a.allocate or {}) do keep[tonumber(id)] = true end
		for _, id in ipairs(a.avoid or {}) do avoid[tonumber(id)] = true end
		-- Nodes the plan may not take; allocated ones stay as they are
		local function outside(n)
			return n.ascendancyName or n.type == "AscendClassStart" or n.type == "Mastery" or n.isMultipleChoiceOption or n.isMultipleChoice
				or n.unlockConstraint or n.type == "ClassStart" or not n.linked
		end
		-- Nodes the player wants are paid for by freeing as many points as their shortest paths cost, unless told otherwise
		local removeCap = a.remove_points
		if removeCap == nil and a.allocate and #a.allocate > 0 then
			removeCap = 0
			for _, id in ipairs(a.allocate) do
				local n = spec.nodes[tonumber(id)]
				if not n then error("Unknown node id " .. tostring(id) .. " (pob_search_tree finds ids)", 0) end
				if not n.alloc then removeCap = removeCap + (n.path and #n.path or 0) end
			end
		end
		-- Region: the tree plus every node within max_distance of it
		local reach = math.min(a.max_distance or 10, (a.extra_points or 0) + (removeCap or 0))
		local dist, queue = {}, {}
		for id, n in pairs(spec.allocNodes) do if not n.ascendancyName and n.type ~= "AscendClassStart" then dist[id] = 0; queue[#queue + 1] = n end end
		local qi = 1
		while queue[qi] do
			local n = queue[qi]; qi = qi + 1
			if dist[n.id] < reach then
				for _, l in ipairs(n.linked) do
					if dist[l.id] == nil and not outside(l) and not avoid[l.id] then dist[l.id] = dist[n.id] + 1; queue[#queue + 1] = l end
				end
			end
		end
		for _, id in ipairs(a.allocate or {}) do
			if not dist[tonumber(id)] then error("Node " .. tostring(id) .. " is further than max_distance from the tree: raise max_distance", 0) end
		end
		local calc = Crit.wrap(miscCalc())
		local base = calc({}, useFull)
		local b = val(base, objective)
		local scale = math.max(1e-9, math.abs(b))
		local t0, budget, unmeasured = os.clock(), a.time_budget_s or 60, 0
		local nodes = {}
		for id, d in pairs(dist) do
			local n = spec.nodes[id]
			local isStart = start[id] and true or false
			-- Fixed in the plan: the class start, weapon set passives, kept nodes, keystones unless allowed, and the
			-- whole tree when no point may be freed
			local fixed = (n.alloc and (outside(n) or (n.allocMode or 0) ~= 0)) or keep[id]
				or (isStart and ((removeCap or 0) == 0 or (n.type == "Keystone" and not a.allow_keystone_removal) or n.isFreeAllocate))
			local row = { id = id, s = isStart and 1 or 0, a = n.alloc and 1 or 0, f = fixed and 1 or 0, ws = n.alloc and (n.allocMode or 0) or 0,
				-- r 2: the class start; r 1: a node that stands without a path (in an intuitive leap radius, or free) but
				-- that PoB does not let other nodes connect through
				r = n.type == "ClassStart" and 2 or ((n.isFreeAllocate or (n.intuitiveLeapLikesAffecting and #n.intuitiveLeapLikesAffecting > 0)) and 1 or 0),
				c = n.isFreeAllocate and 0 or 1, v = 0, d = {}, l = {} }
			for _, l in ipairs(n.linked) do if dist[l.id] then row.l[#row.l + 1] = l.id end end
			-- A keystone the plan may not take stays out
			if not (n.type == "Keystone" and not n.alloc and not a.allow_keystone_removal and not keep[id]) then
				if not fixed and n.sd and #n.sd > 0 then
					if os.clock() - t0 < budget then
						local o = n.alloc and { removeNodes = { [n] = true, [n.id] = true } } or { addNodes = { [n] = true } }
						local out = asTaken(spec, n, function() return calc(o, useFull) end)
						local sign = n.alloc and -1 or 1
						row.v = sign * (val(out, objective) - b) / scale
						for k, st in ipairs(stats) do row.d[k] = sign * (val(out, st) - val(base, st)) end
					else unmeasured = unmeasured + 1 end
				end
				nodes[#nodes + 1] = row
			end
		end
		local baseStats = {}
		for k, st in ipairs(stats) do baseStats[k] = val(base, st) end
		local fl = {}
		for k, st in ipairs(stats) do fl[k] = floors[st] end
		return { objective = objective, base = b, stats = stats, base_stats = baseStats, floors = fl, nodes = nodes,
			extra_points = a.extra_points or 0, remove_points = removeCap or 0, reach = reach, unmeasured = unmeasured > 0 and unmeasured or nil, broken = #broken > 0 and broken or nil, attribute = chosenAttr,
			seconds = math.floor((os.clock() - t0) * 10 + 0.5) / 10 }
	end
	if equips then return withEquips(equips, run) end
	return run() end)
	spec.allocMode, spec.attributeIndex = prevMode, prevAttr
	spec:RestoreUndoState(state)
	recalc()
	if not ok then error(res, 0) end
	return res
end

-- Points from quests, by the area level of the act where they are earned (PoB's quest table)
local function questPointsAt(level)
	local qp = 0
	for _, act in ipairs(build.acts or {}) do if (act.level or 0) <= level then qp = math.max(qp, act.questPoints or 0) end end
	return qp
end
-- The character level at which the n-th passive point is available
local function levelForPoint(n)
	for lvl = 1, 100 do if lvl - 1 + questPointsAt(lvl) >= n then return lvl end end
	return 100
end
-- PoB's quest table as the player reads it in game: part of the campaign ("Interlude 1", not PoB's Act 5), area, quest or boss, reward.
-- A choice lists its options. PoB before 0.24 has no Description nor Info.
local function questRewards()
	local out = {}
	for _, q in ipairs(not data.questRewards and Quest.latest() or {}) do
		-- The tree gives the reward, not the place: known from the older table, whose interludes 1.0 replaced with Acts 5 and 6
		local known = q.from and not q.from[1]:find("^Interlude")
		out[#out + 1] = { part = known and q.from[1] or "After act 4", area = known and q.from[2] or "area not in PoB's data", quest = q.name, area_level = known and q.level or nil, reward = q.reward }
	end
	for _, q in ipairs(data.questRewards or {}) do
		local reward = q.Stat
		if not reward and type(q.Options) == "table" then
			local opts = {}
			for _, o in ipairs(q.Options) do opts[#opts + 1] = (tostring(o):gsub("\n\t", ", ")) end
			reward = "one of: " .. table.concat(opts, " | ")
		end
		if reward then
			out[#out + 1] = { part = q.Description or ("Act " .. tostring(q.Act)), area = q.Area, quest = q.Info, area_level = q.AreaLevel, reward = reward }
		end
	end
	return out
end

-- Leveling plan: the order to take this build's passives in, from the class start, best value per point first and
-- always connected; then the ascendancy in pairs (one trial each), gems and uniques by level requirement, and the
-- quest rewards. Values are measured with the build's gear and gems at its level: they rank the passives, they do not
-- predict the damage while leveling. Nothing is changed.
function M.leveling(a)
	needBuild()
	local spec = build.spec
	local state = spec:CreateUndoState()
	local targets, ascTargets, setNodes, setList = {}, {}, 0, {}
	for id, n in pairs(spec.allocNodes) do
		if n.ascendancyName then
			if n.type ~= "AscendClassStart" and not n.isFreeAllocate then ascTargets[id] = n end
		elseif n.type ~= "ClassStart" and not n.isQuestReward then
			if (n.allocMode or 0) ~= 0 then setNodes = setNodes + 1; setList[#setList + 1] = { n, n.allocMode } else targets[id] = n end
		end
	end
	local ok, res = pcall(withTemp, gearConfig(a), nil, function()
		-- Like the other tools: Full DPS when the build uses it
		local objective = a.objective or (((build.calcsTab.mainOutput.FullDPS or 0) > 0) and "FullDPS" or "CombinedDPS")
		local useFull = objective == "FullDPS"
		local finalOut = miscCalc()({}, useFull)
		if type(finalOut[objective]) ~= "number" then error("Unknown objective '" .. tostring(objective) .. "'", 0) end
		local fObj, fEhp = finalOut[objective] or 0, finalOut.TotalEHP or 0
		-- Everything but the class starts goes; attribute choices stay in hashOverrides and come back with their node
		for id, n in pairs(spec.allocNodes) do
			if n.type ~= "ClassStart" and n.type ~= "AscendClassStart" and not n.isQuestReward then n.alloc, n.allocMode = false, 0; spec.allocNodes[id] = nil end
		end
		spec:BuildAllDependsAndPaths()
		local t0, budget = os.clock(), a.time_budget_s or 60
		local function plan(pool, isAsc)
			local steps, taken, cache = {}, 0, {}
			local remaining = 0
			for _ in pairs(pool) do remaining = remaining + 1 end
			while remaining > 0 do
				-- Paths from the allocated nodes through nodes of the plan only
				local prev, dist, q = {}, {}, {}
				for id, n in pairs(spec.allocNodes) do if (n.ascendancyName and true or false) == isAsc then dist[id] = 0; q[#q + 1] = n end end
				local qi = 1
				while q[qi] do
					local n = q[qi]; qi = qi + 1
					for _, l in ipairs(n.linked or {}) do
						if pool[l.id] and not l.alloc and dist[l.id] == nil then dist[l.id] = dist[n.id] + 1; prev[l.id] = n; q[#q + 1] = l end
					end
				end
				-- Passives a jewel lets you take without a path (From Nothing, Intuitive Leap): one point each
				for id in pairs(pool) do
					local n = spec.nodes[id]
					if dist[id] == nil and not n.alloc and (n.isFreeAllocate or (n.intuitiveLeapLikesAffecting and #n.intuitiveLeapLikesAffecting > 0)) then dist[id] = 1 end
				end
				local calc = miscCalc()
				local base = calc({}, useFull)
				local bObj, bEhp = base[objective] or 0, base.TotalEHP or 0
				local function pathOf(id)
					local path, cur = {}, spec.nodes[id]
					while cur and not cur.alloc do table.insert(path, 1, cur); cur = prev[cur.id] end
					return path
				end
				local function value(out)
					local g = ((out[objective] or 0) - bObj) / math.max(1e-9, math.abs(fObj))
					if a.objective == nil or a.balanced ~= false then g = g + ((out.TotalEHP or 0) - bEhp) / math.max(1e-9, math.abs(fEhp)) end
					return g
				end
				local function eval(id)
					local path = pathOf(id)
					local set = {}
					for _, p in ipairs(path) do set[p] = true end
					local out = calc({ addNodes = set }, useFull)
					cache[id] = { len = #path, v = value(out) / #path, out = out }
					return cache[id]
				end
				local cands = {}
				for id in pairs(pool) do
					if not spec.nodes[id].alloc and dist[id] and dist[id] <= (a.look_ahead or 6) then cands[#cands + 1] = id end
				end
				-- Only long paths left (a jewel socket far out): the nearest node
				if #cands == 0 then
					for id in pairs(pool) do
						if not spec.nodes[id].alloc and dist[id] and (#cands == 0 or dist[id] < dist[cands[1]] or (dist[id] == dist[cands[1]] and id < cands[1])) then cands = { id } end
					end
				end
				if #cands == 0 then break end
				for _, id in ipairs(cands) do
					if (not cache[id] or cache[id].len ~= dist[id]) and os.clock() - t0 < budget then eval(id) end
				end
				table.sort(cands, function(x, y)
					local vx, vy = cache[x] and cache[x].v or -math.huge, cache[y] and cache[y].v or -math.huge
					if vx ~= vy then return vx > vy end
					return x < y
				end)
				-- Values change as the tree grows: the leaders are measured again before one is taken
				local best
				for i = 1, math.min(6, #cands) do
					if os.clock() - t0 >= budget then break end
					local c = eval(cands[i])
					if not best or c.v > cache[best].v then best = cands[i] end
				end
				best = best or cands[1]
				local path = pathOf(best)
				local names = {}
				for _, p in ipairs(path) do
					p.alloc = true; p.allocMode = 0; spec.allocNodes[p.id] = p
					names[#names + 1] = p.dn
					remaining = remaining - 1
				end
				spec:BuildAllDependsAndPaths()
				taken = taken + #path
				local out = cache[best] and cache[best].out or calc({}, useFull)
				local step = { points = taken, take = names, toward = spec.nodes[best].dn,
					[objective .. "_pct_of_final"] = fObj ~= 0 and num((out[objective] or 0) / fObj * 100) or nil,
					ehp_pct_of_final = fEhp ~= 0 and num((out.TotalEHP or 0) / fEhp * 100) or nil }
				if isAsc then step.trial = math.ceil(taken / 2) else step.level = levelForPoint(taken) end
				steps[#steps + 1] = step
				for id in pairs(cache) do if spec.nodes[id].alloc then cache[id] = nil end end
			end
			return steps, remaining
		end
		local passives, unplaced = plan(targets, false)
		-- Ascendancy last, on the whole tree, weapon set passives included
		for id, n in pairs(targets) do if not n.alloc then n.alloc = true; spec.allocNodes[id] = n end end
		for _, e in ipairs(setList) do e[1].alloc = true; e[1].allocMode = e[2]; spec.allocNodes[e[1].id] = e[1] end
		spec:BuildAllDependsAndPaths()
		local asc = plan(ascTargets, true)
		-- Gems and uniques by the level they need
		local gems = {}
		for gi, g in ipairs(build.skillsTab.socketGroupList) do
			for _, gem in ipairs(g.gemList or {}) do
				local ge = gem.gemData and gem.gemData.grantedEffect
				local lv = ge and ge.levels and ge.levels[gem.level or 1]
				if ge then
					local req = lv and lv.levelRequirement
					gems[#gems + 1] = { gem = gemName(gem), group = gi, support = ge.support or nil, level = gem.level, required_level = (req or 0) > 0 and req or nil }
				end
			end
		end
		table.sort(gems, function(x, y) if (x.required_level or 0) ~= (y.required_level or 0) then return (x.required_level or 0) < (y.required_level or 0) end return x.gem < y.gem end)
		local uniques = {}
		for _, e in ipairs(equippedItems()) do
			if e.item.rarity == "UNIQUE" or e.item.rarity == "RELIC" then
				uniques[#uniques + 1] = { name = e.item.title or e.item.name, slot = e.slot, required_level = e.item.requirements and e.item.requirements.level or 0 }
			end
		end
		table.sort(uniques, function(x, y) return x.required_level < y.required_level end)
		local rewards = questRewards()
		local limit = a.limit or 80
		local cut = #passives > limit
		while #passives > limit do table.remove(passives) end
		return {
			objective = objective, balanced = (a.objective == nil or a.balanced ~= false) or nil,
			passives = passives, passives_cut = cut or nil, ascendancy = #asc > 0 and asc or nil,
			weapon_set_passives_left_out = setNodes > 0 and setNodes or nil, passives_not_placed = unplaced > 0 and unplaced or nil,
			gems = gems, uniques = #uniques > 0 and uniques or nil, quest_rewards = rewards,
			time_budget_reached = os.clock() - t0 >= budget or nil,
			note = "Order to take the build's passives in from the class start, always connected: each step takes the path toward the node worth most per point (" .. objective ..
				((a.objective == nil or a.balanced ~= false) and " and EHP, each as a share of the final build" or "") .. "). level: the character level with that many points, counting the quest points PoB gives by act (area level). " ..
				"The *_pct_of_final columns are measured with the build's final gear, gems and level: they rank the passives, they do not predict leveling damage. Ascendancy: two points per trial. " ..
				"Gems: required_level of the gem at its level in the build (PoB has none for supports). quest_rewards come from PoB's quest table. Nothing was changed.",
		}
	end)
	spec:RestoreUndoState(state)
	recalc()
	if not ok then error(res, 0) end
	return res
end

-- PoE2 rules and constants as this PoB computes them, from the game data PoB carries: quote these, not PoE1 knowledge
function M.mechanics(a)
	local g, ch, mo, mi = data.gameConstants or {}, data.characterConstants or {}, data.monsterConstants or {}, data.misc or {}
	local facts = {}
	local function add(topic, fact, value, source)
		if type(value) ~= "number" then return end
		if a.topic and a.topic ~= topic then return end
		facts[#facts + 1] = { topic = topic, fact = fact, value = num(value), source = source }
	end
	local div = function(x, d) return type(x) == "number" and x / d or nil end
	add("defence", "Base maximum elemental resistance (%)", ch["base_maximum_all_resistances_%"], "characterConstants")
	add("defence", "Highest maximum resistance modifiers can reach (%)", mi.MaxResistCap, "misc.MaxResistCap")
	add("defence", "Lowest resistance (%)", mi.ResistFloor, "misc.ResistFloor")
	add("defence", "Base maximum block chance (%)", ch["object_inherent_base_maximum_block_%_from_ot"], "characterConstants")
	add("defence", "Block chance cap (%)", mi.BlockChanceCap, "misc.BlockChanceCap")
	add("defence", "Chance to evade cap (%)", mi.EvadeChanceCap, "gameConstants DefaultMaxEvadeChancePercent")
	add("defence", "Share of a deflected hit's damage prevented (%)", mi.DeflectEffect, "gameConstants BasePercentDamageDeflected")
	add("defence", "Deflection chance cap (%)", mi.DeflectionChanceCap, "misc.DeflectionChanceCap")
	add("defence", "Physical damage reduction cap (%)", mi.DamageReductionCap, "characterConstants maximum_physical_damage_reduction_%")
	add("defence", "Armour vs a hit: reduction % = armour / (armour + this x damage) x 100", mi.ArmourRatio, "misc.ArmourRatio, CalcDefence armourReductionF")
	add("defence", "Energy shield recharge (% of maximum per second)", div(ch["energy_shield_recharge_rate_per_minute_%"], 60), "characterConstants")
	add("defence", "Energy shield recharge delay (s)", mi.EnergyShieldRechargeDelay, "misc.EnergyShieldRechargeDelay")
	add("defence", "Mana regeneration (% of maximum per second)", div(mi.ManaRegenBase, 0.01), "characterConstants")
	add("offence", "Base critical hit damage bonus (%)", ch["base_critical_hit_damage_bonus"], "characterConstants")
	add("offence", "Unarmed base critical hit chance (%)", div(ch["unarmed_base_critical_strike_chance"], 100), "characterConstants")
	add("offence", "Accuracy starts losing effect at (units; 10 = 1 m)", mi.AccuracyFalloffStart, "misc.AccuracyFalloffStart")
	add("offence", "Accuracy falloff ends at (units)", mi.AccuracyFalloffEnd, "misc.AccuracyFalloffEnd")
	add("offence", "Accuracy at maximum distance (% less)", mi.MaxAccuracyRangePenalty, "characterConstants")
	add("ailments", "Ignite: damage per second, % of the hit's fire damage", div(mi.IgnitePercentBase, 0.01), "gameConstants IgniteHitDamagePercentPerMinute")
	add("ailments", "Ignite base duration (s)", mi.IgniteDurationBase, "gameConstants BaseIgniteDuration")
	add("ailments", "Bleeding: damage per second, % of the hit's physical damage", div(mi.BleedPercentBase, 0.01), "gameConstants")
	add("ailments", "Bleeding base duration (s)", mi.BleedDurationBase, "gameConstants")
	add("ailments", "Poison: damage per second, % of the hit's damage", div(mi.PoisonPercentBase, 0.01), "gameConstants")
	add("ailments", "Poison base duration (s)", mi.PoisonDurationBase, "gameConstants")
	add("ailments", "Freeze duration on enemies (s)", g.FreezeDuration, "gameConstants FreezeDuration")
	add("ailments", "Freeze duration on players (s)", g.FreezeDurationPlayer, "gameConstants FreezeDurationPlayer")
	add("stun", "Heavy stun base duration on players (s)", div(ch["base_heavy_stun_duration_ms"], 1000), "characterConstants")
	add("stun", "Heavy stun base duration on enemies (s)", div(mo["base_heavy_stun_duration_ms"], 1000), "monsterConstants")
	add("stun", "Light stun base duration (s)", mi.StunBaseDuration, "characterConstants")
	add("stun", "Light stun minimum chance (%)", g.LightStunMinimumChance, "gameConstants")
	add("enemy", "Enemy base maximum resistance (%)", mo["base_maximum_all_resistances_%"], "monsterConstants")
	add("enemy", "Enemy base critical hit damage bonus (%)", mo["base_critical_hit_damage_bonus"], "monsterConstants")
	local last = build and build.acts and build.maxActs and build.acts[build.maxActs]
	if last then add("progression", "Passive points from quests once the campaign is done (a weapon set passive uses one of them)", last.questPoints, "build.acts") end
	add("enemy", "Highest enemy level PoB computes", mi.MaxEnemyLevel, "misc.MaxEnemyLevel")
	local level = build and build.characterLevel
	if data.goldRespecPrices and level then add("respec", "Gold to refund one passive at level " .. level .. " (ascendancy: x" .. (g.AscendancyRespecCost or 5) .. ")", data.goldRespecPrices[level], "goldRespecPrices") end
	-- A query keeps the facts, tables and constants that name one of its words
	local words = {}
	for w in tostring(a.query or ""):lower():gmatch("%a+") do if #w >= 3 then words[#words + 1] = w:gsub("s$", "") end end
	local function hit(text)
		if #words == 0 then return true end
		text = tostring(text):lower()
		for _, w in ipairs(words) do if text:find(w, 1, true) then return true end end
		return false
	end
	local allFacts = facts
	if #words > 0 then
		local kept = {}
		for _, f in ipairs(facts) do if hit(f.topic .. " " .. f.fact .. " " .. tostring(f.source)) then kept[#kept + 1] = f end end
		facts = kept
	end
	local out = { facts = #facts > 0 and facts or nil }
	if not a.topic or a.topic == "progression" then
		if hit("progression resistance penalty act") then
			for _, v in ipairs(configVars()) do
				if v.var == "resistancePenalty" and v.list then
					out.resistance_penalty = {}
					for _, o in ipairs(v.list) do out.resistance_penalty[#out.resistance_penalty + 1] = strip(o.label) end
				end
			end
		end
		-- A query keeps the quests that name one of its words ("weapon set", "spirit", an area or a boss)
		local rewards = {}
		for _, q in ipairs(questRewards()) do
			local line = string.format("%s, %s%s (area level %s): %s", q.part, tostring(q.area), q.quest and (", " .. q.quest) or "", tostring(q.area_level or "?"), q.reward)
			if hit("progression quest reward") or hit(line) then rewards[#rewards + 1] = line end
		end
		out.quest_rewards = #rewards > 0 and rewards or nil
		-- PoB 0.26 still carries the 0.5 table (interludes) while the game's 1.0 has Acts 5 and 6 in their place
		local interludes = false
		for _, q in ipairs(questRewards()) do if tostring(q.part):find("^Interlude") then interludes = true end end
		local tree = tonumber((tostring(latestTreeVersion or ""):match("^(%d+)_")))
		if out.quest_rewards and interludes and tree and tree >= 1 then
			out.quest_rewards_outdated = "This PoB's quest table predates the game's tree " .. tostring(latestTreeVersion) .. ": it still lists the 0.5 interludes, which version 1.0 replaced with Acts 5 and 6 (other quests and rewards). " ..
				"Acts 1 to 4 may differ too. Tell the player the list is PoB's, not the current game's, and let them check in game."
		end
	end
	-- Any constant by name, as the game data names it
	if a.query and a.query ~= "" then
		local qq, found = a.query:lower(), {}
		for tname, t in pairs({ gameConstants = g, characterConstants = ch, monsterConstants = mo, misc = mi }) do
			for k, v in pairs(t) do
				if type(v) == "number" and (tostring(k):lower():find(qq, 1, true) or hit(k)) then found[#found + 1] = { table = tname, name = k, value = num(v) } end
			end
		end
		table.sort(found, function(x, y) return x.name < y.name end)
		out.constants = #found > 0 and found or nil
		if not out.facts and not out.constants and not out.quest_rewards and not out.resistance_penalty then
			local topics, seen = {}, {}
			for _, f in ipairs(allFacts) do if not seen[f.topic] then seen[f.topic] = true; topics[#topics + 1] = f.topic end end
			out.no_match = "Nothing in PoB's game data names '" .. a.query .. "'. Topics: " .. table.concat(topics, ", ") .. ". Try one word (freeze, ignite, armour)."
		end
	end
	out.note = "Path of Exile 2 as this Path of Building computes it, from the game data PoB carries (its version: pob_status). PoE2 differs from PoE1 on many of these: quote these values, not PoE1 knowledge. 'query' finds any constant by name (freeze, stun, armour…). pob_explain shows how a number of the build is computed."
	return out
end

-- Explain one PoB output: the calculation PoB shows on hover (Calcs tab breakdown) and every modifier behind it,
-- with where it comes from (passive, item, gem…). Lets the model reason from PoB's own numbers.
local calcSectionsCache
local function statRows(stat)
	if not calcSectionsCache then
		local ok, s = pcall(require, "Modules.CalcSections")
		calcSectionsCache = ok and type(s) == "table" and s or {}
	end
	local rows, seen = {}, {}
	local pat = ":output:" .. stat:gsub("%p", "%%%0") .. "}"
	local function walk(t, depth)
		if type(t) ~= "table" or depth > 8 or seen[t] then return end
		seen[t] = true
		if type(t.label) == "string" then
			for _, col in ipairs(t) do
				if type(col) == "table" and type(col.format) == "string" and col.format:find(pat) then rows[#rows + 1] = { label = t.label, col = col }; break end
			end
		end
		for _, v in pairs(t) do if type(v) == "table" then walk(v, depth + 1) end end
	end
	walk(calcSectionsCache, 0)
	return rows
end

modSourceName = function(mod)
	local src = tostring(mod.source or "")
	local kind = src:match("^[^:]+") or src
	if kind == "Item" then
		local id = tonumber(src:match("^Item:(%d+)"))
		local item = id and build.itemsTab.items[id]
		return kind, (item and item.name or src:match("^Item:%d+:(.+)")) .. (mod.sourceSlot and (" (" .. mod.sourceSlot .. ")") or "")
	elseif kind == "Tree" then
		local id = tonumber(src:match("^Tree:(%d+)"))
		local node = id and (build.spec.nodes[id] or build.spec.tree.nodes[id])
		return kind, node and node.dn or src
	elseif kind == "Skill" then
		local sk = build.data.skills[src:match("^Skill:(.+)")]
		return kind, sk and sk.name or src
	end
	return kind, src:match("^[^:]+:(.+)") or src
end

-- PoB's Calcs tab has its own skill selection; build a CALCS pass for the wanted group with the same skill part/stages as the build
-- With an override (what-if passives), that state alone, without the Full DPS of the other skills, and always with the config's
-- buffs and enemy whatever the Calcs tab shows
calcsEnvFor = function(index, activeIndex, o)
	local ct, groups = build.calcsTab, build.skillsTab.socketGroupList
	local g = groups[index]
	if not g then error("No skill group " .. tostring(index) .. " (see pob_get_skills)", 0) end
	local nActive = #(g.displaySkillList or {})
	if activeIndex and (activeIndex < 1 or activeIndex > math.max(1, nActive)) then
		error("Skill group " .. index .. " has " .. nActive .. " active skill(s): " .. table.concat(activeSkillNames(g), ", "), 0)
	end
	local saved = { num = ct.input.skill_number, active = g.mainActiveSkillCalcs, gems = {} }
	ct.input.skill_number = index
	g.mainActiveSkillCalcs = activeIndex or g.mainActiveSkill
	for _, gem in ipairs(g.gemList or {}) do
		saved.gems[gem] = { gem.skillPartCalcs, gem.skillStageCountCalcs, gem.skillMineCountCalcs, gem.statSetCalcs }
		gem.skillPartCalcs, gem.skillStageCountCalcs, gem.skillMineCountCalcs = gem.skillPart, gem.skillStageCount, gem.skillMineCount
		-- The Calcs tab keeps its own stat set choice (Projectile / Pulse…): use the one the build counts
		if gem.statSet then gem.statSetCalcs = copyTable(gem.statSet) end
	end
	local mode = ct.input.misc_buffMode
	local ok, env = pcall(function()
		if not o then return ct.calcs.buildOutput(build, "CALCS") end
		ct.input.misc_buffMode = "EFFECTIVE"
		clearRadiusCache()
		local e = ct.calcs.initEnv(build, "CALCS", o)
		ct.calcs.perform(e)
		return e
	end)
	ct.input.skill_number, g.mainActiveSkillCalcs, ct.input.misc_buffMode = saved.num, saved.active, mode
	for gem, v in pairs(saved.gems) do gem.skillPartCalcs, gem.skillStageCountCalcs, gem.skillMineCountCalcs, gem.statSetCalcs = v[1], v[2], v[3], v[4] end
	if not ok then error(env, 0) end
	return env
end

local explain
function M.explain(a)
	needBuild()
	return withTemp(gearConfig(a), a.gems, function() return explain(a) end)
end
explain = function(a)
	local group = a.group or build.mainSocketGroup or 1
	local env = calcsEnvFor(group, a.active_skill)
	if not env or not env.player then error("PoB's calculation details are not available for this build", 0) end
	local actor = env.player
	local stat = a.stat
	-- Attacks keep many outputs per weapon (MainHand / OffHand): read them there when the skill has none of its own
	local out, fromHand = actor.output, false
	if type(out.MainHand) == "table" then
		fromHand = out[stat] == nil and out.MainHand[stat] ~= nil
		local m = {}
		for k, v in pairs(out) do m[k] = v end
		for k, v in pairs(out.MainHand) do if m[k] == nil then m[k] = v end end
		out = m
	end
	-- Derived by this server (not a PoB output): mana left per second while the skill is used nonstop
	if stat == "ManaNetPerSecond" then
		local ms = manaSustain(out)
		local skill = actor.mainSkill and actor.mainSkill.activeEffect and actor.mainSkill.activeEffect.grantedEffect
		if not ms then error("The skill has no mana cost per second (ManaPerSecondCost is 0): nothing to sustain", 0) end
		local f = { string.format("Mana regeneration %g/s (ManaRegenRecovery)", ms.regen_per_second) }
		if ms.leech_per_second then f[#f + 1] = string.format("+ mana leech %g/s (ManaLeechGainRate)", ms.leech_per_second) end
		f[#f + 1] = string.format("- cost of using the skill nonstop %g/s (ManaPerSecondCost: cost per use x uses per second)", ms.cost_per_second)
		f[#f + 1] = string.format("= %g/s", ms.net_per_second)
		if ms.seconds_of_casting then f[#f + 1] = string.format("The unreserved pool (%g) runs dry after %.1f s", num(out.ManaUnreserved) or num(out.Mana) or 0, ms.seconds_of_casting) end
		return { stat = stat, value = ms.net_per_second, skill_group = group, skill = skill and skill.name or nil, active_skill = a.active_skill, formula = f,
			note = "Computed by this server from PoB's outputs, not shown by PoB itself. Flasks and mana on kill are not counted. Explain ManaRegenRecovery or ManaPerSecondCost for their own formulas." ..
				((not a.group and not a.active_skill and smallMainSkill(build.calcsTab.mainOutput)) and " The main skill is a small part of Full DPS (a \"Load\" skill or a buff): explain the skill that deals the damage (group, active_skill) for its mana." or "") }
	end
	-- Weapon flags (attack, crossbow…) are in weapon1Cfg for attacks: without them their damage and speed modifiers do not apply
	local skillCfgName = (actor.mainSkill and actor.mainSkill.weapon1Cfg) and "weapon1" or "skill"
	-- Not an output: maybe a modifier name (FirePenetration, ManaRecoveryRate…), summed for the main skill
	local modOnly = false
	if out[stat] == nil and actor.mainSkill and actor.mainSkill.skillModList then
		local cfg = copyTable(actor.mainSkill.skillCfg or {}, true)
		cfg.ignoreSourceInCheckConditions = true
		local ok, list = pcall(actor.mainSkill.skillModList.Tabulate, actor.mainSkill.skillModList, nil, cfg, stat)
		modOnly = ok and type(list) == "table" and #list > 0
	end
	if out[stat] == nil and not modOnly then
		local close = {}
		local q = stat:lower()
		for k, v in pairs(out) do
			if type(v) == "number" and k:lower():find(q, 1, true) then close[#close + 1] = k end
		end
		table.sort(close)
		-- Outputs PoB gives to some skills only
		if stat:find("^Cooldown") or stat:find("^AreaOfEffect") or stat:find("^Duration") or stat:find("^Projectile") then
			error("PoB gives no '" .. stat .. "' for the skill it computes here (" .. skillLabel(actor.mainSkill) .. "): only a skill that has a cooldown, an area, a duration or projectiles has one. For another skill of the build, pass its group (and active_skill)" ..
				(#close > 0 and (". Close names: " .. table.concat(close, ", ", 1, math.min(#close, 15))) or "") .. ".", 0)
		end
		error("Unknown PoB output '" .. stat .. "'" .. (#close > 0 and (". Close names: " .. table.concat(close, ", ", 1, math.min(#close, 15))) or ". Use names from pob_summary key_stats, e.g. TotalDPS, AverageHit, Speed, CritChance, Life, FireResist"), 0)
	end
	local rows = modOnly and {} or statRows(stat)
	-- Outputs PoB shows on a Calcs row and whose name extends this one (ManaRegen -> ManaRegenRecovery)
	local seeAlso
	if #rows == 0 and not modOnly then
		seeAlso = {}
		for k, v in pairs(out) do
			if type(v) == "number" and k ~= stat and k:sub(1, #stat) == stat and #statRows(k) > 0 then seeAlso[#seeAlso + 1] = k end
		end
		table.sort(seeAlso)
		if #seeAlso == 0 then seeAlso = nil end
	end
	-- Breakdown: PoB's own formula lines and tables
	local formula, tables = {}, {}
	local bkKeys, modEntries, labels = {}, {}, {}
	for _, r in ipairs(rows) do
		labels[#labels + 1] = r.label
		for _, e in ipairs(r.col) do
			if type(e) == "table" then
				if e.breakdown then bkKeys[e.breakdown] = true end
				if e.modName then modEntries[#modEntries + 1] = e end
			end
		end
	end
	bkKeys[stat] = true
	-- PoB's chance to hit table (by distance) is under the accuracy part
	-- The cost multiplier comes from support gems: name them
	local costSources
	if stat:find("Cost$") and actor.mainSkill and actor.mainSkill.skillModList then
		local ok, list = pcall(actor.mainSkill.skillModList.Tabulate, actor.mainSkill.skillModList, "MORE", actor.mainSkill.skillCfg, "SupportManaMultiplier")
		if ok and type(list) == "table" then
			for _, e in ipairs(list) do
				local okN, kind, name = pcall(modSourceName, e.mod)
				if (e.value or 0) ~= 0 then
					costSources = costSources or {}
					costSources[#costSources + 1] = string.format("%s: %+g%% more cost", okN and tostring(name or kind) or tostring(e.mod.source), e.value)
				end
			end
		end
	end
	if stat == "HitChance" then
		bkKeys.AccuracyHitChance = true
		if type(out.Accuracy) == "number" then formula[#formula + 1] = string.format("Accuracy: %g (pob_explain Accuracy for its modifiers)", out.Accuracy) end
	end
	for k in pairs(bkKeys) do
		local ns, name = k:match("^(%a+)%.(%a+)$")
		local bd = ns and actor.breakdown[ns] and actor.breakdown[ns][name] or actor.breakdown[k]
			or (type(actor.breakdown.MainHand) == "table" and actor.breakdown.MainHand[k]) or nil
		if type(bd) == "table" then
			for _, line in ipairs(bd) do if type(line) == "string" then formula[#formula + 1] = strip(line) end end
			-- Defences: each item's own value (base and local modifiers), then the global increased and more
			if type(bd.slots) == "table" and #bd.slots > 0 then
				local t = { label = "By source: the item's own value (base and local modifiers), x global increased, x more = total", rows = {} }
				for _, sl in ipairs(bd.slots) do
					local name = sl.sourceName or (type(sl.item) == "table" and sl.item.name) or nil
					t.rows[#t.rows + 1] = string.format("%s%s: %s%s%s = %s", tostring(sl.source), name and (" (" .. strip(name) .. ")") or "",
						tostring(num(sl.base) or sl.base), sl.inc or "", sl.more or "", tostring(sl.total))
				end
				tables[#tables + 1] = t
			end
			if bd.rowList and bd.colList and #bd.rowList > 0 then
				local t = { label = bd.label and strip(bd.label) or nil, rows = {} }
				for i, row in ipairs(bd.rowList) do
					if i > 15 then break end
					local cells = {}
					for _, c in ipairs(bd.colList) do
						local v = row[c.key]
						if v ~= nil then cells[#cells + 1] = strip(c.label) .. ": " .. strip(tostring(v)) end
					end
					t.rows[#t.rows + 1] = table.concat(cells, " | ")
				end
				tables[#tables + 1] = t
			end
		end
	end
	-- PoB shows no formula for its combined total: the sum it makes at the end of CalcOffence
	if stat == "CombinedDPS" and #formula == 0 then
		local rate = out.HitSpeed or out.Speed or 0
		formula[1] = string.format("Hits %g/s (TotalDPS: average damage %g x %g hits per second)", num(out.TotalDPS) or 0, num(out.AverageDamage) or 0, num(rate) or 0)
		local impale = (out.ImpaleDPS or 0) * (out.PerSecondAverage and rate or 1)
		if impale > 0 then formula[#formula + 1] = string.format("+ impale %g/s", num(impale)) end
		if (out.TotalDotDPS or 0) > 0 then formula[#formula + 1] = string.format("+ damage over time %g/s (TotalDotDPS: ailments and the skill's own)", num(out.TotalDotDPS)) end
		if (out.CullMultiplier or 1) > 1 then formula[#formula + 1] = string.format("x %g culling strike", num(out.CullMultiplier)) end
		if (out.ReservationDpsMultiplier or 1) ~= 1 then formula[#formula + 1] = string.format("x %g enemy life reserved", num(out.ReservationDpsMultiplier)) end
		formula[#formula + 1] = string.format("= %g", num(out.CombinedDPS) or 0)
	end
	-- PoB writes the crit multiplier formula only when the enemy changes it: rebuild it the way CalcOffence computes it
	if stat == "CritMultiplier" and #formula == 0 and actor.mainSkill and actor.mainSkill.skillModList and type(out.CritMultiplier) == "number" then
		local list, cfg = actor.mainSkill.skillModList, actor.mainSkill.skillCfg
		local b, i, m = list:Sum("BASE", cfg, "CritMultiplier"), list:Sum("INC", cfg, "CritMultiplier"), list:More(cfg, "CritMultiplier")
		formula = { string.format("%g%% extra damage on crit (base)", b), string.format("x %.2f (%+g%% increased)", 1 + i / 100, i) }
		if m ~= 1 then formula[#formula + 1] = string.format("x %.2f (more/less)", m) end
		formula[#formula + 1] = string.format("= 1 + %.2f = %.2f (crit multiplier)", out.CritMultiplier - 1, out.CritMultiplier)
	end
	-- Modifiers behind the stat. Hit damage and DPS also get the damage, crit and speed modifiers of the skill,
	-- which PoB lists on other rows of the Calcs tab.
	local function addDamage(t)
		local names = { "Damage", t .. "Damage" }
		if t ~= "Physical" and t ~= "Chaos" then names[#names + 1] = "ElementalDamage" end
		modEntries[#modEntries + 1] = { modName = names, cfg = skillCfgName }
	end
	local dmgType = stat:match("^(%u%l+)Min$") or stat:match("^(%u%l+)Max$") or stat:match("^(%u%l+)HitAverage$")
	if dmgType and ({ Physical = 1, Lightning = 1, Cold = 1, Fire = 1, Chaos = 1 })[dmgType] then
		addDamage(dmgType)
	elseif stat == "AverageHit" or stat == "AverageDamage" or stat:find("DPS") then
		for _, t in ipairs({ "Physical", "Lightning", "Cold", "Fire", "Chaos" }) do
			if type(out[t .. "HitAverage"]) == "number" and out[t .. "HitAverage"] > 0 then addDamage(t) end
		end
		modEntries[#modEntries + 1] = { modName = { "CritChance", "CritMultiplier" }, cfg = skillCfgName }
		if stat:find("DPS") then modEntries[#modEntries + 1] = { modName = "Speed", cfg = skillCfgName } end
		-- Enemy side: damage it takes (shock, exposure, marks)
		local taken = { "DamageTaken", "DamageTakenWhenHit" }
		for _, t in ipairs({ "Physical", "Lightning", "Cold", "Fire", "Chaos" }) do
			if type(out[t .. "HitAverage"]) == "number" and out[t .. "HitAverage"] > 0 then
				taken[#taken + 1] = t .. "DamageTaken"
				if t ~= "Physical" and t ~= "Chaos" then taken[#taken + 1] = "ElementalDamageTaken" end
			end
		end
		modEntries[#modEntries + 1] = { modName = taken, enemy = true }
	end
	-- No Calcs row: a skill stat reads the skill's modifiers (with its weapon), a character stat the player's
	local skillStat = fromHand or ({ Speed = 1, CritChance = 1, CritMultiplier = 1, HitChance = 1 })[stat]
	if #modEntries == 0 then modEntries[1] = { modName = stat, cfg = (modOnly or skillStat) and skillCfgName or nil } end
	local mods, totals, seenMod = {}, {}, {}
	for _, e in ipairs(modEntries) do
		local cfg = (e.cfg and actor.mainSkill and actor.mainSkill[e.cfg .. "Cfg"] and copyTable(actor.mainSkill[e.cfg .. "Cfg"], true)) or {}
		cfg.source = e.modSource
		cfg.ignoreSourceInCheckConditions = true
		local store = (e.enemy and actor.enemy and actor.enemy.modDB) or (e.cfg and actor.mainSkill and actor.mainSkill.skillModList) or actor.modDB
		local names = type(e.modName) == "table" and e.modName or { e.modName }
		local ok, list = pcall(store.Tabulate, store, e.modType, cfg, unpack(names))
		for _, row in ipairs(ok and list or {}) do
			local m = row.mod
			local key = tostring(m.name) .. "|" .. tostring(m.type) .. "|" .. tostring(m.source) .. "|" .. tostring(row.value)
			if type(row.value) ~= "table" and not seenMod[key] then
				seenMod[key] = true
				local kind, from = modSourceName(m)
				mods[#mods + 1] = { stat = m.name, type = m.type, value = type(row.value) == "number" and num(row.value) or row.value,
					source = kind, from = from, enemy = e.enemy or nil }
				if type(row.value) == "number" then
					local tk = m.name .. " " .. m.type
					local tt = totals[tk] or { stat = m.name, type = m.type, total = m.type == "MORE" and 1 or 0, count = 0 }
					if m.type == "MORE" then tt.total = tt.total * (1 + row.value / 100) else tt.total = tt.total + row.value end
					tt.count = tt.count + 1
					totals[tk] = tt
				end
			end
		end
	end
	-- "more" multipliers first (each one scales everything), then increased, flat and the rest; largest first in each
	local TYPE_ORDER = { MORE = 1, INC = 2, BASE = 3, OVERRIDE = 4, FLAG = 5 }
	table.sort(mods, function(x, y)
		local ax, ay = type(x.value) == "number" and math.abs(x.value) or 0, type(y.value) == "number" and math.abs(y.value) or 0
		if x.type ~= y.type then
			local ox, oy = TYPE_ORDER[x.type] or 9, TYPE_ORDER[y.type] or 9
			if ox ~= oy then return ox < oy end
			return tostring(x.type) < tostring(y.type)
		end
		if ax ~= ay then return ax > ay end
		return tostring(x.from) < tostring(y.from)
	end)
	local totalList = {}
	for _, tt in pairs(totals) do
		totalList[#totalList + 1] = { stat = tt.stat, type = tt.type, count = tt.count,
			total = tt.type == "MORE" and num((tt.total - 1) * 100) or num(tt.total), unit = tt.type == "MORE" and "% more (combined)" or (tt.type == "INC" and "% increased" or nil) }
	end
	table.sort(totalList, function(x, y) return x.stat .. x.type < y.stat .. y.type end)
	local limit = a.limit or 40
	local shown = {}
	for i = 1, math.min(limit, #mods) do shown[i] = mods[i] end
	local skill = actor.mainSkill and actor.mainSkill.activeEffect and actor.mainSkill.activeEffect.grantedEffect
	local related, effective
	local function relate(keys)
		related = {}
		for _, k in ipairs(keys) do if type(out[k]) == "number" and out[k] ~= 0 then related[k] = num(out[k]) end end
	end
	if stat:find("DPS") or stat == "AverageHit" or stat == "AverageDamage" then
		relate({ "AverageHit", "AverageDamage", "Speed", "HitChance", "CritChance", "CritMultiplier", "CritEffect", "TotalDPS", "CombinedDPS", "FullDPS",
			"TotalDot", "BleedDPS", "IgniteDPS", "PoisonDPS", "WithDotDPS", "ManaCost", "ManaRegen" })
		-- Enemy side: resistance, penetration, damage taken (shock, exposure…), per damage type
		effective = {}
		for _, t in ipairs({ "Physical", "Lightning", "Cold", "Fire", "Chaos" }) do
			local m = out[t .. "EffMult"]
			if type(out[t .. "HitAverage"]) == "number" and out[t .. "HitAverage"] > 0 and type(m) == "number" then
				local lines = {}
				local bd = actor.breakdown[t .. "EffMult"] or (type(actor.breakdown.MainHand) == "table" and actor.breakdown.MainHand[t .. "EffMult"]) or {}
				for _, line in ipairs(bd) do if type(line) == "string" then lines[#lines + 1] = strip(line) end end
				local pen
				if t ~= "Physical" and t ~= "Chaos" and actor.mainSkill and actor.mainSkill.skillModList then
					pen = actor.mainSkill.skillModList:Sum("BASE", actor.mainSkill.skillCfg, t .. "Penetration", "ElementalPenetration")
				end
				-- "Critical Hits ignore Lightning Resistance" (Choir of the Storm): PoB computes crits and non-crits in two
				-- passes and the formula shows the non-crit one, so the resistance looks applied to every hit
				local critNote
				local sk = actor.mainSkill
				if t ~= "Physical" and sk and sk.skillModList and sk.skillCfg then
					local ele = t ~= "Chaos" and "IgnoreElementalResistances" or nil
					-- The skill's cfg keeps the CriticalStrike condition of PoB's last pass: set it both ways
					local function pass(isCrit)
						local cfg = setmetatable({ skillCond = setmetatable({ CriticalStrike = isCrit }, { __index = sk.skillCfg.skillCond or {} }) }, { __index = sk.skillCfg })
						return sk.skillModList:Flag(cfg, "Ignore" .. t .. "Resistance", ele) and true or false
					end
					local okC, crit = pcall(function() return pass(true) and not pass(false) end)
					if okC and crit then
						critNote = string.format("Critical hits ignore the enemy's %s resistance: the formula is for non-critical hits; PoB computes critical hits (%s%% chance) without the resistance.", t, tostring(num(out.CritChance) or "?"))
					end
				end
				effective[#effective + 1] = { type = t, multiplier = num(m), penetration = pen and pen ~= 0 and num(pen) or nil, formula = #lines > 0 and lines or nil, crits = critNote }
			end
		end
		if #effective == 0 then effective = nil end
	elseif stat:find("EHP") or stat:find("MaximumHitTaken") then
		relate({ "Life", "EnergyShield", "Mana", "Ward", "LifeUnreserved", "ManaUnreserved", "Armour", "Evasion", "EvadeChance", "BlockChance",
			"PhysicalDamageReduction", "FireResist", "ColdResist", "LightningResist", "ChaosResist", "TotalEHP",
			"PhysicalMaximumHitTaken", "FireMaximumHitTaken", "ColdMaximumHitTaken", "LightningMaximumHitTaken", "ChaosMaximumHitTaken",
			"totalEnemyDamageIn", "TotalNumberOfHits", "NumberOfMitigatedDamagingHits", "ConfiguredNotHitChance",
			"PhysicalEnemyDamage", "FireEnemyDamage", "ColdEnemyDamage", "LightningEnemyDamage", "ChaosEnemyDamage",
			"PhysicalTakenHit", "FireTakenHit", "ColdTakenHit", "LightningTakenHit", "ChaosTakenHit" })
	end
	-- EHP is hits you survive x the enemy's damage per hit: show both halves
	local steps
	if stat == "TotalEHP" then
		steps = {}
		for _, k in ipairs({ "TotalNumberOfHits", "NumberOfMitigatedDamagingHits", "ConfiguredNotHitChance" }) do
			local lines = {}
			for _, line in ipairs(actor.breakdown[k] or {}) do if type(line) == "string" then lines[#lines + 1] = strip(line) end end
			if #lines > 0 then steps[k] = lines end
		end
		if not next(steps) then steps = nil end
	end
	return {
		stat = stat, value = num(out[stat]), shown_as = #labels > 0 and labels or nil, kind = modOnly and "modifier" or nil, see_also = seeAlso,
		skill_group = group, skill = skill and skill.name or nil, active_skill = a.active_skill,
		other_active_skills = (function() local g = build.skillsTab.socketGroupList[group]; local n = activeSkillNames(g); return #n > 1 and n or nil end)(),
		related_outputs = related, effective_multipliers = effective,
		enemy = (effective or steps) and enemyInfo() or nil, config = hasKeys(gearConfig(a)) and gearConfig(a) or nil,
		formula = #formula > 0 and formula or nil, cost_multiplier_sources = costSources, steps = steps, tables = #tables > 0 and tables or nil,
		modifier_totals = totalList, modifiers = shown, modifiers_total = #mods,
		note = (modOnly and "Not a PoB output: the modifiers with this name that apply to the main skill, with their totals. " or "") ..
			(seeAlso and "PoB's Calcs tab shows this stat through see_also: explain one of those for the full formula. " or "") ..
			(steps and "TotalEHP = hits you survive x enemy damage per hit (totalEnemyDamageIn, set by the enemy config): 'steps' break the hits down. " or "") ..
			"From Path of Building's Calcs tab (the breakdown shown on hover). Values are for the skill named in 'skill' (the main skill unless group / active_skill say otherwise) and the current config. " ..
			(#mods > limit and ("Showing the " .. limit .. " largest modifiers of " .. #mods .. ". ") or ""),
	}
end

-- Read or change PoB's Configuration tab (charges, buffs, enemy state, boss type…).
function M.config(a)
	needBuild()
	if hasKeys(a.set) then
		local before = key(build.calcsTab.mainOutput)
		local saved = {}
		local ok, e = pcall(setConfig, a.set, saved)
		if not ok then restoreConfig(saved); error(e, 0) end
		pcall(build.configTab.UpdateControls, build.configTab)
		recalc()
		local now = {}
		for var in pairs(a.set) do now[var] = configNow(var) end
		local after = build.calcsTab.mainOutput
		return { set = now, changes = deltas(before, after), key_stats = key(after) }
	end
	local q, limit = (a.query or ""):lower(), a.limit or 40
	-- Words players use for what PoB names otherwise
	local SYNONYMS = { range = "distance", far = "distance", close = "distance", near = "distance" }
	local q2 = SYNONYMS[q]
	local rows, total, section = {}, 0, ""
	for _, vd in ipairs(configVars()) do
		if vd.section then section = vd.section
		elseif vd.var and vd.type then
			local value, isDefault = configValue(vd)
			local ctrl = build.configTab.varControls and build.configTab.varControls[vd.var]
			local relevant = true
			if ctrl and ctrl.IsShown then
				local ok, shown = pcall(ctrl.IsShown, ctrl)
				relevant = not ok or shown == true
			end
			local label = strip(vd.label or vd.var)
			local hay = (vd.var .. "\n" .. label .. "\n" .. section .. "\n" .. tostring(vd.tooltip or "")):lower()
			if (q == "" or hay:find(q, 1, true) or (q2 and hay:find(q2, 1, true))) and (relevant or a.include_hidden) and (not a.changed_only or not isDefault) then
				total = total + 1
				if #rows < limit then
					local choices
					if vd.type == "list" then
						choices = {}
						for _, it in ipairs(vd.list or {}) do choices[#choices + 1] = it.val end
					end
					rows[#rows + 1] = {
						var = vd.var, label = label, section = section, type = vd.type, value = value, unset = value == nil or nil,
						is_default = isDefault, hidden = (not relevant) or nil, choices = choices,
					}
				end
			end
		end
	end
	-- What each changed option is worth: the build with only that option back to PoB's default
	local metric
	if a.changed_only and #rows > 0 then
		local o = build.calcsTab.mainOutput
		local full = (o.FullDPS or 0) > 0
		metric = full and "FullDPS" or "CombinedDPS"
		local function measure(cfg)
			local ok, out = pcall(withTemp, cfg, nil, function() return miscCalc()({}, full) end)
			return ok and type(out) == "table" and out or nil
		end
		local base = measure({})
		local function pct(now, was) return (was and was ~= 0 and now) and math.floor((was - now) / math.abs(was) * 1000 + 0.5) / 10 or nil end
		if base then
			for _, r in ipairs(rows) do
				local out = measure({ [r.var] = "default" })
				if out then
					r.worth_pct, r.ehp_worth_pct = pct(out[metric], base[metric]), pct(out.TotalEHP, base.TotalEHP)
					if r.worth_pct == 0 and r.ehp_worth_pct == 0 then r.worth_pct, r.ehp_worth_pct, r.no_effect = nil, nil, true end
				end
			end
			table.sort(rows, function(x, y) return math.abs(x.worth_pct or 0) + math.abs(x.ehp_worth_pct or 0) > math.abs(y.worth_pct or 0) + math.abs(y.ehp_worth_pct or 0) end)
		end
	end
	return {
		total_matches = total, options = rows, objective = metric,
		note = "Options PoB hides for this build are skipped unless include_hidden. 'unset' options use PoB's own rule (for '(if not maximum)': the maximum). Set them with pob_config set, or try them without changing the build with pob_what_if config." ..
			(metric and " worth_pct / ehp_worth_pct: what " .. metric .. " / EHP lose when only that option goes back to PoB's default (negative: the option costs that much); no_effect: it changes neither. An option the player cannot keep up in a real fight (a state no skill applies, charges never generated) inflates the numbers by its worth." or ""),
	}
end

-- What each piece of the build is worth, in one call: equipped items and jewels, skill groups (buffs, auras, curses),
-- supports of the damage skills, notables and keystones, and the config options changed from PoB's defaults. Each is
-- taken out alone; pieces overlap, so their worths do not add up. Changes nothing.
function M.worth(a)
	needBuild()
	local o0 = build.calcsTab.mainOutput
	local objective = a.objective or (((o0.FullDPS or 0) > 0) and "FullDPS" or "CombinedDPS")
	local full = objective == "FullDPS"
	local want = {}
	for _, k in ipairs(a.kinds or { "items", "skills", "supports", "passives", "config" }) do want[k] = true end
	local it, spec, list = build.itemsTab, build.spec, build.skillsTab.socketGroupList
	local t0, budget = os.clock(), a.time_budget_s or 60
	return withTemp(gearConfig(a), nil, function()
		local calc, critCtx = Crit.wrap(miscCalc()), {}
		local base = calc({}, full)
		checkObjective(objective, base, "objective")
		local b0, e0 = base[objective] or 0, base.TotalEHP or 0
		local rows, skipped = {}, {}
		local function add(kind, name, where, out)
			if type(out) ~= "table" then return end
			rows[#rows + 1] = { kind = kind, name = name, where = where,
				worth_pct = b0 ~= 0 and num((b0 - (out[objective] or 0)) / math.abs(b0) * 100) or 0,
				ehp_worth_pct = e0 ~= 0 and num((e0 - (out.TotalEHP or 0)) / e0 * 100) or 0, crit_only = Crit.row(critCtx, out, base, objective, true) }
		end
		local function timeUp(kind) if os.clock() - t0 > budget then skipped[kind] = true; return true end end
		local function measure(fn, undo)
			local ok, out = pcall(function() fn(); return calc({}, full) end)
			undo()
			return ok and out or nil
		end
		if want.items then
			local main = list[build.mainSocketGroup]
			local mainSet = main and groupWeaponSet(main) or 1
			local slots = {}
			for _, n in ipairs({ "Weapon 1", "Weapon 2", "Weapon 1 Swap", "Weapon 2 Swap", "Weapon 1 Set 3", "Weapon 2 Set 3", "Helmet", "Body Armour", "Gloves", "Boots", "Amulet", "Ring 1", "Ring 2", "Ring 3", "Belt", "Charm 1", "Charm 2", "Charm 3", "Charm 4", "Charm 5", "Charm 6", "Flask 1", "Flask 2", "Arm 1", "Arm 2", "Leg 1", "Leg 2" }) do
				if (Sets.ofSlot(n) or mainSet) == mainSet and it.slots[n] then slots[#slots + 1] = { n, it.slots[n] } end
			end
			for id, sock in pairs(it.sockets or {}) do
				local node = spec.nodes[id]
				if node and node.alloc then slots[#slots + 1] = { "Jewel " .. id, sock } end
			end
			for _, e in ipairs(slots) do
				local slot = e[2]
				local item = slot and slot.selItemId and slot.selItemId ~= 0 and it.items[slot.selItemId]
				if item and not timeUp("items") then
					local sel = slot.selItemId
					add("item", tostring(item.name):gsub(",.*$", ""), e[1], measure(function() slot.selItemId = 0 end, function() slot.selItemId = sel end))
				end
			end
		end
		if want.skills then
			for i, g in ipairs(list) do
				if i ~= build.mainSocketGroup and g.enabled ~= false and not timeUp("skills") then
					add("skill", groupName(g, i), "group " .. i, measure(function() g.enabled = false end, function() g.enabled = true end))
				end
			end
		end
		if want.supports then
			-- Twin groups (the same gems: often two parts of one skill) lose a support together, measured once
			local function key(g)
				local t = {}
				for _, gem in ipairs(g.gemList or {}) do if gem.enabled ~= false then t[#t + 1] = gemName(gem) end end
				table.sort(t)
				return table.concat(t, "|")
			end
			local sets, byKey = {}, {}
			for i, g in ipairs(list) do
				if g.enabled ~= false and (i == build.mainSocketGroup or (full and g.includeInFullDPS)) then
					local k = key(g)
					if byKey[k] then table.insert(byKey[k], i) else byKey[k] = { i }; sets[#sets + 1] = byKey[k] end
				end
			end
			for _, set in ipairs(sets) do
				local g = list[set[1]]
				local where = groupName(g, set[1]) .. (#set > 1 and (" (groups " .. table.concat(set, ", ") .. ")") or (" (group " .. set[1] .. ")"))
				for k = #(g.gemList or {}), 1, -1 do
					local gem = g.gemList[k]
					local ge = gem.gemData and gem.gemData.grantedEffect
					if ge and ge.support and gem.enabled ~= false and not timeUp("supports") then
						-- Taken out of each group, as pob_suggest_gems measures supports in place (PoB's calc does not read gem.enabled alone)
						local name, taken = gemName(gem), {}
						add("support", gem.gemData.name or gem.nameSpec, where, measure(function()
							for _, gi in ipairs(set) do
								local og = list[gi]
								for j = #og.gemList, 1, -1 do if og.gemList[j].enabled ~= false and gemName(og.gemList[j]) == name then taken[#taken + 1] = { og, j, table.remove(og.gemList, j) }; break end end
							end
						end, function() for t = #taken, 1, -1 do table.insert(taken[t][1].gemList, taken[t][2], taken[t][3]) end end))
					end
				end
			end
		end
		if want.passives then
			for id, node in pairs(spec.allocNodes) do
				if (node.type == "Notable" or node.type == "Keystone") and not node.isQuestReward and not timeUp("passives") then
					local okR, out = pcall(calc, { removeNodes = { [node] = true, [id] = true } }, full)
					add(node.type == "Keystone" and "keystone" or "passive", node.dn, node.ascendancyName and ("ascendancy " .. node.ascendancyName) or ("node " .. id), okR and out or nil)
				end
			end
		end
		if want.config then
			for var in pairs(changedConfig()) do
				if not timeUp("config") then
					local okC, out = pcall(withTemp, { [var] = "default" }, nil, function() return miscCalc()({}, full) end)
					add("config", var, "config", okC and out or nil)
				end
			end
		end
		local limit = a.limit or 25
		local nothing, costs, top, defence = {}, {}, {}, {}
		for _, r in ipairs(rows) do
			if r.worth_pct == 0 and r.ehp_worth_pct == 0 then nothing[#nothing + 1] = r
			elseif r.worth_pct < 0 then costs[#costs + 1] = r
			else top[#top + 1] = r end
			if r.ehp_worth_pct > 0 then defence[#defence + 1] = r end
		end
		table.sort(top, function(x, y) if x.worth_pct ~= y.worth_pct then return x.worth_pct > y.worth_pct end return x.ehp_worth_pct > y.ehp_worth_pct end)
		table.sort(costs, function(x, y) return x.worth_pct < y.worth_pct end)
		table.sort(defence, function(x, y) return x.ehp_worth_pct > y.ehp_worth_pct end)
		table.sort(nothing, function(x, y) if x.kind ~= y.kind then return x.kind < y.kind end return x.name < y.name end)
		local function cut(t, n) local r = {} for i = 1, math.min(n, #t) do r[i] = t[i] end return r end
		local nothingNames, seen = {}, {}
		for _, r in ipairs(nothing) do
			-- Quest rewards are part of the character, not an assumption to question
			local label = r.kind .. ": " .. r.name .. ((r.kind == "item" or r.kind == "support") and " (" .. r.where .. ")" or "")
			if not (r.kind == "config" and r.name:match("^quest")) and #nothingNames < 40 and not seen[label] then seen[label] = true; nothingNames[#nothingNames + 1] = label end
		end
		-- Conditions the config forces: a skill that applies one measures 0 here, yet keeps it up in game
		local forced = {}
		for var, v in pairs(changedConfig()) do if var:match("^condition") and v == true then forced[#forced + 1] = var end end
		table.sort(forced)
		local sk = {}
		for k in pairs(skipped) do sk[#sk + 1] = k end
		table.sort(sk)
		return {
			objective = objective, base = num(b0), evaluated = #rows,
			worth_most = cut(top, limit), defence = #defence > 0 and cut(defence, 10) or nil, costs = #costs > 0 and cut(costs, 10) or nil,
			measured_nothing = #nothingNames > 0 and nothingNames or nil, not_measured_for_time = #sk > 0 and sk or nil,
			config_forces = #forced > 0 and forced or nil, crit_only_warning = Crit.warning(critCtx.critWhy),
			note = "Nothing was changed in the build. worth_pct / ehp_worth_pct: what " .. objective .. " / EHP lose when that piece alone is taken out (an item or jewel removed, a skill group or support turned off, a notable or keystone without its stats, a config option back to PoB's default). " ..
				"Pieces overlap (two sources of the same buff), so worths do not add up. costs: pieces the objective is better without (often a defence or a requirement). " ..
				"measured_nothing: PoB counts nothing for them in this objective or EHP; they may give what PoB does not measure (speed, area, ailments, comfort): ask before calling them useless. config_forces: conditions the config sets by hand (an enemy Shocked, Blinded…): the skills that apply them in game measure 0 here, so never drop those from this list alone. Supports of twin groups (same gems) are taken out of all of them together.",
		}
	end)
end

do
-- Rank every support gem that can support a skill group, by computing each one in PoB (like PoB's own
-- 'sort gems by DPS' dropdown), either in a new socket or in place of an existing support.
-- What a support's modifiers depend on (Ferocity: a Frenzy Charge to consume), read from its stat map
-- A support whose effect needs enemies to die or corpses (an explosion on death, a charge on kill): nothing against a single boss
local function needsKills(ge)
	local d = type(ge.description) == "string" and ge.description:lower() or ""
	for _, w in ipairs({ "kill", "kills", "killed", "killing", "die", "dies", "death", "slain", "corpse", "corpses" }) do
		if d:find("%f[%a]" .. w .. "%f[%A]") then return true end
	end
	return false
end
-- A support that limits when the skill can be used (after moving, after Combo, while stationary): PoB counts its bonus
-- as if the skill were used nonstop
local function limitedUse(ge)
	local adds = false
	for _, t in ipairs(ge.addSkillTypes or {}) do if type(SkillType) == "table" and t == SkillType.HasUsageCondition then adds = true end end
	local d = type(ge.description) == "string" and ge.description:lower() or ""
	return adds and (d:find("only be used") or d:find("cannot be used") or d:find("before use")) and true or false
end
local function gemNeeds(ge)
	local mods = {}
	local function take(map)
		for _, list in pairs(type(map) == "table" and map or {}) do
			for _, m in ipairs(type(list) == "table" and list or {}) do if type(m) == "table" then mods[#mods + 1] = m end end
		end
	end
	take(ge.statMap)
	for _, set in pairs(ge.statSets or {}) do take(set.statMap) end
	local ok, c = pcall(modConditions, mods)
	return ok and c or nil
end
function M.suggest_gems(a)
	needBuild()
	local gi = a.group or build.mainSocketGroup
	local g = groupAt(gi)
	local actives = g.displaySkillList or {}
	if #actives == 0 then error("Skill group #" .. tostring(gi) .. " has no active skill to support", 0) end
	local replaceIdx = a.replace and gemIndex(g, a.replace, gi)
	a.config = gearConfig(a)
	-- Groups with the same gems (often two parts of one skill counted in Full DPS) get the same change with also_groups
	local function gemsKey(grp)
		local names = {}
		for _, gem in ipairs(grp.gemList or {}) do if gem.enabled ~= false then names[#names + 1] = gemName(gem) end end
		table.sort(names)
		return table.concat(names, "|")
	end
	local also, alsoIdx, twins = {}, {}, {}
	for _, ti in ipairs(a.also_groups or {}) do
		local tg = groupAt(ti)
		if tg == g then error("also_groups lists the group itself (" .. ti .. ")", 0) end
		also[#also + 1] = { g = tg, rep = a.replace and gemIndex(tg, a.replace, ti) or nil }
		alsoIdx[ti] = true
	end
	for i, og in ipairs(build.skillsTab.socketGroupList) do
		if og ~= g and og.enabled ~= false and not alsoIdx[i] and gemsKey(og) == gemsKey(g) then twins[#twins + 1] = i end
	end
	-- Put a gem at an index (nil: add it) in a group; returns the undo
	local function put(grp, idx, gem)
		if idx then local old = grp.gemList[idx]; grp.gemList[idx] = gem; return function() grp.gemList[idx] = old end end
		table.insert(grp.gemList, gem)
		return function() table.remove(grp.gemList) end
	end
	local function findGem(grp, name)
		for k, gem in ipairs(grp.gemList or {}) do if gemName(gem) == name then return k end end
	end
	return withTemp(a.config, nil, function()
		local calcFunc = miscCalc()
		local base0 = calcFunc({}, true)
		local metric, metricNote = a.metric, nil
		if not metric then
			-- A group outside Full DPS (a buff, an aura, a mark) is worth what it does for the skills in it
			if (base0.FullDPS or 0) > 0 then
				metric = "FullDPS"
				if not g.includeInFullDPS then metricNote = "Group " .. tostring(gi) .. " is not in Full DPS: its supports are ranked by what they change in the Full DPS of the skills that are (a buff, an aura, a mark). Set metric for another stat." end
			elseif gi == build.mainSocketGroup then metric = "CombinedDPS"
			else error("Group #" .. tostring(gi) .. " is not the main skill and the build has no Full DPS: set metric, or make it the main skill with pob_apply", 0) end
		end
		local enemyType = configValue(findVar("enemyIsBoss"))
		local vsBoss = enemyType ~= nil and enemyType ~= "None"
		-- PoE2 skill gems hold at most 5 supports
		local supports = 0
		for _, gem in ipairs(g.gemList or {}) do
			local ge = gem.gemData and gem.gemData.grantedEffect
			if ge and ge.support and gem.enabled ~= false then supports = supports + 1 end
		end
		local useFull = metric == "FullDPS"
		local base = useFull and base0 or calcFunc({}, false)
		local b0 = base[metric]
		checkObjective(metric, base, "metric")
		if type(b0) ~= "number" then error("Unknown or empty metric '" .. metric .. "'", 0) end
		local inGroup, usedElsewhere = {}, {}
		for _, gem in ipairs(g.gemList) do inGroup[gemName(gem)] = true end
		for _, og in ipairs(build.skillsTab.socketGroupList) do
			if og ~= g then for _, gem in ipairs(og.gemList or {}) do usedElsewhere[gemName(gem)] = true end end
		end
		local cands, seen = {}, {}
		for _, gd in pairs(build.data.gems) do
			local ge = gd.grantedEffect
			if ge and ge.support and not ge.fromItem and not ge.fromTree and not ge.legacy and not inGroup[gd.name] and not seen[gd.name]
				and not (a.exclude_lineage and ge.isLineage) then
				for _, act in ipairs(actives) do
					if calcLib.canGrantedEffectSupportActiveSkill(ge, act) then seen[gd.name] = true; cands[#cands + 1] = gd; break end
				end
			end
		end
		table.sort(cands, function(x, y) return x.name < y.name end)
		local t0, budget, rows, evaluated = os.clock(), a.time_budget_s or 30, {}, 0
		local function withGem(gd, fn)
			local inst = newGem(gd, nil, a.quality)
			local undo = { put(g, replaceIdx, inst) }
			for _, t in ipairs(also) do undo[#undo + 1] = put(t.g, t.rep, newGem(gd, nil, a.quality)) end
			local ok, out = pcall(fn)
			for k = #undo, 1, -1 do undo[k]() end
			return ok and out or nil, inst
		end
		-- Ranking pass with the options PoB uses to sort its own gem list (tree and items unchanged, no EHP; older PoB ignores them),
		-- then every row shown is computed in full
		local fast = { nodeAlloc = true, requirementsItems = true, requirementsGems = true, skipEHP = true, fullDPSOnly = useFull or nil }
		local fb0 = calcFunc({}, useFull, fast)[metric] or b0
		local ranked = {}
		for _, gd in ipairs(cands) do
			if os.clock() - t0 > budget then break end
			local out = withGem(gd, function() return calcFunc({}, useFull, fast) end)
			evaluated = evaluated + 1
			if out and type(out[metric]) == "number" then ranked[#ranked + 1] = { gd = gd, gain = out[metric] - fb0, dps = out.CombinedDPS or 0 } end
		end
		-- Mana: the supports that make the skill affordable, the one that costs least damage first
		-- (a cooldown support saves all the mana by barely using the skill)
		local forMana = metric == "ManaNetPerSecond"
		local function better(x, y)
			if forMana then
				local px, py = x.gain > 1e-6, y.gain > 1e-6
				if px ~= py then return px end
				if math.abs(x.dps - y.dps) > 1e-6 then return x.dps > y.dps end
			end
			if x.gain ~= y.gain then return x.gain > y.gain end
			return (x.gd and x.gd.name or x.name) < (y.gd and y.gd.name or y.name)
		end
		table.sort(ranked, better)
		for i = 1, math.min((a.limit or 10) + 5, #ranked) do
			local gd = ranked[i].gd
			local out, inst = withGem(gd, function() return calcFunc({}, useFull) end)
			if out and type(out[metric]) == "number" then
				local ms = mainSkillMana(out)
				rows[#rows + 1] = {
					name = gd.name, gain = num(out[metric] - b0), gain_pct = b0 ~= 0 and metric ~= "ManaNetPerSecond" and num((out[metric] - b0) / math.abs(b0) * 100) or nil,
					lineage = gd.grantedEffect.isLineage or nil, used_in_another_group = usedElsewhere[gd.name] or nil,
					level = inst.level ~= 1 and inst.level or nil, changes = deltas(base, out), seconds_of_casting = ms and ms.seconds_of_casting or nil, gd = gd,
					needs = gemNeeds(gd.grantedEffect), description = type(gd.grantedEffect.description) == "string" and gd.grantedEffect.description or nil,
					needs_kills = needsKills(gd.grantedEffect) or nil, limited_use = limitedUse(gd.grantedEffect) or nil,
					dps = out.CombinedDPS or 0,
					damage_change_pct = forMana and (base.CombinedDPS or 0) ~= 0 and num(((out.CombinedDPS or 0) - base.CombinedDPS) / math.abs(base.CombinedDPS) * 100) or nil,
				}
			end
		end
		-- What each support already in the group is worth: the loss when it is taken out alone
		local current = {}
		for i = #g.gemList, 1, -1 do
			local gem = g.gemList[i]
			local ge = gem.gemData and gem.gemData.grantedEffect
			if ge and ge.support and gem.enabled ~= false then
				table.remove(g.gemList, i)
				local back = {}
				for _, t in ipairs(also) do
					local k = findGem(t.g, gemName(gem))
					if k then local tgem = table.remove(t.g.gemList, k); back[#back + 1] = function() table.insert(t.g.gemList, k, tgem) end end
				end
				local ok, out = pcall(calcFunc, {}, useFull)
				for k = #back, 1, -1 do back[k]() end
				table.insert(g.gemList, i, gem)
				if ok and type(out[metric]) == "number" then
					local manaDiff = num((base.ManaCost or 0) - (out.ManaCost or 0))
					local wp = b0 ~= 0 and num((b0 - out[metric]) / math.abs(b0) * 100) or nil
					-- A support PoB values little is often there for what PoB does not count: say what it does. One that takes
					-- damage away ("less damage" for an effect) is another case: the player must hear it
					local costs = (wp and wp < -0.1) or nil
					local little = (wp and wp < 3 and not costs) or nil
					table.insert(current, 1, { name = gemName(gem), index = i, worth = num(b0 - out[metric]), worth_pct = wp,
						mana_cost = manaDiff ~= 0 and manaDiff or nil, needs = gemNeeds(ge), measured_little = little, lowers_metric = costs,
						what_it_does = (little or costs) and type(ge.description) == "string" and ge.description or nil })
				end
			end
		end
		-- Only supports that raise the metric are ranked (a list of zero gains in alphabetical order says nothing)
		local positive, noGain = {}, 0
		for _, r in ipairs(rows) do if (r.gain or 0) > 1e-9 * math.max(1, math.abs(b0)) then positive[#positive + 1] = r else noGain = noGain + 1 end end
		rows = positive
		-- Against a boss, supports that need enemies to die go last: PoB counts their effect, a single boss gives none
		local killNames = {}
		table.sort(rows, function(x, y)
			if vsBoss and (x.needs_kills or false) ~= (y.needs_kills or false) then return not x.needs_kills end
			return better(x, y)
		end)
		for _, r in ipairs(rows) do if r.needs_kills then killNames[#killNames + 1] = r.name end end
		-- A support worth nothing frees its socket: the best pair is the top gem added plus another in its place
		local combo
		if not replaceIdx and #rows >= 2 then
			local useless
			for _, c in ipairs(current) do
				if (c.worth_pct or 0) <= 0.1 and (not useless or (c.worth or 0) < (useless.worth or 0)) then useless = c end
			end
			if useless then
				local top = math.min(4, #rows)
				for i = 1, top do
					for j = 1, top do
						if i ~= j then
							local undo = { put(g, useless.index, newGem(rows[j].gd, nil, a.quality)), put(g, nil, newGem(rows[i].gd, nil, a.quality)) }
							for _, t in ipairs(also) do
								local k = findGem(t.g, useless.name)
								if k then undo[#undo + 1] = put(t.g, k, newGem(rows[j].gd, nil, a.quality)) end
								undo[#undo + 1] = put(t.g, nil, newGem(rows[i].gd, nil, a.quality))
							end
							local ok, out = pcall(calcFunc, {}, useFull)
							for k = #undo, 1, -1 do undo[k]() end
							if ok and type(out[metric]) == "number" and (not combo or out[metric] > combo.value) then
								combo = { value = out[metric], add = rows[i].name, replace = useless.name, with = rows[j].name }
							end
						end
					end
				end
				if combo and combo.value <= b0 then combo = nil end
				if combo then
					combo.gain_pct = b0 ~= 0 and metric ~= "ManaNetPerSecond" and num((combo.value - b0) / math.abs(b0) * 100) or nil
					combo.value = num(combo.value)
				end
			end
		end
		build.skillsTab:ProcessSocketGroup(g)
		for _, t in ipairs(also) do build.skillsTab:ProcessSocketGroup(t.g) end
		for _, r in ipairs(rows) do r.gd = nil; r.dps = nil end
		for _, c in ipairs(current) do c.index = nil end
		local out = {}
		for i = 1, math.min(a.limit or 10, #rows) do out[i] = rows[i] end
		return {
			group = gi, mode = replaceIdx and ("replace " .. gemName(g.gemList[replaceIdx])) or "add a support", metric = metric, base = num(b0), enemy = enemyInfo(),
			candidates = #cands, evaluated = evaluated, results = out, current_supports = current, best_with_useless_support_replaced = combo,
			no_gain = noGain > 0 and noGain or nil, metric_note = metricNote,
			mana_note = forMana and "Ranked by damage kept among the supports that raise ManaNetPerSecond (gain is mana per second); damage_change_pct is the main skill's damage. A support with a cooldown saves mana by using the skill rarely." or nil,
			group_full = (not replaceIdx and supports >= 5) and string.format("Group %d already holds %d supports, the most a skill gem can have: an added support needs a socket it does not have. Use replace, or read best_with_useless_support_replaced.", gi, supports) or nil,
			config_note = (function()
				local t = {}
				local canBlind
				for _, r in ipairs(out) do
					for _, n in ipairs(r.needs or {}) do
						if n.met and n.charges then
							local consumes = type(r.description) == "string" and r.description:lower():find("consume") ~= nil
							t[#t + 1] = consumes and string.format("%s consumes %s Charges, and the config says the player always has %s (%s): check the build gains them as fast as the skill uses them", r.name, n.charges, n.needs_at_least or 1, n.option)
								or string.format("%s needs %s Charges, which the config gives (%s): check the player has them in fights", r.name, n.charges, n.option)
							break
						elseif n.met and n.option == "conditionEnemyBlinded" then
							if canBlind == nil then canBlind = buildCanBlind() end
							if canBlind == false then t[#t + 1] = r.name .. " needs a Blinded enemy, which only the config provides: nothing in the build blinds"; break end
						end
					end
				end
				return #t > 0 and (table.concat(t, ". ") .. ".") or nil
			end)(),
			limited_use_note = (function()
				local names = {}
				for _, r in ipairs(out) do if r.limited_use then names[#names + 1] = r.name end end
				return #names > 0 and (table.concat(names, ", ") .. (#names == 1 and " limits" or " limit") .. " when the skill can be used (see description): PoB counts the bonus as if it were used nonstop, so the real gain is lower. Ask the player how they play before recommending one.") or nil
			end)(),
			kills_note = #killNames > 0 and string.format("%s " .. (#killNames == 1 and "needs" or "need") .. " enemies to die (or corpses): PoB counts their effect%s.", table.concat(killNames, ", "),
				vsBoss and ", but a single boss gives none, so they are listed last" or "; it is real only when enemies die in numbers (maps)") or nil,
			verdict = #rows == 0 and string.format("No support gem raises %s for this skill: %d were tested in its group. Supports help damage, speed or ailments; for %s look at gear, passives or another skill.", metric, evaluated, metric) or nil,
			also_groups = #also > 0 and a.also_groups or nil, twin_groups = #twins > 0 and twins or nil,
			twin_note = #twins > 0 and ("Group(s) " .. table.concat(twins, ", ") .. " have the same gems (often another part of the same skill, counted in Full DPS). These numbers change group " .. gi .. " only: pass also_groups to make the same change there too.") or nil,
			note = (evaluated < #cands and "Time budget reached: not every support was evaluated. " or "") ..
				"Nothing was changed. 'add' assumes a free support socket (PoB does not know how many sockets the gem has: ask the player). current_supports: what each support in the group is worth now for this metric, and the mana cost it adds per cast. " ..
				"A low worth (measured_little, with what_it_does) means PoB counts little of it for this metric, not that it is useless: players keep supports for area, projectile speed, duration, reach or mechanics PoB does not model (seals, whirlwinds, triggers). Never tell the player to drop one from its worth alone: ask what it does for them first. lowers_metric is different: the support takes that much away now (a negative worth). Say so, with what it gives in return, and what another support in its place would add (replace). best_with_useless_support_replaced tests the top gem added together with another in place of the support worth least. " ..
				"Look at 'changes' for side effects (e.g. an ailment or speed that drops). 'needs' lists the config options a support's effect depends on (a charge to consume, a condition) and whether the config meets them now (met): when the player does not really have it, the gain is not real. Lineage supports are rare; a support already used in another group may not be allowed twice (PoB warns after pob_apply).",
		}
	end)
end
end

-- Compare the loaded build with another one: stats, passives, items, skills, config.
local function snapshot()
	local calcFunc = miscCalc()
	local full = calcFunc({}, true)
	local nodes = {}
	for id, node in pairs(build.spec.allocNodes or {}) do
		if node.type ~= "ClassStart" and node.type ~= "AscendClassStart" then nodes[id] = node end
	end
	local items = {}
	for _, slot in ipairs(build.itemsTab.orderedSlots) do
		local item = slot.selItemId and build.itemsTab.items[slot.selItemId]
		if item and slot:IsShown() then
			-- Every modifier line (implicit, explicit, rune, enchant…), to compare two items of the same name
			local lines = {}
			for _, k in ipairs({ "enchantModLines", "runeModLines", "implicitModLines", "explicitModLines" }) do
				for _, l in ipairs(item[k] or {}) do
					-- Item properties (damage, crit, charges held) are not modifiers
					local t = l.line and strip(l.line)
					if t and not t:match("^Currently has") and not (t:match("^%u[%a ]*: [%d%+%-]") and not t:match("^Bonded:")) then lines[#lines + 1] = t end
				end
			end
			items[slot.slotName] = { name = item.name, base = item.baseName, rarity = item.rarity, lines = lines, raw = item:BuildRaw() }
		end
	end
	-- Skill groups keyed by their gems in any order, with levels and qualities
	local groups = {}
	for _, g in ipairs(build.skillsTab.socketGroupList) do
		local gems, names = {}, {}
		for _, gem in ipairs(g.gemList or {}) do
			gems[#gems + 1] = { name = gemName(gem), level = gem.level, quality = gem.quality }
			names[#names + 1] = gemName(gem)
		end
		if #gems > 0 then
			local sorted = {}
			for i, n in ipairs(names) do sorted[i] = n end
			table.sort(sorted)
			groups[#groups + 1] = { text = table.concat(names, " + "), key = table.concat(sorted, "+"), gems = gems }
		end
	end
	local config = changedConfig()
	local stats = key(build.calcsTab.mainOutput)
	stats.FullDPS = num(full.FullDPS)
	return {
		name = buildName, class = build.spec.curClassName, ascendancy = build.spec.curAscendClassName, level = build.characterLevel,
		main_skill = mainSkillInfo(), stats = stats, nodes = nodes, items = items, groups = groups, config = config,
	}
end

-- Who the builds of a group are: each one computed with its own config, then the loaded build put back
function M.group_players(a)
	needBuild()
	local curXml, curName, mine = build:SaveDB("code"), buildName, {}
	local nMine = 0
	for id, node in pairs(build.spec.allocNodes) do if node.type ~= "ClassStart" and node.type ~= "AscendClassStart" and not node.ascendancyName then mine[id] = true; nMine = nMine + 1 end end
	local out = {}
	for i, xml in ipairs(a.xmls) do
		local ok, row = pcall(function()
			loadBuildFromXML(xml, "player " .. i)
			Quest.restore()
			if not build.spec then error("PoB could not load this build", 0) end
			local s = snapshot()
			local shared = 0
			for id in pairs(s.nodes) do if mine[id] then shared = shared + 1 end end
			-- Every weapon set, those not in use too
			local w = {}
			for _, slot in ipairs({ "Weapon 1", "Weapon 2", "Weapon 1 Swap", "Weapon 2 Swap", "Weapon 1 Set 3", "Weapon 2 Set 3" }) do
				local sl = build.itemsTab.slots[slot]
				local it = sl and build.itemsTab.items[sl.selItemId or 0]
				if it then w[#w + 1] = (it.rarity == "UNIQUE" and it.title or it.rarity:lower() .. " " .. tostring(it.baseName)) .. (Sets.ofSlot(slot) > 1 and " (set " .. Sets.ofSlot(slot) .. ")" or "") end
			end
			local mg, T = build.skillsTab.socketGroupList[build.mainSocketGroup], SkillType
			local act = mg and mg.displaySkillList and mg.displaySkillList[mg.mainActiveSkill or 1]
			local t = act and act.activeEffect and act.activeEffect.grantedEffect.skillTypes or {}
			local st, lost = s.stats, (not hasDamageSkill() or t[T.Herald] or t[T.Warcry] or t[T.Banner]) and true or nil
			-- Gems as PoB reads them: it knows which gem a renamed or replaced id stands for
			local skills = {}
			for gi, g in ipairs(build.skillsTab.socketGroupList) do
				local list = {}
				for _, gem in ipairs(g.enabled ~= false and not g.source and g.gemList or {}) do
					if gem.enabled ~= false and (gem.nameSpec or "") ~= "" then list[#list + 1] = { name = gemName(gem), gem_id = gem.gemData and gem.gemData.id or nil } end
				end
				if #list > 0 then skills[#skills + 1] = { main = gi == build.mainSocketGroup or nil, gems = list } end
			end
			return { skills = skills, player = i, ascendancy = s.ascendancy ~= "None" and s.ascendancy or s.class, level = s.level, main_skill = not lost and s.main_skill and s.main_skill.skill or nil, main_skill_missing = lost,
				weapons = #w > 0 and table.concat(w, " + ") or nil, dps = not lost and ((st.FullDPS or 0) > 0 and st.FullDPS or st.CombinedDPS) or nil, ehp = st.TotalEHP, life = st.Life, energy_shield = st.EnergyShield,
				tree_in_common_pct = nMine > 0 and math.floor(shared / nMine * 100 + 0.5) or nil }
		end)
		out[i] = ok and row or { player = i, error = tostring(row) }
	end
	loadBuildFromXML(curXml, curName); buildName = curName
	return out
end

function M.compare_builds(a)
	needBuild()
	local curXml, curName = build:SaveDB("code"), buildName
	local A = snapshot()
	local ok, B = pcall(function()
		loadBuildFromXML(a.xml, a.name or "other build")
		if not build.spec then error("PoB could not load the other build", 0) end
		Quest.restore()
		buildName = a.name or "other build"
		return snapshot()
	end)
	loadBuildFromXML(curXml, curName); buildName = curName
	if not ok then error(B, 0) end
	-- worth(node, adding): what one node is worth in the current build (gain when added, loss when removed)
	local function nodeList(from, other, worth, ascWorth)
		local notable, asc, small, smallNames, smallIds = {}, {}, 0, {}, {}
		for id, node in pairs(from.nodes) do
			if not other.nodes[id] and not node.isQuestReward then
				if node.ascendancyName then asc[#asc + 1] = { name = node.dn, id = id, ascendancy = node.ascendancyName }
				elseif node.type == "Notable" or node.type == "Keystone" then notable[#notable + 1] = { name = node.dn, id = id, type = node.type }
				else small = small + 1; smallNames[node.dn] = (smallNames[node.dn] or 0) + 1; smallIds[#smallIds + 1] = id end
			end
		end
		for _, n in ipairs(notable) do n.worth_pct = worth(n.id) end
		if ascWorth then for _, n in ipairs(asc) do n.worth_pct = worth(n.id) end end
		table.sort(notable, function(x, y) return math.abs(x.worth_pct or 0) > math.abs(y.worth_pct or 0) end)
		table.sort(asc, function(x, y) return x.name < y.name end)
		table.sort(smallIds)
		local names = {}
		for n, c in pairs(smallNames) do names[#names + 1] = c > 1 and (n .. " x" .. c) or n end
		table.sort(names)
		return { notables_and_keystones = notable, ascendancy = #asc > 0 and asc or nil, other_nodes = small, other_node_names = #names > 0 and names or nil,
			other_node_ids = #smallIds > 0 and smallIds or nil }
	end
	local function lineDiff(p, q)
		local seen, out = {}, {}
		for _, v in ipairs(q) do seen[v] = (seen[v] or 0) + 1 end
		for _, v in ipairs(p) do if (seen[v] or 0) > 0 then seen[v] = seen[v] - 1 else out[#out + 1] = v end end
		return out
	end
	-- What each of the other build's items is worth in the current build (same calculator, same config)
	local metric = (A.stats.FullDPS or 0) > 0 and "FullDPS" or "CombinedDPS"
	local calcFunc = miscCalc()
	local base = calcFunc({}, metric == "FullDPS")
	local items, slots = {}, {}
	for s in pairs(A.items) do slots[s] = true end
	for s in pairs(B.items) do slots[s] = true end
	for s in pairs(slots) do
		local x, y = A.items[s], B.items[s]
		local onlyX, onlyY = lineDiff(x and x.lines or {}, y and y.lines or {}), lineDiff(y and y.lines or {}, x and x.lines or {})
		if not x or not y or x.name ~= y.name or x.base ~= y.base or #onlyX > 0 or #onlyY > 0 then
			local row = { slot = s, current = x and (x.name .. " (" .. tostring(x.base) .. ")") or nil, other = y and (y.name .. " (" .. tostring(y.base) .. ")") or nil,
				only_current = #onlyX > 0 and onlyX or nil, only_other = #onlyY > 0 and onlyY or nil, other_item_text = y and y.raw or nil }
			if y then
				local okW, out = pcall(function() return withEquips({ { item = newItem(y.raw), slot = s } }, function() return calcFunc({}, metric == "FullDPS") end) end)
				if okW and type(out[metric]) == "number" and (base[metric] or 0) ~= 0 then
					row.other_item_worth_pct = num((out[metric] - base[metric]) / math.abs(base[metric]) * 100)
					local d = deltas(base, out)
					row.other_item_changes = d
				end
			end
			items[#items + 1] = row
		end
	end
	table.sort(items, function(x, y) return x.slot < y.slot end)
	local function groupDiff(p, q)
		local count, out = {}, {}
		for _, g in ipairs(q) do count[g.key] = (count[g.key] or 0) + 1 end
		for _, g in ipairs(p) do if (count[g.key] or 0) > 0 then count[g.key] = count[g.key] - 1 else out[#out + 1] = g.text end end
		return out
	end
	-- Same gems on both sides, different levels or qualities
	local gemLevels, seenLevel = {}, {}
	-- Groups paired in order: same gems first, then the same skill (its first gem) with other supports. Two groups
	-- with the same gems (a skill socketed and the same one given by the tree) each get their own match.
	local pairsAB, usedB, usedA = {}, {}, {}
	for pass = 1, 2 do
		for ia, g in ipairs(A.groups) do
			if not usedA[ia] then
				for ib, o in ipairs(B.groups) do
					if not usedB[ib] and (pass == 1 and o.key == g.key or pass == 2 and o.gems[1] and g.gems[1] and o.gems[1].name == g.gems[1].name) then
						usedA[ia], usedB[ib] = true, true
						pairsAB[#pairsAB + 1] = { g, o }
						break
					end
				end
			end
		end
	end
	local groupDiffs = {}
	for _, pr in ipairs(pairsAB) do
		local g, o = pr[1], pr[2]
		-- The same skill with other gems: what the other build adds and drops
		if o.key ~= g.key then
			local inA, inB, d = {}, {}, {}
			for _, x in ipairs(g.gems) do inA[x.name] = true end
			for _, x in ipairs(o.gems) do inB[x.name] = true; if not inA[x.name] then d[#d + 1] = "+" .. x.name end end
			for _, x in ipairs(g.gems) do if not inB[x.name] then d[#d + 1] = "-" .. x.name end end
			groupDiffs[#groupDiffs + 1] = g.gems[1].name .. ": " .. table.concat(d, " ")
		end
		do
			local lv = {}
			for _, gem in ipairs(o.gems) do lv[gem.name] = gem end
			for _, gem in ipairs(g.gems) do
				local og = lv[gem.name]
				if og and (og.level ~= gem.level or og.quality ~= gem.quality) then
					local t = string.format("%s %s/%s vs %s/%s", gem.name, gem.level, gem.quality, og.level, og.quality)
					if not seenLevel[t] then seenLevel[t] = true; gemLevels[#gemLevels + 1] = t end
				end
			end
		end
	end
	local config = {}
	for k, v in pairs(A.config) do if B.config[k] ~= v then config[k] = { current = v, other = B.config[k] } end end
	for k, v in pairs(B.config) do if A.config[k] == nil then config[k] = { other = v } end end
	local stats = {}
	for k, v in pairs(A.stats) do
		local w = B.stats[k]
		if v ~= w then stats[k] = { current = v, other = w, diff = (v and w) and num(w - v) or nil } end
	end
	for k, w in pairs(B.stats) do if A.stats[k] == nil then stats[k] = { other = w } end end
	-- Passives: what each differing notable is worth in the current build, and the other build's whole tree in it
	local spec = build.spec
	local useFull = metric == "FullDPS"
	local b0 = base[metric] or 0
	local function pct(v) return (type(v) == "number" and b0 ~= 0) and num((v - b0) / math.abs(b0) * 100) or nil end
	local function worthAdd(id)
		local n = spec.nodes[id]
		if not n or spec.allocNodes[id] then return nil end
		local ok, out = pcall(calcFunc, { addNodes = { [n] = true } }, useFull)
		return ok and pct(out[metric]) or nil
	end
	local function worthRemove(id)
		local n = spec.nodes[id]
		if not n or not spec.allocNodes[id] then return nil end
		local ok, out = pcall(calcFunc, { removeNodes = { [n] = true, [id] = true } }, useFull)
		return ok and pct(out[metric]) or nil
	end
	-- Ascendancy nodes only swap when both builds have the same ascendancy
	local sameAsc = A.ascendancy == B.ascendancy
	local passives = { only_in_current = nodeList(A, B, worthRemove, sameAsc), only_in_other = nodeList(B, A, worthAdd, sameAsc) }
	do
		local add, rem = {}, {}
		for id in pairs(B.nodes) do local n = spec.nodes[id]; if n and not A.nodes[id] and (sameAsc or not n.ascendancyName) then add[n] = true end end
		for id in pairs(A.nodes) do local n = spec.nodes[id]; if n and not B.nodes[id] and (sameAsc or not n.ascendancyName) then rem[n] = true; rem[id] = true end end
		local ok, out = pcall(calcFunc, { addNodes = add, removeNodes = rem }, useFull)
		if ok then passives.other_tree_worth_pct = pct(out[metric]) end
	end
	local function head(s) return { name = s.name, class = s.class, ascendancy = s.ascendancy, level = s.level, main_skill = s.main_skill } end
	return {
		current = head(A), other = head(B), stats = stats,
		passives = passives,
		items = items, skill_groups = { only_in_current = groupDiff(A.groups, B.groups), only_in_other = groupDiff(B.groups, A.groups),
			gem_levels = #gemLevels > 0 and gemLevels or nil, same_skill_other_gems = #groupDiffs > 0 and groupDiffs or nil },
		config = config,
		note = "In 'stats', diff = other - current: positive when the other build has more. Each build is computed with its own config: differences in 'config' can explain part of the DPS gap. " ..
			"items: line differences between the two items in each slot, the other build's item text (usable in pob_what_if equip) and what it is worth in the current build (other_item_worth_pct, " .. metric .. ", current config). " ..
			"passives: worth_pct is what one notable is worth in the current build (" .. metric .. "): the gain from adding one of the other build's, the loss from removing one of yours; other_tree_worth_pct is the other build's whole tree in the current build (ascendancy included when it is the same); other_node_ids can go to pob_what_if allocate. " ..
			"skill_groups compare gems in any order; gem_levels reads level/quality current vs other, for the gems of the groups paired (same gems, else same skill); same_skill_other_gems: what the other build adds (+) and drops (-) on the same skill. The current build is still loaded.",
	}
end

function M.export()
	needBuild()
	local xml = build:SaveDB("code")
	return { xml = xml }
end

-- JSON entry point used by the host: returns a JSON string, never throws.
function PobMcp_call(name, argsJson)
	local fn = M[name]
	if not fn then return dkjson.encode({ ok = false, error = "unknown bridge function " .. tostring(name) }) end
	local args = (argsJson and argsJson ~= "") and dkjson.decode(argsJson) or {}
	unreadGiven = {}
	local ok, res = xpcall(function() return fn(args) end, debug.traceback)
	if not ok then
		local msg = tostring(res)
		local first = msg:match("^[^\n]*") or msg
		return dkjson.encode({ ok = false, error = first, traceback = msg })
	end
	if #unreadGiven > 0 and type(res) == "table" then
		res.unread_lines = { lines = { unpack(unreadGiven, 1, 12) }, warning = "PoB cannot read these lines of the texts given, so no number here counts them: what carries them can be worth more (or less) than shown. Say it with the result, and check the spelling of a line typed by hand." }
	end
	return dkjson.encode({ ok = true, result = res }, { exception = function() return "null" end })
end
