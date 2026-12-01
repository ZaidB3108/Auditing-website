// Missing scores remain optional for older clients and unscored audits.
export const isValidAuditScore = (score: unknown): score is number | null | undefined =>
  score === null || score === undefined || (
    typeof score === "number" && Number.isFinite(score)
    && score >= 0 && score <= 1 && Number.isInteger(score * 10)
  );
