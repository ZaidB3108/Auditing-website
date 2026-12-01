# Existing Chartwells staging deployment

This is the existing ECS web/API deployment behind the ALB and CloudFront, rather than the S3-based recommendation in `aws-deployment.md`.

In Chartwells AWS CloudShell, run:

```bash
cd ~/Auditing-website
git pull --ff-only origin dev
bash scripts/deploy-staging.sh
```

The script verifies AWS account `836548369971`, targets `us-east-2`, builds both images tagged with the current Git commit, and uploads them to the existing ECR repositories. Existing immutable tags are reused. It preserves task roles, secrets, environment variables (including CORS), and networking.

Database migrations run in a one-off Fargate task before either service is updated. The API is deployed and verified before the web service. The script checks for service rollback and checks `/api/health` through CloudFront. It does not change CloudFront settings.

The scoring release requires migration `019_audit_section_scores.sql`. Historical scores remain NULL. Checklist scores accept 0–1 in steps of 0.1; the percentage averages only entered scores. Checklist Test Item(s) is comment-only and excluded from scoring.

After deployment, refresh the website and check an auditor's form, submit scores, then open the audit as Chuck or Chartwells Admin. Local sample pages such as `score-preview.html` are not part of the release.

If a migration fails, inspect that task's CloudWatch logs before retrying. The script leaves both services unchanged on migration failure. It does not automatically reverse migrations or roll back the API if a later web deployment fails.
