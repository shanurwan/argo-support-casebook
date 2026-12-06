#!/bin/bash
# Kargo + Argo CD with auto-sync OFF: does a promotion prune resources removed from the desired state?
#
# Three identical podinfo apps first deploy an extra ServiceAccount; then the ServiceAccount is removed
# from their desired state (the same effect as a Git commit). One Kargo Stage per app promotes:
#   A  update-only        argocd-update                              (the documented step)
#   B  http-prune         http POST /api/v1/applications/<app>/sync {"prune": true}
#   C  update-then-prune  argocd-update, then the same http call
#
# Needs: a test cluster with Argo CD (namespace argocd) and Kargo (tested: k3s v1.35, Argo CD v3.6.4,
# Kargo v1.12.8), and ARGOCD_TOKEN set to an API token of an Argo CD account that may get and sync
# apps in project default. See README.md for the two-line account setup.
#   ./repro.sh          run
#   ./repro.sh cleanup  delete everything it created
set -uo pipefail
cd "$(dirname "$0")"
APPS="a b c"
if [ "${1:-}" = cleanup ]; then
  kubectl delete project k6765 --ignore-not-found
  for x in $APPS; do kubectl -n argocd delete application c6765-$x --ignore-not-found; kubectl delete ns c6765-$x --ignore-not-found; done
  exit 0
fi
: "${ARGOCD_TOKEN:?set ARGOCD_TOKEN, see README.md}"

promo_phase() { local n; n=$(kubectl -n k6765 get promotion -o name 2>/dev/null | grep "/$1\." | head -1); [ -n "$n" ] && kubectl -n k6765 get "$n" -o jsonpath='{.status.phase}'; }
stage_of() { case $1 in a) echo update-only;; b) echo http-prune;; c) echo update-then-prune;; esac; }

echo "== 1. Deploy three apps (auto-sync off) with an extra ServiceAccount"
for x in $APPS; do
  kubectl create ns c6765-$x --dry-run=client -o yaml | kubectl apply -f - >/dev/null
  sed -e "s/APP/c6765-$x/g" -e "s/STAGE/$(stage_of $x)/" app.yaml | kubectl apply -f - >/dev/null
  kubectl -n argocd patch application c6765-$x --type merge -p '{"operation":{"sync":{"revision":"6.9.2"}}}' >/dev/null
done
for x in $APPS; do until kubectl -n c6765-$x get sa extra-sa >/dev/null 2>&1; do sleep 2; done; done

echo "== 2. Remove the ServiceAccount from the desired state"
for x in $APPS; do
  kubectl -n argocd patch application c6765-$x --type merge \
    -p '{"spec":{"source":{"helm":{"valuesObject":{"serviceAccount":{"enabled":false}}}}}}' >/dev/null
done
sleep 15
for x in $APPS; do
  kubectl -n argocd get application c6765-$x -o jsonpath='  {.metadata.name}: {.status.sync.status}{range .status.resources[?(@.requiresPruning==true)]}, requires pruning {.kind}/{.name}{end}{"\n"}'
done

echo "== 3. Kargo project, Argo CD token secret, auto-promoting Stages"
kubectl apply -f - >/dev/null <<EOF
apiVersion: kargo.akuity.io/v1alpha1
kind: Project
metadata: {name: k6765}
EOF
until kubectl get ns k6765 >/dev/null 2>&1; do sleep 1; done
kubectl -n k6765 create secret generic argocd-api --from-literal=token="$ARGOCD_TOKEN" --dry-run=client -o yaml \
  | kubectl label --local -f - kargo.akuity.io/cred-type=generic -o yaml | kubectl apply -f - >/dev/null
kubectl apply -f kargo.yaml >/dev/null
for x in $APPS; do
  s=$(stage_of $x)
  until [ "$(promo_phase $s)" = Succeeded ]; do sleep 3; done
done
sleep 20

echo "== Result"
printf "%-20s %-10s %-8s %-10s %-12s %s\n" STAGE PROMOTION HEALTH APP PRUNE-FLAG extra-sa
for x in $APPS; do
  s=$(stage_of $x)
  promo=$(promo_phase $s)
  health=$(kubectl -n k6765 get stage $s -o jsonpath='{.status.health.status}')
  app=$(kubectl -n argocd get application c6765-$x -o jsonpath='{.status.sync.status}')
  prune=$(kubectl -n argocd get application c6765-$x -o jsonpath='{.status.operationState.operation.sync.prune}')
  sa=$(kubectl -n c6765-$x get sa extra-sa -o name 2>/dev/null && true); [ -z "$sa" ] && sa="deleted" || sa="STILL THERE"
  printf "%-20s %-10s %-8s %-10s %-12s %s\n" "$s" "$promo" "${health:-n/a}" "$app" "${prune:-unset}" "$sa"
done
