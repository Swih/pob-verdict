// Exact passive tree optimizer. PoB measures what every node within reach is worth alone (tree_model); HiGHS then
// finds the best tree for those values: connected to the class start (a flow from the start reaches every node
// taken), within the points, keeping the floors (defences, capped resistances, Spirit, attributes). Node values
// interact in the game (increased modifiers add, more multiply), so each tree is checked in PoB, the values are
// measured again around it, and the search repeats. The greedy search runs too: the better checked tree wins.
import highsLoader from "highs";

let highsPromise;
const solver = () => (highsPromise ??= highsLoader());

const num = (x) => {
  if (!Number.isFinite(x) || Math.abs(x) < 1e-12) return "0";
  const s = x.toFixed(12).replace(/0+$/, "").replace(/\.$/, "");
  return s === "-0" ? "0" : s;
};
// "+ 1.5 x12 - 2 x7" from [[coef, name]], skipping zero terms
const sum = (terms) => {
  let out = "";
  for (const [c, v] of terms) {
    if (!c) continue;
    out += (c < 0 ? " - " : " + ") + num(Math.abs(c)) + " " + v;
  }
  return out || " 0 dummy";
};

// Dead ends that give nothing (no value, no help to a floor) can never be worth their points: drop them, again and
// again, so the solver sees only the nodes that matter and the paths to them.
export function prune(model) {
  const nodes = new Map(model.nodes.map((n) => [n.id, n]));
  const degree = (n) => n.l.reduce((k, id) => k + (nodes.has(id) ? 1 : 0), 0);
  for (let changed = true; changed;) {
    changed = false;
    for (const n of [...nodes.values()]) {
      if (n.f || n.s || n.a || n.r) continue;
      const useful = (n.v ?? 0) > 1e-12 || (n.d ?? []).some((d) => d > 0);
      if (!useful && degree(n) <= 1) { nodes.delete(n.id); changed = true; }
    }
  }
  return { ...model, nodes: [...nodes.values()].map((n) => ({ ...n, l: n.l.filter((id) => nodes.has(id)) })) };
}

// The model as CPLEX LP text. x<id> = the node is in the final tree.
export function buildLp(model, { floorMargin = {} } = {}) {
  const byId = new Map(model.nodes.map((n) => [n.id, n]));
  const isVar = (n) => !n.f;
  const x = (n) => "x" + n.id;
  // No more nodes than the tree has plus the new points: the tightest bound on the flow through one node
  const big = model.nodes.filter((n) => n.s || n.f).length + model.extra_points + 1;
  const rows = [];
  const flows = [];
  const inArcs = new Map(), outArcs = new Map();
  const arc = (from, to, name) => {
    flows.push(name);
    if (!inArcs.has(to)) inArcs.set(to, []);
    inArcs.get(to).push(name);
    if (from !== null) {
      if (!outArcs.has(from)) outArcs.set(from, []);
      outArcs.get(from).push(name);
    }
  };
  for (const n of model.nodes) {
    // A weapon set passive leads only to other weapon set passives: nothing else may hang on it
    for (const id of n.l) {
      const m = byId.get(id);
      if (m && !(n.ws && !m.ws) && !(n.ws && m.ws && n.ws !== m.ws)) arc(n.id, m.id, `f${n.id}_${m.id}`);
    }
    if (n.r) arc(null, n.id, `r${n.id}`);
  }
  // Flow: every node taken keeps one unit; flow only passes through nodes taken
  for (const n of model.nodes) {
    const ins = inArcs.get(n.id) ?? [], outs = outArcs.get(n.id) ?? [];
    const terms = [...ins.map((f) => [1, f]), ...outs.map((f) => [-1, f])];
    if (isVar(n)) rows.push(`flow${n.id}:${sum([...terms, [-1, x(n)]])} = 0`);
    else rows.push(`flow${n.id}:${sum(terms)} = 1`);
    if (isVar(n)) {
      for (const f of ins) rows.push(`ci_${f}: ${f} - ${big} ${x(n)} <= 0`);
      for (const f of outs) rows.push(`co_${f}: ${f} - ${big} ${x(n)} <= 0`);
      // A node taken needs a neighbour taken (or a fixed one): redundant with the flow, but it helps the solver
      if (!n.r) {
        const from = n.l.map((id) => byId.get(id)).filter((m) => m && !(m.ws && !n.ws));
        if (!from.some((m) => m.f)) rows.push(`nb${n.id}: ${x(n)}${from.length ? sum(from.map((m) => [-1, x(m)])) : ""} <= 0`);
      }
    }
  }
  const vars = model.nodes.filter(isVar);
  // Points: nodes added minus nodes freed, within extra_points
  const startVars = vars.filter((n) => n.s && n.c);
  rows.push(`points:${sum(vars.filter((n) => n.c).map((n) => [1, x(n)]))} <= ${model.extra_points + startVars.length}`);
  // Refunds: at most remove_points nodes of the player's tree
  if (model.remove_points != null) rows.push(`refund:${sum(vars.filter((n) => n.s).map((n) => [1, x(n)]))} >= ${vars.filter((n) => n.s).length - model.remove_points}`);
  // Floors, linear around the tree the values were measured on
  model.stats.forEach((st, k) => {
    let rhs = model.floors[k] - model.base_stats[k] + (floorMargin[st] ?? 0);
    const terms = [];
    for (const n of vars) {
      const d = n.d[k] ?? 0;
      if (!d) continue;
      terms.push([d, x(n)]);
      if (n.a) rhs += d; // d (x - 1) for a node of the measured tree
    }
    if (terms.length) rows.push(`floor_${k}:${sum(terms)} >= ${num(rhs)}`);
    else if (rhs > 1e-9) rows.push(`floor_${k}: 0 dummy >= ${num(rhs)}`); // cannot be met: infeasible, said by the solver
  });
  // Objective: values relative to the objective; a tiny cost per change keeps the plan from moving nodes for nothing
  const eps = 1e-7;
  const obj = vars.map((n) => [(n.v ?? 0) + (n.s ? eps : -eps), x(n)]);
  return [
    "Maximize",
    ` obj:${sum(obj)}`,
    "Subject To",
    ...rows.map((r) => " " + r),
    "Bounds",
    " dummy = 0",
    // The class start feeds the whole tree; a node that stands alone feeds only itself
    ...flows.map((f) => ` 0 <= ${f} <= ${f[0] === "r" && byId.get(+f.slice(1)).r !== 2 ? 1 : big}`),
    "Binary",
    ...vars.map((n) => " " + x(n)),
    "End",
  ].join("\n");
}

