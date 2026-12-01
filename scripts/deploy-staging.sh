#!/usr/bin/env bash
# Run in AWS CloudShell from the dev checkout, after pulling the intended commit.
set -euo pipefail
export AWS_PAGER=""

cd "$(dirname "${BASH_SOURCE[0]}")/.."
REGION="us-east-2"
EXPECTED_ACCOUNT="836548369971"
CLUSTER="handshake-audit-staging"
API_SERVICE="handshake-audit-staging-api"
WEB_SERVICE="handshake-audit-staging-web"
SITE="https://d1y8pjrvnx2vxm.cloudfront.net"

for command in aws docker git jq curl; do
  command -v "$command" >/dev/null || { echo "Required command missing: $command" >&2; exit 1; }
done
[[ "$(git branch --show-current)" == "dev" ]] || { echo "Check out dev before deploying." >&2; exit 1; }
git diff --quiet && git diff --cached --quiet || { echo "Commit or set aside tracked changes before deploying." >&2; exit 1; }
ACCOUNT="$(aws sts get-caller-identity --query Account --output text)"
[[ "$ACCOUNT" == "$EXPECTED_ACCOUNT" ]] || { echo "Wrong AWS account: $ACCOUNT. Expected Chartwells ($EXPECTED_ACCOUNT)." >&2; exit 1; }
REGISTRY="$ACCOUNT.dkr.ecr.$REGION.amazonaws.com"
TAG="$(git rev-parse --short=7 HEAD)"
DEPLOY_DIR="$(mktemp -d /tmp/handshake-deploy.XXXXXX)"
trap 'rm -rf -- "$DEPLOY_DIR"' EXIT

echo "Preparing Handshake Weekly Audits deployment: $TAG"
for SERVICE in "$API_SERVICE" "$WEB_SERVICE"; do
  aws ecs describe-services --cluster "$CLUSTER" --services "$SERVICE" --region "$REGION" > "$DEPLOY_DIR/$SERVICE-service.json"
  jq -e '.failures | length == 0' "$DEPLOY_DIR/$SERVICE-service.json" >/dev/null
  jq -e '.services | length == 1' "$DEPLOY_DIR/$SERVICE-service.json" >/dev/null
  jq -e '.services[0] | .status == "ACTIVE" and .desiredCount > 0' "$DEPLOY_DIR/$SERVICE-service.json" >/dev/null
  TASK="$(jq -r '.services[0].taskDefinition' "$DEPLOY_DIR/$SERVICE-service.json")"
  aws ecs describe-task-definition --task-definition "$TASK" --region "$REGION" \
    --query taskDefinition > "$DEPLOY_DIR/$SERVICE-task.json"
  jq -e '(.runtimePlatform.cpuArchitecture // "X86_64") == "X86_64"' "$DEPLOY_DIR/$SERVICE-task.json" >/dev/null || {
    echo "Unexpected CPU architecture for $SERVICE; no services have been changed." >&2; exit 1;
  }
done

aws ecr get-login-password --region "$REGION" | docker login --username AWS --password-stdin "$REGISTRY"
build_and_push() {
  local repository="$1" context="$2" existing
  if existing="$(aws ecr describe-images --repository-name "$repository" --image-ids "imageTag=$TAG" --region "$REGION" 2>&1)"; then
    echo "Image already uploaded: $repository:$TAG"
    return
  fi
  if [[ "$existing" != *ImageNotFoundException* ]]; then
    printf '%s\n' "$existing" >&2
    return 1
  fi
  docker build --platform linux/amd64 -t "$REGISTRY/$repository:$TAG" "$context"
  docker push "$REGISTRY/$repository:$TAG"
}
build_and_push "$API_SERVICE" apps/api
build_and_push "$WEB_SERVICE" apps/web
echo "Both images uploaded: $TAG"

