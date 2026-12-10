#!/usr/bin/env bash
# Canary release for a Lambda function behind a "live" alias, with automatic rollback.
#
#   1. Upload the new zip and publish it as a new, immutable version.
#   2. Send CANARY_PERCENT of live traffic to the new version (weighted alias).
#   3. Generate smoke traffic for CANARY_SECONDS and watch:
#        - smoke test responses (must be HTTP 200)
#        - Errors metric for the new version only (ExecutedVersion dimension): crashes/timeouts
#        - the API's 5xx errors alarm
#      Smoke tests matter most: app exceptions become HTTP 500s, which Lambda's
#      Errors metric does not count.
#   4. Healthy  -> promote: alias points 100% to the new version.
#      Unhealthy -> roll back: remove the weight, alias stays on the old version.
#
# Usage: scripts/deploy.sh <function_name> <zip_path> <api_url> <errors_alarm_name>
# Env:   CANARY_PERCENT (default 10), CANARY_SECONDS (default 60), SMOKE_PATH (default /health)
set -euo pipefail

FUNCTION="$1"
ZIP="$2"
API_URL="$3"
ALARM="$4"
ALIAS="live"
CANARY_PERCENT="${CANARY_PERCENT:-10}"
CANARY_SECONDS="${CANARY_SECONDS:-60}"
SMOKE_PATH="${SMOKE_PATH:-/health}"

log() { echo "[deploy] $*"; }

OLD_VERSION=$(aws lambda get-alias --function-name "$FUNCTION" --name "$ALIAS" --query FunctionVersion --output text)
log "Live alias currently on version $OLD_VERSION"

log "Uploading code and publishing a new version"
aws lambda update-function-code --function-name "$FUNCTION" --zip-file "fileb://$ZIP" >/dev/null
aws lambda wait function-updated-v2 --function-name "$FUNCTION"
NEW_VERSION=$(aws lambda publish-version --function-name "$FUNCTION" --query Version --output text)
log "Published version $NEW_VERSION"

if [[ "$NEW_VERSION" == "$OLD_VERSION" ]]; then
  log "Code and config unchanged; nothing to release."
  exit 0
fi

rollback() {
  log "ROLLBACK: $1"
  aws lambda update-alias --function-name "$FUNCTION" --name "$ALIAS" \
    --function-version "$OLD_VERSION" --routing-config '{"AdditionalVersionWeights":{}}' >/dev/null
  log "Alias $ALIAS back on version $OLD_VERSION. Release $NEW_VERSION was NOT promoted."
  exit 1
}

# Baseline: the CURRENT version must answer before we test a new one. Otherwise a
# brand-new API that is still propagating (first prod deploy) looks like a bad release.
log "Baseline check: waiting for $SMOKE_PATH to return 200 on version $OLD_VERSION"
for attempt in $(seq 1 30); do
  CODE=$(curl -s -o /dev/null -w '%{http_code}' "$API_URL$SMOKE_PATH" || echo 000)
  [[ "$CODE" == "200" ]] && break
  sleep 2
done
[[ "$CODE" == "200" ]] || { log "Baseline never became healthy (last HTTP $CODE). Not a canary problem; aborting."; exit 1; }

WEIGHT=$(python3 -c "print($CANARY_PERCENT / 100)")
log "Canary: sending ${CANARY_PERCENT}% of traffic to version $NEW_VERSION for ${CANARY_SECONDS}s"
aws lambda update-alias --function-name "$FUNCTION" --name "$ALIAS" \
  --function-version "$OLD_VERSION" \
  --routing-config "{\"AdditionalVersionWeights\":{\"$NEW_VERSION\":$WEIGHT}}" >/dev/null

START=$(date -u +%Y-%m-%dT%H:%M:%SZ)
END_AT=$(( $(date +%s) + CANARY_SECONDS ))
FAILED_SMOKE=0
REQUESTS=0
while (( $(date +%s) < END_AT )); do
  CODE=$(curl -s -o /dev/null -w '%{http_code}' "$API_URL$SMOKE_PATH" || echo 000)
  REQUESTS=$((REQUESTS + 1))
  if [[ "$CODE" != "200" ]]; then
    FAILED_SMOKE=$((FAILED_SMOKE + 1))
    log "smoke request $REQUESTS failed: HTTP $CODE"
  fi
  sleep 1
done
log "Smoke traffic: $REQUESTS requests, $FAILED_SMOKE failed"

# Lambda metrics take ~1 minute to land; wait briefly so we don't miss errors.
sleep 30
END=$(date -u +%Y-%m-%dT%H:%M:%SZ)
NEW_ERRORS=$(aws cloudwatch get-metric-statistics --namespace AWS/Lambda --metric-name Errors \
  --dimensions Name=FunctionName,Value="$FUNCTION" Name=Resource,Value="$FUNCTION:$ALIAS" \
               Name=ExecutedVersion,Value="$NEW_VERSION" \
  --start-time "$START" --end-time "$END" --period 60 --statistics Sum \
  --query 'sum(Datapoints[].Sum)' --output text)
[[ "$NEW_ERRORS" == "None" ]] && NEW_ERRORS=0
ALARM_STATE=$(aws cloudwatch describe-alarms --alarm-names "$ALARM" --query 'MetricAlarms[0].StateValue' --output text)
log "New version errors: $NEW_ERRORS | alarm $ALARM: $ALARM_STATE"

(( FAILED_SMOKE == 0 )) || rollback "$FAILED_SMOKE smoke requests failed"
python3 -c "import sys; sys.exit(0 if float('$NEW_ERRORS') == 0 else 1)" || rollback "new version raised $NEW_ERRORS errors"
[[ "$ALARM_STATE" != "ALARM" ]] || rollback "errors alarm is in ALARM"

log "Canary healthy. Promoting version $NEW_VERSION to 100%."
aws lambda update-alias --function-name "$FUNCTION" --name "$ALIAS" \
  --function-version "$NEW_VERSION" --routing-config '{"AdditionalVersionWeights":{}}' >/dev/null
log "Done: $ALIAS -> version $NEW_VERSION"
