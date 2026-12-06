#!/bin/bash
# Measure how long Kargo takes to auto-promote, depending on WHEN the promotion policy is set.
#   ./repro.sh after   Freight already exists, then the ProjectConfig enabling auto-promotion is applied
#   ./repro.sh before  ProjectConfig is applied first, then the Warehouse and Stage
#   ./repro.sh cleanup delete the test projects
# Each run creates its own Project, prints the seconds until the first Promotion, and gives up after 1200 s.
# Needs: a test cluster with Kargo installed (tested on k3s v1.35, Kargo v1.12.8). Pulls public tags of
# ghcr.io/akuity/guestbook; the http step only calls the cluster's own API server.
set -uo pipefail
cd "$(dirname "$0")"
if [ "${1:-}" = cleanup ]; then kubectl delete project r5590-after r5590-before --ignore-not-found; exit 0; fi
ORDER=${1:?usage: ./repro.sh after|before|cleanup}
P=r5590-$ORDER
render() { sed "s/case5590/$P/g" "$1"; }

if [ "$ORDER" = before ]; then
  render base.yaml | awk '/^---/{exit} {print}' | kubectl apply -f - >/dev/null      # the Project only
  until kubectl get ns "$P" >/dev/null 2>&1; do sleep 1; done
  render projectconfig.yaml | kubectl apply -f - >/dev/null
  render base.yaml | kubectl apply -f - >/dev/null
  T0=$(date +%s)
else
  render base.yaml | kubectl apply -f - >/dev/null
  until kubectl -n "$P" get freight -o name 2>/dev/null | grep -q .; do sleep 2; done
  sleep 10   # let the Stage settle with "no current Freight"
  render projectconfig.yaml | kubectl apply -f - >/dev/null
  T0=$(date +%s)
fi

while :; do
  NOW=$(date +%s)
  if kubectl -n "$P" get promotion -o name 2>/dev/null | grep -q .; then
    echo "order=$ORDER: first Promotion after $((NOW-T0)) s"; break
  fi
  if [ $((NOW-T0)) -gt 1200 ]; then echo "order=$ORDER: no Promotion after 1200 s"; break; fi
  sleep 5
done