// Checks a solution against the model's rules: HiGHS stopped by its time limit before finding a solution returns
// values that are not one. Points, refunds and connection as PoB counts them (a node that stands alone feeds nothing).
export function checkSolution(model, taken) {
  const byId = new Map(model.nodes.map((n) => [n.id, n]));
  const vars = model.nodes.filter((n) => !n.f);
  const cost = vars.filter((n) => n.c && taken.has(n.id)).length - vars.filter((n) => n.c && n.s).length;
  if (cost > model.extra_points) return `uses ${cost} points, ${model.extra_points} allowed`;
  const freed = vars.filter((n) => n.s && !taken.has(n.id)).length;
  if (model.remove_points != null && freed > model.remove_points) return `refunds ${freed} nodes, ${model.remove_points} allowed`;
  const inTree = (n) => n && (n.f || taken.has(n.id));
  const seen = new Set(), queue = model.nodes.filter((n) => n.r === 2 && inTree(n));
  for (const n of queue) seen.add(n.id);
  while (queue.length) {
    const n = queue.pop();
    for (const id of n.l) {
      const m = byId.get(id);
      if (!inTree(m) || seen.has(id) || (n.ws && !m.ws) || (n.ws && m.ws && n.ws !== m.ws)) continue;
      seen.add(id); queue.push(m);
    }
  }
  const loose = model.nodes.filter((n) => inTree(n) && !seen.has(n.id) && !n.r);
  return loose.length ? `${loose.length} nodes not connected` : null;
}

export async function solveModel(full, opts = {}) {
  const highs = await solver();
  const model = prune(full);
  const lp = buildLp(model, opts);
  if (process.env.POB_MCP_DEBUG_LP) (await import("node:fs")).writeFileSync(process.env.POB_MCP_DEBUG_LP, lp);
  const sol = highs.solve(lp, { time_limit: opts.timeLimit ?? 20, mip_rel_gap: 1e-6, output_flag: false });
  if (sol.Status !== "Optimal" && sol.Status !== "Time limit reached") return { status: sol.Status };
  const add = [], remove = [], taken = new Set();
  for (const n of model.nodes) {
    if (n.f) continue;
    if ((sol.Columns?.["x" + n.id]?.Primal ?? 0) > 0.5) taken.add(n.id);
    if (taken.has(n.id) && !n.s) add.push(n.id);
    if (!taken.has(n.id) && n.s) remove.push(n.id);
  }
  const invalid = checkSolution(model, taken);
  if (invalid) return { status: sol.Status === "Optimal" ? `Optimal but ${invalid}` : `${sol.Status}, no solution found (${invalid})`, nodes: model.nodes.length };
  return { status: sol.Status, add, remove, objective: sol.ObjectiveValue, nodes: model.nodes.length };
}

const key = (sel) => [...sel.add].sort((a, b) => a - b).join(",") + "|" + [...sel.remove].sort((a, b) => a - b).join(",");

