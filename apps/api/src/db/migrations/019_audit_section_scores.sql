-- NULL distinguishes an unscored item (including historical audits) from zero.
-- Use unconstrained NUMERIC so invalid precision is rejected, never rounded.
ALTER TABLE audit_responses ADD COLUMN score NUMERIC;
ALTER TABLE audit_responses ADD CONSTRAINT audit_responses_score_check
  CHECK (score IS NULL OR (score >= 0 AND score <= 1 AND score * 10 = trunc(score * 10)));
