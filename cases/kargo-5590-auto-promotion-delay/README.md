# Kargo: auto-promotion "doesn't work" right after you enable it

From [akuity/kargo discussion #5590](https://github.com/akuity/kargo/discussions/5590). A Stage with a minimal `http` promotion step promotes fine by hand, but `autoPromotionEnabled: true` in the ProjectConfig never seems to promote anything.

## What I measured

`repro.sh` creates a Project with one Warehouse (public `ghcr.io/akuity/guestbook` tags) and one `dev` Stage with a single `http` step. It then times the first Promotion.

| Run | Order | First Promotion |
|---|---|---|
| `./repro.sh before` | ProjectConfig applied, then Warehouse and Stage | **5 s** |
| `./repro.sh after` | Freight already exists, then the ProjectConfig is applied | **293 s** |

Outputs: [`out-before.txt`](out-before.txt), [`out-after.txt`](out-after.txt). In an earlier manual run of the "after" case, adding the refresh annotation to the Stage produced the Promotion within 20 s.

## Why

In Kargo v1.12.8 the regular Stage reconciler (`pkg/controller/stages/regular_stages.go`) reads the auto-promotion policy once per reconcile (`api.IsAutoPromotionEnabled`). It is enqueued by Stage spec changes, refresh/reverify annotations, Promotions, PromotionRequests, Freight events, Argo CD Applications and AnalysisRuns. **It does not watch ProjectConfig.** A policy change therefore only takes effect at the next periodic requeue, which is a fixed `RequeueAfter: 5 * time.Minute`, or when new Freight arrives.

So auto-promotion works, but enabling it on a Stage that is already waiting on existing Freight looks broken for up to five minutes.

Two other things the webhook already catches on v1.12.8, so they are not the cause on current versions: the ProjectConfig must have the same name as the Project, and it must live in the Project's namespace. Applying it without `-n` puts it in your current namespace, where it is rejected.

## What to do

Refresh the Stage after changing the policy:

```bash
kargo refresh stage --project=<project> dev
# or, without the CLI:
kubectl -n <project> annotate stage dev kargo.akuity.io/refresh="$(date +%s)" --overwrite
```

If nothing is promoted five minutes after a refresh, the cause is something else. Check that the Freight is actually available to that Stage (`sources.direct` or verified upstream), and check `kubectl -n kargo logs deploy/kargo-controller` for that Stage.

Tested on k3s v1.35.8 with Kargo v1.12.8. `./repro.sh cleanup` deletes the test Projects.
