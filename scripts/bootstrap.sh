#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
CLUSTER_NAME="vault-secrets-cluster"

log() {
  echo "[bootstrap] $1"
}

wait_for_pods_to_exist() {
  local selector="$1"
  local ns="$2"
  local timeout="${3:-60}"
  local waited=0
  until [ "$(kubectl get pod -l "$selector" -n "$ns" --no-headers 2>/dev/null | wc -l)" -gt 0 ]; do
    if [ "$waited" -ge "$timeout" ]; then
      log "Timed out waiting for pods matching $selector to appear"
      exit 1
    fi
    sleep 2
    waited=$((waited + 2))
  done
}

wait_for_pods_ready() {
  local selector="$1"
  local ns="$2"
  local timeout="${3:-300}"
  if kubectl wait --for=condition=Ready pod -l "$selector" -n "$ns" --timeout="${timeout}s"; then
    return 0
  fi
  log "Pods matching $selector did not become ready within ${timeout}s. Diagnostics:"
  kubectl get pod -l "$selector" -n "$ns" -o wide || true
  kubectl describe pod -l "$selector" -n "$ns" || true
  exit 1
}

if kind get clusters 2>/dev/null | grep -q "^${CLUSTER_NAME}$"; then
  log "Removing stale Kind cluster: $CLUSTER_NAME"
  kind delete cluster --name "$CLUSTER_NAME"
fi
log "Creating Kind cluster: $CLUSTER_NAME"
kind create cluster --name "$CLUSTER_NAME" --config "$PROJECT_ROOT/vault-config/kind-config.yaml"

kind export kubeconfig --name "$CLUSTER_NAME" --kubeconfig /shared/kubeconfig
export KUBECONFIG=/shared/kubeconfig

log "Waiting for Kubernetes API to be ready"
kubectl wait --for=condition=Ready nodes --all --timeout=120s

log "Building sample application image"
docker build -t target-app:local "$PROJECT_ROOT"

log "Loading application image into Kind cluster"
kind load docker-image target-app:local --name "$CLUSTER_NAME"

log "Applying RBAC manifests"
kubectl apply -f "$PROJECT_ROOT/k8s-manifests/rbac.yaml"

log "Deploying PostgreSQL"
kubectl apply -f "$PROJECT_ROOT/k8s-manifests/postgres.yaml"

log "Waiting for PostgreSQL pod to be scheduled"
wait_for_pods_to_exist "app=postgres" "default" 60

log "Waiting for PostgreSQL to become ready"
wait_for_pods_ready "app=postgres" "default" 300

log "Running Vault deployment and configuration"
bash "$PROJECT_ROOT/vault-config/setup.sh"

log "Deploying sample application"
kubectl apply -f "$PROJECT_ROOT/k8s-manifests/app-deployment.yaml"

log "Waiting for application pod to be scheduled"
wait_for_pods_to_exist "app=target-app" "default" 60

log "Waiting for application pod to become ready"
wait_for_pods_ready "app=target-app" "default" 300

log "Bootstrap complete"