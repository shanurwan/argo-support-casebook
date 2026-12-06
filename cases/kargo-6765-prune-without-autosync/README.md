# Kargo: pruning when Kargo drives every sync and Argo CD auto-sync is off

From [akuity/kargo discussion #6765](https://github.com/akuity/kargo/discussions/6765). Kargo is the only thing that syncs (`argocd-update` is the last promotion step), auto-sync is off on purpose, and resources removed from Git are never deleted. Adding `Prune=true` to `syncOptions` did not help.

## Why syncOptions can't do it

- `argocd-update` builds the sync operation with no `prune` field. It copies only `syncPolicy.retry` and `syncPolicy.syncOptions` from the Application (`pkg/promotion/runner/builtin/argocd_updater.go`, v1.12.8, lines 645–655).
- In Argo CD's sync engine the `Prune=` sync option can only turn pruning **off** (`Prune=false`) or require confirmation (`Prune=confirm`) (`gitops-engine/pkg/sync/sync_context.go`, `isPruningDisabled` / `objRequiresPruneConfirmation`). Pruning itself is on only when the operation's `prune` flag is true, which comes from a manual sync or `syncPolicy.automated.prune`.

So with auto-sync off, nothing in the Application spec can make a Kargo-triggered sync prune.

## What I measured

`repro.sh` deploys three identical apps with an extra ServiceAccount, removes it from their desired state, and lets one Kargo Stage promote each app.

```
STAGE                PROMOTION  HEALTH   APP        PRUNE-FLAG   extra-sa
update-only          Succeeded  Healthy  OutOfSync  unset        STILL THERE
http-prune           Succeeded  Healthy  Synced     true         deleted
update-then-prune    Succeeded  Healthy  Synced     true         deleted
```

Note the first row. The Promotion succeeds and the Stage is Healthy, while the app stays OutOfSync with a leftover resource. Kargo's health record for the Stage even contains `"sync":{"status":"OutOfSync"}`, but the Stage health check passes because the synced revision matches. Nothing in Kargo's UI tells you something was left behind.

## Workaround that works today

Keep `argocd-update`, so Kargo still tracks the app's health, then ask Argo CD's API for a pruning sync with the `http` step. This is Stage `update-then-prune` in [`kargo.yaml`](kargo.yaml):

```yaml
- uses: argocd-update
  config:
    apps:
    - name: my-app
- uses: http
  config:
    method: POST
    url: https://argocd-server.argocd.svc/api/v1/applications/my-app/sync
    headers:
    - name: Authorization
      value: Bearer ${{ secret("argocd-api").token }}
    - name: Content-Type
      value: application/json
    body: |
      {"prune": true}
    successExpression: response.status == 200
    failureExpression: response.status >= 400
```

The token belongs to an Argo CD local account that is allowed only to get and sync the apps involved:

```yaml
# argocd-cm
accounts.kargo: apiKey
# argocd-rbac-cm policy.csv
p, kargo, applications, get, default/*, allow
p, kargo, applications, sync, default/*, allow
```

Then run `argocd account generate-token --account kargo`, and store the token in the Kargo project namespace as a Secret labelled `kargo.akuity.io/cred-type: generic` with key `token`.

Trade-offs: it is a second sync, and it needs an Argo CD API token, which `argocd-update` does not (that step patches the Application directly).

## Where this is going upstream

- [PR #6837](https://github.com/akuity/kargo/pull/6837) by @kamilkrampa added a `prune` option to `argocd-update`. It was not merged: @jessesuen prefers a separate [`argocd-sync` step (#6028)](https://github.com/akuity/kargo/issues/6028), and has noted it could carry sync options such as prune.
- [#8104](https://github.com/akuity/kargo/issues/8104) asks `argocd-update` to honour `syncPolicy.automated.prune`.

Tested on k3s v1.35.8, Argo CD v3.6.4 and Kargo v1.12.8. Run with `ARGOCD_TOKEN=... ./repro.sh`; `./repro.sh cleanup` removes it.
