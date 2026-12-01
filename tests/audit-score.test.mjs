import test from "node:test";
import assert from "node:assert/strict";
import { isValidAuditScore } from "../apps/api/src/audit-score.ts";
import { summarizeAuditScores } from "../apps/web/src/audit-score.ts";

test("scores accept blanks and all eleven tenths from zero to one", () => {
  for (const score of [undefined, null, ...Array.from({ length: 11 }, (_, i) => i / 10)]) {
    assert.equal(isValidAuditScore(score), true, `Score ${score} should be accepted`);
  }
});

test("scores reject out-of-range, fractional-step, and nonnumeric values", () => {
  for (const score of [-0.1, 1.1, 0.25, 0.01, NaN, Infinity, -Infinity, "0.8", "", false, {}, []]) {
    assert.equal(isValidAuditScore(score), false, `Score ${String(score)} should be rejected`);
  }
});

test("percentage excludes blank items but includes an explicitly entered zero", () => {
  assert.deepEqual(summarizeAuditScores([0.8, 0.6, null, undefined]), { percentage: 70, scoredCount: 2 });
  assert.deepEqual(summarizeAuditScores([1, 0, null]), { percentage: 50, scoredCount: 2 });
});

test("unscored historical audits and an all-zero audit remain distinguishable", () => {
  assert.deepEqual(summarizeAuditScores([null, null, undefined]), { percentage: null, scoredCount: 0 });
  assert.deepEqual(summarizeAuditScores([]), { percentage: null, scoredCount: 0 });
  assert.deepEqual(summarizeAuditScores([0, 0]), { percentage: 0, scoredCount: 2 });
});

test("percentage uses equal weighting, rounds to two decimals, and avoids decimal artifacts", () => {
  assert.deepEqual(summarizeAuditScores([0.1, 0.2]), { percentage: 15, scoredCount: 2 });
  assert.deepEqual(summarizeAuditScores([1, 1, 0]), { percentage: 66.67, scoredCount: 3 });
  assert.deepEqual(summarizeAuditScores(Array(8).fill(1)), { percentage: 100, scoredCount: 8 });
  assert.deepEqual(summarizeAuditScores(Array.from({ length: 8 }, (_, i) => i / 10)), { percentage: 35, scoredCount: 8 });
});

test("temporarily invalid form entries do not inflate the displayed percentage", () => {
  assert.deepEqual(summarizeAuditScores([1.1, -0.1, 0.25, NaN, 0.8]), { percentage: 80, scoredCount: 1 });
});