register_task() {
  local service="$1" container
  container="$(jq -er --arg repository "/$service" '
    [.containerDefinitions[] | select((.image | contains($repository + ":")) or (.image | contains($repository + "@"))) | .name]
    | if length == 1 then .[0] else error("Expected exactly one matching application container") end
  ' "$DEPLOY_DIR/$service-task.json")" || return 1
  jq --arg container "$container" --arg image "$REGISTRY/$service:$TAG" '
    del(.taskDefinitionArn, .revision, .status, .requiresAttributes, .compatibilities, .registeredAt, .registeredBy, .deregisteredAt)
    | (.containerDefinitions[] | select(.name == $container) | .image) = $image
  ' "$DEPLOY_DIR/$service-task.json" > "$DEPLOY_DIR/$service-register.json" || return 1
  aws ecs register-task-definition --cli-input-json "file://$DEPLOY_DIR/$service-register.json" \
    --region "$REGION" --query taskDefinition.taskDefinitionArn --output text
}
API_TASK="$(register_task "$API_SERVICE")"
WEB_TASK="$(register_task "$WEB_SERVICE")"
API_CONTAINER="$(jq -er --arg image "$REGISTRY/$API_SERVICE:$TAG" '.containerDefinitions[] | select(.image == $image) | .name' "$DEPLOY_DIR/$API_SERVICE-register.json")"

# Run with the API's existing network settings, credentials, and execution role.
jq --arg cluster "$CLUSTER" --arg task "$API_TASK" --arg container "$API_CONTAINER" '
  {cluster: $cluster, taskDefinition: $task, launchType: "FARGATE", count: 1,
   platformVersion: (.services[0].platformVersion // "LATEST"),
   networkConfiguration: .services[0].networkConfiguration,
   overrides: {containerOverrides: [{name: $container, command: ["/app/scripts/migrate.sh"]}]}}
' "$DEPLOY_DIR/$API_SERVICE-service.json" > "$DEPLOY_DIR/migration-run.json"
aws ecs run-task --cli-input-json "file://$DEPLOY_DIR/migration-run.json" --region "$REGION" > "$DEPLOY_DIR/migration-start.json"
jq -e '.failures | length == 0' "$DEPLOY_DIR/migration-start.json" >/dev/null || {
  jq '.failures' "$DEPLOY_DIR/migration-start.json"; exit 1;
}
MIGRATION_TASK="$(jq -er '.tasks[0].taskArn' "$DEPLOY_DIR/migration-start.json")"
echo "Waiting for database migrations (including 019_audit_section_scores.sql)..."
aws ecs wait tasks-stopped --cluster "$CLUSTER" --tasks "$MIGRATION_TASK" --region "$REGION"
aws ecs describe-tasks --cluster "$CLUSTER" --tasks "$MIGRATION_TASK" --region "$REGION" > "$DEPLOY_DIR/migration-result.json"
if ! jq -e --arg name "$API_CONTAINER" '.tasks[0].containers[] | select(.name == $name) | .exitCode == 0' "$DEPLOY_DIR/migration-result.json" >/dev/null; then
  jq '.tasks[] | {stoppedReason, containers: [.containers[] | {name, exitCode, reason}]}' "$DEPLOY_DIR/migration-result.json"
  echo "Migration failed. Neither service has been updated. Check the migration task's CloudWatch logs." >&2
  exit 1
fi

deploy_service() {
  local service="$1" task="$2" actual
  aws ecs update-service --cluster "$CLUSTER" --service "$service" --task-definition "$task" --region "$REGION" >/dev/null
  echo "Waiting for $service to become stable..."
  if ! aws ecs wait services-stable --cluster "$CLUSTER" --services "$service" --region "$REGION"; then
    aws ecs describe-services --cluster "$CLUSTER" --services "$service" --region "$REGION" \
      --query 'services[0].{Task:taskDefinition,Deployments:deployments,RecentEvents:events[0:5]}'
    return 1
  fi
  actual="$(aws ecs describe-services --cluster "$CLUSTER" --services "$service" --region "$REGION" --query 'services[0].taskDefinition' --output text)"
  [[ "$actual" == "$task" ]] || { echo "$service rolled back instead of deploying the requested version." >&2; return 1; }
}
# Keep the website on the previous version until the compatible API is healthy.
deploy_service "$API_SERVICE" "$API_TASK"
deploy_service "$WEB_SERVICE" "$WEB_TASK"
curl --fail --silent --show-error --retry 5 --retry-delay 3 "$SITE/api/health" | jq -e '.status == "ok"' >/dev/null
echo "Deployment completed successfully: $TAG"
echo "Website: $SITE"