// Runs the search: greedy baseline, then model, solve, check in PoB, measure again around the best tree checked.
export async function exactTree(engine, a, { timeoutMs = 120_000 } = {}) {
  const t0 = Date.now();
  const budgetS = a.time_budget_s ?? 90;
  const left = () => budgetS - (Date.now() - t0) / 1000;
  const { method, ...base } = a;
  const greedy = await engine.call("optimize_tree", { ...base, time_budget_s: Math.max(10, Math.min(60, budgetS / 3)) }, { timeoutMs });
  const better = (r, than) => r && r.no_new_violations !== false && (!than || (r.after ?? -Infinity) > (than.after ?? -Infinity) + 1e-9 * Math.max(1, Math.abs(than.after ?? 0)));
  let best = greedy.no_new_violations === false ? null : greedy, bestFrom = best ? "greedy" : null;
  const tried = new Set();
  const margins = {};
  // The tree the values are measured around next: the best one checked so far (greedy's first, once a round lost to it)
  const ids = (list) => (list ?? []).map((n) => n.id).filter((id) => id != null);
  let bestSel = best && (greedy.add?.length || greedy.remove?.length) ? { add: ids(greedy.add), remove: ids(greedy.remove) } : null;
  if (bestSel) tried.add(key(bestSel));
  let around, rounds = 0, lastStatus, modelInfo, exactBest, lastViolations;
  while (left() > 5 && rounds < 6) {
    rounds++;
    const model = await engine.call("tree_model", { ...base, around, time_budget_s: Math.max(5, left() - 5) }, { timeoutMs });
    if (process.env.POB_MCP_DEBUG_LP) (await import("node:fs")).writeFileSync(process.env.POB_MCP_DEBUG_LP + `.model${rounds}.json`, JSON.stringify(model));
    const ts = Date.now();
    const sol = await solveModel(model, { floorMargin: margins, timeLimit: Math.max(2, Math.min(20, left() - 3)) });
    modelInfo ??= { nodes: model.nodes.length, after_pruning: sol.nodes, reach: model.reach, measure_s: model.seconds, solve_s: (Date.now() - ts) / 1000, unmeasured: model.unmeasured };
    lastStatus = sol.status;
    if (!sol.add) break;
    const k = key(sol);
    if (tried.has(k)) break; // the values around this tree lead back to it: done
    tried.add(k);
    let r;
    try {
      r = await engine.call("optimize_tree", { ...base, selection: { add: sol.add, remove: sol.remove } }, { timeoutMs });
    } catch (e) {
      lastViolations = [String(e.message ?? e).slice(0, 300)];
      break;
    }
    if (process.env.POB_MCP_DEBUG_LP) (await import("node:fs")).writeFileSync(process.env.POB_MCP_DEBUG_LP + `.sel${rounds}.json`, JSON.stringify({ sol, after: r.after, violations: r.violations, add: r.add, remove: r.remove }));
    if (r.no_new_violations === false) {
      lastViolations = (r.violations ?? []).filter((v) => !v.already).map((v) => v.text);
      // A floor the linear values missed: ask for the shortfall more next time, around the same tree
      for (const v of r.violations ?? []) {
        if (v.already) continue;
        const st = /Resist$/.test(v.stat) ? v.stat + "Total" : v.stat;
        const short = (v.required ?? 0) - (v.value ?? 0);
        margins[st] = (margins[st] ?? 0) + Math.max(Math.abs(short), 1e-3 * Math.max(1, Math.abs(v.required ?? 0)));
      }
      continue;
    }
    if (better(r, exactBest)) exactBest = r;
    if (better(r, best)) { best = r; bestFrom = "exact"; bestSel = { add: sol.add, remove: sol.remove }; }
    around = bestSel ?? { add: sol.add, remove: sol.remove };
  }
  const result = best ?? greedy;
  return {
    ...result,
    method: "exact",
    chosen: bestFrom ?? "greedy",
    compared: { greedy_after: greedy.after, greedy_gain_pct: greedy.gain_pct, exact_after: exactBest?.after, exact_gain_pct: exactBest?.gain_pct, exact_rounds: rounds, solver_status: lastStatus, exact_broke: exactBest ? undefined : lastViolations, model: modelInfo, seconds: (Date.now() - t0) / 1000 },
    note: (bestFrom === "exact"
      ? "Exact search: HiGHS found the best tree for the node values PoB measured (connected, within the points and floors), then PoB checked it and the search repeated around it. "
      : "Exact search: the greedy tree stayed best once checked in PoB (node values interact, so the linear optimum can lose to it). ") +
      "The greedy result is in 'compared'. " + (result.note ?? ""),
  };
}
