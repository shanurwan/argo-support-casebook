# Argo CD: "Synced and Healthy", but the chart's resources were never created

From [argoproj/argo-cd discussion #29679](https://github.com/argoproj/argo-cd/discussions/29679). A Helm app (the ECK operator) syncs green, but its ServiceAccount, StatefulSet and other resources are missing. The only hint is an application condition:

```
ExcludedResourceWarning: Resource /ServiceAccount elastic-operator is excluded in the settings
```

The user had not configured any exclusions, and the deploy went to a remote cluster through a dedicated ServiceAccount.

The thread was resolved before I got to it: @keemgdeok pointed at inclusion rules matching cluster URLs, and @michaelkoettenstorfer's explicit `resource.inclusions` list fixed it for the poster. This folder is a worked example of the same cause, reproduced and traced to the code.

## What raises this warning

In Argo CD v3.6.4 this condition has one source: `controller/state.go`, which calls `ResourcesFilter.IsExcludedResource` for every rendered manifest. The filter (`util/settings/resources_filter.go`) reads only:

- the built-in exclusions (Events, Leases, `events.k8s.io`, `metrics.k8s.io`),
- `resource.exclusions` in `argocd-cm`,
- `resource.inclusions` in `argocd-cm`.

It does **not** come from RBAC. With `resource.respectRBAC` on or off, a ServiceAccount that cannot read a kind gives a loud `ComparisonError` instead. I checked both settings on the same cluster.

The rule that is easy to miss: **once any `resource.inclusions` entry matches a cluster, every kind that is not listed is excluded on that cluster.** An inclusion list written for one remote cluster, or with a `clusters` glob that is broader than intended, silently drops everything else, even with no `resource.exclusions` at all.

## Reproduction

`repro.sh` registers the same API server as a second "cluster" through a limited ServiceAccount, adds a `resource.inclusions` list for that cluster without `ServiceAccount`, and deploys the public podinfo chart with `serviceAccount.enabled=true`.

| Run | Inclusions for the cluster | Argo CD shows | Reality |
|---|---|---|---|
| `./repro.sh` | Deployment, ReplicaSet, Service, Pod | Synced, Progressing, "successfully synced" | ServiceAccount never created; pods fail with `serviceaccount "podinfo-sa" not found` |
| `GREEN=1 ./repro.sh` | ReplicaSet, Service, Pod | **Synced, Healthy**, "successfully synced" | Neither the ServiceAccount nor the Deployment exists |

The second row is the shape of the original report. When the workload kind itself is excluded, Argo CD has nothing left to judge health on, so the app goes green. Full outputs: [`out.txt`](out.txt), [`out-green.txt`](out-green.txt).

Tested on k3s v1.35.8 with Argo CD v3.6.4 (Helm chart 10.20.4). `./repro.sh cleanup` removes everything and restores `argocd-cm`.

## How to check your own instance

```bash
kubectl -n argocd get cm argocd-cm -o jsonpath='{.data.resource\.inclusions}{"\n---\n"}{.data.resource\.exclusions}{"\n"}'
```

Look at the `clusters` field of every entry. Compare it with the server URL of the destination cluster (`argocd cluster list`). If you install with the Argo CD Helm chart, the same keys live under `configs.cm` in your values file.

The fix is either to remove the cluster-scoped inclusion list, or to list every kind your apps deploy to that cluster. Then hard-refresh the app, so the excluded resources are compared and created.
