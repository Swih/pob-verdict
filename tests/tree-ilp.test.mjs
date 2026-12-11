// The exact tree model without PoB: connection, points and refunds, and solver output that is not a solution.
import { test } from "node:test";
import assert from "node:assert/strict";
import { checkSolution, solveModel } from "../src/tree-ilp.mjs";

// A start (1), a chain 1-2-3, a branch 1-4, and 5 that stands alone (a jewel lets it be taken without a path)
const node = (id, o) => ({ id, s: 0, a: 0, f: 0, r: 0, ws: 0, c: 1, v: 0, d: [0], l: [], ...o });
const model = (extra = {}) => ({
  nodes: [
    node(1, { s: 1, a: 1, f: 1, r: 2, l: [2, 4] }),
    node(2, { l: [1, 3], v: 0.01 }),
    node(3, { l: [2], v: 0.5, d: [5] }),
    node(4, { s: 1, a: 1, l: [1], v: 0.02 }),
    node(5, { r: 1, v: 0.03 }),
  ],
  stats: ["ColdResistTotal"], floors: [0], base_stats: [0], extra_points: 0, remove_points: 0, ...extra,
});

test("a node needs a path to the start, unless it stands alone", () => {
  const m = model({ extra_points: 2 });
  assert.equal(checkSolution(m, new Set([4, 3])), "1 nodes not connected");
  assert.equal(checkSolution(m, new Set([4, 2, 3])), null);
  assert.equal(checkSolution(m, new Set([4, 5])), null);
});

test("points and refunds are counted against the plan's limits", () => {
  assert.match(checkSolution(model(), new Set([4, 2])), /uses 1 points, 0 allowed/);
  assert.match(checkSolution(model({ extra_points: 2 }), new Set([])), /refunds 1 nodes, 0 allowed/);
});

test("the solver takes the best connected plan and keeps the floors", async () => {
  // Two points: the chain to 3 is worth more than the lone node
  let r = await solveModel(model({ extra_points: 2 }));
  assert.equal(r.status, "Optimal");
  assert.deepEqual(r.add.sort(), [2, 3]);
  // One point: 3 is out of reach, the lone node is worth more than 2
  r = await solveModel(model({ extra_points: 1 }));
  assert.deepEqual(r.add, [5]);
  // A floor only 3 can meet, with one point: no plan
  r = await solveModel({ ...model({ extra_points: 1 }), floors: [5] });
  assert.equal(r.add, undefined);
  assert.match(r.status, /Infeasible/i);
});
