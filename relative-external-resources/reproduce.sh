#!/usr/bin/env bash
# Reproducer: relative external resources (input.schema) with the Flow Runner on Kubernetes.
#
# Usage: ./reproduce.sh [up|s1|s2|s3|layout|down|all]
#   up      create namespace, load image into kind, apply ConfigMap + runner, wait ready
#   s1      relative endpoint  -> registration failure in the logs
#   s2      absolute endpoint  -> registers and validates (control)
#   s3      update order-input.json in the ConfigMap, wait for kubelet sync, re-check validation
#   layout  show how kubelet lays out ConfigMap files inside the pod (symlinks)
#   down    delete the namespace
#   all     up, layout, s1, s2, s3
set -euo pipefail

cd "$(dirname "$0")"

NS="${NS:-flow-spike}"
# Defaults to the cluster of the current kind-* kubectl context.
CURRENT_CTX="$(kubectl config current-context 2>/dev/null || true)"
KIND_CLUSTER="${KIND_CLUSTER:-${CURRENT_CTX#kind-}}"
IMAGE="${IMAGE:-quay.io/quarkiverse/quarkus-flow-runner:1.4.0-minimal}"
PORT="${PORT:-18080}"

k() { kubectl -n "$NS" "$@"; }
step() { printf '\n\033[1;36m== %s\033[0m\n' "$*"; }

apply_configmap() {
  local schema="$1"
  kubectl create configmap spike-workflows -n "$NS" \
    --from-file=order-relative.yaml=workflows/order-relative.yaml \
    --from-file=order-absolute.yaml=workflows/order-absolute.yaml \
    --from-file=order-input.json="$schema" \
    --dry-run=client -o yaml | kubectl apply -f -
}

with_port_forward() {
  k port-forward svc/flow-runner "$PORT:8080" >/dev/null 2>&1 &
  local pf=$!
  for _ in $(seq 1 20); do curl -s -o /dev/null "http://localhost:$PORT/q/health/ready" && break; sleep 0.5; done
  "$@" || true
  kill "$pf" 2>/dev/null || true; wait "$pf" 2>/dev/null || true
}

exec_flow() {
  local name="$1" body="$2"
  printf -- '-> POST /q/flow/exec/spike/%s/1.0.0  %s\n' "$name" "$body"
  curl -s -w '\n   HTTP %{http_code}\n' -X POST "http://localhost:$PORT/q/flow/exec/spike/$name/1.0.0?wait=true" \
    -H 'Content-Type: application/json' -d "$body"
}

up() {
  step "Namespace $NS, image $IMAGE into kind cluster $KIND_CLUSTER"
  kubectl create namespace "$NS" --dry-run=client -o yaml | kubectl apply -f -
  kind load docker-image "$IMAGE" --name "$KIND_CLUSTER"
  step "ConfigMap (v1 schema) + runner"
  apply_configmap workflows/order-input.json
  k apply -f k8s/runner.yaml
  k rollout status deploy/flow-runner --timeout=180s
}

layout() {
  step "ConfigMap layout inside the pod"
  k exec deploy/flow-runner -- ls -la /deployments/workflows
}

s1() {
  step "S1: relative endpoint 'order-input.json' (expect registration failure)"
  k logs deploy/flow-runner | grep -E "order-relative|Cannot load resource|failed to load|Workflow Definitions loaded" -A1 || true
  with_port_forward exec_flow order-relative '{"orderId":"o-1"}'
}

s2() {
  step "S2: absolute endpoint file:///deployments/workflows/order-input.json (expect OK)"
  with_port_forward s2_calls
}

s2_calls() {
  exec_flow order-absolute '{"orderId":"o-1"}'
  exec_flow order-absolute '{}'
}

s3() {
  step "S3: switch order-input.json to v2 (customerId now required) in the ConfigMap"
  apply_configmap workflows/order-input-v2.json
  echo "Waiting for kubelet to project the new ConfigMap content into the pod..."
  for i in $(seq 1 60); do
    if k exec deploy/flow-runner -- cat /deployments/workflows/order-input.json | grep -q customerId; then
      echo "   file updated in the pod after ~$((i * 3))s"; break
    fi
    sleep 3
  done
  k exec deploy/flow-runner -- cat /deployments/workflows/order-input.json
  step "S3: ConfigMap layout after the update (old ..<timestamp> dir gone?)"
  k exec deploy/flow-runner -- ls -la /deployments/workflows
  echo "Giving the file watcher two polling cycles..."; sleep 12
  step "S3: v2 schema requires customerId; is it enforced without a restart?"
  with_port_forward exec_flow order-absolute '{"orderId":"o-2"}'
  step "S3: runner logs since the update (any mention of the schema change?)"
  k logs deploy/flow-runner --since=90s || true
}

down() {
  step "Deleting namespace $NS"
  kubectl delete namespace "$NS" --ignore-not-found
}

case "${1:-all}" in
  up) up ;; s1) s1 ;; s2) s2 ;; s3) s3 ;; layout) layout ;; down) down ;;
  all) up; layout; s1; s2; s3 ;;
  *) echo "unknown command: $1"; exit 1 ;;
esac
