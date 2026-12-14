#!/usr/bin/env bash
# Reproducer: the runner does not record or emit the identity that started a workflow instance.
#
# Usage: ./reproduce.sh [up|s1|s2|s3|down|all]
#   up    start the runner (API key auth, image defaults otherwise) with ./workflows and ./config mounted
#   s1    authenticated start -> workflow.started event has no identity field
#   s2    v1-style workaround {workflowdata, initiatorEntity} -> rejected by a strict input schema
#   s3    same workaround on a schema-less workflow -> accepted, but the user is not in the started event
#   down  remove the container
#   all   up, s1, s2, s3
set -euo pipefail

cd "$(dirname "$0")"

IMAGE="${IMAGE:-quay.io/quarkiverse/quarkus-flow-runner:1.4.0-minimal}"
NAME="${NAME:-flow-initiator-repro}"
PORT="${PORT:-18081}"
KEY="invoker-secret"

step() { printf '\n\033[1;36m== %s\033[0m\n' "$*"; }

up() {
  step "Starting $IMAGE as $NAME on :$PORT (API key auth)"
  docker rm -f "$NAME" >/dev/null 2>&1 || true
  docker run -d --name "$NAME" -p "$PORT:8080" \
    -v "$PWD/workflows:/deployments/workflows:ro" \
    -v "$PWD/config:/deployments/config:ro" \
    "$IMAGE" >/dev/null
  for _ in $(seq 1 60); do
    curl -sf -o /dev/null "http://localhost:$PORT/q/health/ready" && { echo "ready"; return; }
    sleep 1
  done
  docker logs "$NAME" | tail -30; exit 1
}

exec_flow() {
  local name="$1" body="$2"
  printf -- '-> POST /q/flow/exec/repro/%s/1.0.0  (Authorization: Bearer <invoker key>)  %s\n' "$name" "$body"
  curl -s -w '\n   HTTP %{http_code}\n' -X POST "http://localhost:$PORT/q/flow/exec/repro/$name/1.0.0?wait=true" \
    -H "Authorization: Bearer $KEY" -H 'Content-Type: application/json' -d "$body"
}

started_event() {
  local name="$1"
  echo "workflow.started event for $name:"
  sleep 1
  docker logs "$NAME" 2>&1 | grep '"eventType":"io.serverlessworkflow.workflow.started.v1"' \
    | grep "\"workflowName\":\"$name\"" | tail -1
}

s1() {
  step "S1: authenticated start (principal is api-key:invoker); is the identity recorded?"
  exec_flow order-strict '{"orderId":"o-1"}'
  started_event order-strict
}

s2() {
  step "S2: v1-style workaround on a workflow with a strict input schema"
  exec_flow order-strict '{"workflowdata":{"orderId":"o-2"},"initiatorEntity":"alice"}'
}

s3() {
  step "S3: v1-style workaround on a schema-less workflow; is the user visible in the started event?"
  exec_flow order-open '{"workflowdata":{"orderId":"o-3"},"initiatorEntity":"alice"}'
  started_event order-open
}

down() {
  step "Removing $NAME"
  docker rm -f "$NAME" >/dev/null 2>&1 || true
}

case "${1:-all}" in
  up) up ;; s1) s1 ;; s2) s2 ;; s3) s3 ;; down) down ;;
  all) up; s1; s2; s3 ;;
  *) echo "unknown command: $1"; exit 1 ;;
esac
