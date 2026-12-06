#!/bin/bash
# Reproduce: Argo CD reports "successfully synced", but a ServiceAccount from the Helm chart
# is never created. The only signal is:
#   ExcludedResourceWarning: Resource /ServiceAccount podinfo-sa is excluded in the settings
#
# Cause tested here: a resource.inclusions entry in argocd-cm that is scoped to the destination
# cluster. Once any inclusion matches a cluster, every kind NOT listed is excluded on that cluster.
#
# Needs: a test cluster with Argo CD installed in namespace argocd (tested on k3s v1.35, Argo CD v3.6.4).
# It edits argocd-cm and restarts the application controller. Do not run it against a shared Argo CD.
#   ./repro.sh          run the reproduction (app shows Synced + Progressing)
#   GREEN=1 ./repro.sh  also leave Deployment out of the inclusions: app shows Synced + Healthy, nothing runs
#   ./repro.sh cleanup  remove everything it created and restore argocd-cm
set -euo pipefail
cd "$(dirname "$0")"
NS=argocd
SERVER=https://kubernetes.default.svc.cluster.local   # same API server, registered as a second "cluster"
APPS_KINDS='\"Deployment\",\"ReplicaSet\"'
[ "${GREEN:-}" = 1 ] && APPS_KINDS='\"ReplicaSet\"'

restart_controller() {
  kubectl -n $NS rollout restart sts/argocd-application-controller >/dev/null
  kubectl -n $NS rollout status sts/argocd-application-controller --timeout=180s >/dev/null
}

if [ "${1:-}" = cleanup ]; then
  kubectl -n $NS delete application c29679 --ignore-not-found
  kubectl -n $NS delete secret limited-cluster --ignore-not-found
  kubectl patch cm argocd-cm -n $NS --type json -p '[{"op":"remove","path":"/data/resource.inclusions"}]' 2>/dev/null || true
  restart_controller
  kubectl delete -f rbac.yaml --ignore-not-found
  exit 0
fi

if kubectl get cm argocd-cm -n $NS -o jsonpath='{.data.resource\.inclusions}' | grep -q .; then
  echo "argocd-cm already has resource.inclusions; refusing to overwrite it." >&2; exit 1
fi

echo "== 1. A namespace and a deployer ServiceAccount that stand in for the remote cluster's credentials"
kubectl apply -f rbac.yaml >/dev/null
until kubectl -n c29679 get secret deployer-token -o jsonpath='{.data.token}' | grep -q .; do sleep 1; done
TOKEN=$(kubectl -n c29679 get secret deployer-token -o jsonpath='{.data.token}' | base64 -d)
CA=$(kubectl -n c29679 get secret deployer-token -o jsonpath='{.data.ca\.crt}')
kubectl apply -f - >/dev/null <<EOF
apiVersion: v1
kind: Secret
metadata:
  name: limited-cluster
  namespace: $NS
  labels: {argocd.argoproj.io/secret-type: cluster}
stringData:
  name: limited
  server: $SERVER
  namespaces: c29679
  config: '{"bearerToken": "$TOKEN", "tlsClientConfig": {"caData": "$CA"}}'
EOF

echo "== 2. resource.inclusions scoped to that cluster: $(echo $APPS_KINDS | tr -d '\\\"'), Service, Pod (no ServiceAccount)"
kubectl patch cm argocd-cm -n $NS --type merge -p "$(cat <<EOF
{"data":{"resource.inclusions":"- apiGroups: [\"apps\"]\n  kinds: [$APPS_KINDS]\n  clusters: [\"$SERVER\"]\n- apiGroups: [\"\"]\n  kinds: [\"Service\",\"Pod\"]\n  clusters: [\"$SERVER\"]\n"}}
EOF
)" >/dev/null
restart_controller

echo "== 3. podinfo Helm chart with serviceAccount.enabled=true, auto-sync"
kubectl apply -f app.yaml >/dev/null
for i in $(seq 1 36); do
  phase=$(kubectl -n $NS get application c29679 -o jsonpath='{.status.operationState.phase}' 2>/dev/null || true)
  [ "$phase" = Succeeded ] && break; sleep 5
done

echo "== Result"
kubectl -n $NS get application c29679 -o jsonpath='sync={.status.sync.status} health={.status.health.status} operation={.status.operationState.phase}: {.status.operationState.message}{"\n"}{range .status.conditions[*]}{.type}: {.message}{"\n"}{end}'
echo "-- resources Argo CD tracks:"
kubectl -n $NS get application c29679 -o jsonpath='{range .status.resources[*]}  {.kind}/{.name} {.status}{"\n"}{end}'
echo "-- what is really in the namespace:"
kubectl -n c29679 get sa,deploy,svc
sleep 10
echo "-- why the pods never start:"
kubectl -n c29679 get events --field-selector reason=FailedCreate -o jsonpath='{range .items[-1:]}  {.message}{"\n"}{end}'
