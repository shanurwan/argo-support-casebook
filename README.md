# argo-support-casebook

Real questions from Argo CD and Kargo users, each reproduced on a live cluster, traced to the code that causes it, and answered with commands the user can run.

| Case | Symptom | Cause | Evidence |
|---|---|---|---|
| [Argo CD #29679](cases/argocd-29679-excluded-serviceaccount) | App is Synced and Healthy, but the chart's resources were never created | A `resource.inclusions` entry scoped to the destination cluster excludes every unlisted kind | Reproduced both the Healthy and the Progressing variant |
| [Kargo #6765](cases/kargo-6765-prune-without-autosync) | With auto-sync off, removed resources are never pruned; the Promotion still succeeds | `argocd-update` never sets the sync operation's `prune` flag, and `syncOptions` can only disable pruning | Three Stages compared; tested workaround keeps health checks |
| [Kargo #5590](cases/kargo-5590-auto-promotion-delay) | `autoPromotionEnabled: true` never promotes | The Stage controller does not watch ProjectConfig; the change waits for a 5-minute requeue | 5 s vs 293 s to first Promotion |

Each case folder has a `repro.sh`, the manifests it applies, the captured output, and a README with the cause and the fix.

## Running a case

You need a disposable cluster with Argo CD and/or Kargo installed. The cases were run on k3s v1.35.8 with Argo CD v3.6.4 (Helm chart 10.20.4) and Kargo v1.12.8 (Helm chart 1.12.8, cert-manager already present). Each `repro.sh` explains what it changes, and `./repro.sh cleanup` removes it. The Argo CD case edits `argocd-cm`, so do not run it against a shared instance.
