export function summarizeAuditScores(scores: Array<number | null | undefined>) {
  const entered = scores.filter((score): score is number => typeof score === "number" && Number.isFinite(score)
    && score >= 0 && score <= 1 && Number.isInteger(score * 10));
  // Sum integer tenths to avoid floating-point artifacts such as 0.1 + 0.2.
  const tenths = entered.reduce((sum, score) => sum + Math.round(score * 10), 0);
  return {
    scoredCount: entered.length,
    percentage: entered.length ? Math.round(tenths * 1000 / entered.length) / 100 : null
  };
}
