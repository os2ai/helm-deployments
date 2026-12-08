# Install os2ai with install.sh

`example/install.sh` installs os2ai onto a cluster. It bootstraps a
minimal ArgoCD, generates the secrets the app charts consume, applies
the ArgoCD project and root Application, and hands over: ArgoCD then
syncs the platform and core child Applications from git, and those own
everything chart-shaped (argo-cd, traefik, cert-manager, observability,
apps).

## Requirements

- `kubectl`, `helm`, `git`, `openssl` on PATH
- a cluster the current kubeconfig can reach

## Usage

```sh
./install.sh                        # use the current kubectl context
./install.sh --dry-run              # print what would be applied
./install.sh --kubeconfig PATH      # use PATH instead of the current context
./install.sh --context NAME         # use a specific context
./install.sh --repo URL --branch REF  # install from another repo/branch
```

Or in a single line, straight from GitHub (clones the repo to a temp
dir; the `--branch` flag picks which revision to install from, default
HEAD):

```sh
curl -fsSL https://raw.githubusercontent.com/os2ai/helm-deployments/<branch>/example/install.sh | sh -s -- --branch <branch>
```

## What it does, in order

1. Checks the cluster is reachable.
2. Creates the `argo-cd` namespace.
3. Generates secrets (see below).
4. Bootstraps a minimal, domain-free ArgoCD (`helm template
   applications/argo-cd` with the Ingress and dashboard URL disabled)
   and waits up to 300s for the argocd-server rollout. An
   already-installed ArgoCD is left alone (idempotent apply).
5. Done - ArgoCD takes over and syncs the child Applications.

`--dry-run` prints the full plan and touches nothing.

## What install.sh does not do

- **External credentials.** These stay manual (stub values let the pods
  boot; set real values when needed):
  - `openwebui/openwebui-secrets` `OPENAI_API_KEY` (openai-compatible
    endpoint key)
  - `openwebui/s3-openwebui`: `AWS_ACCESS_KEY_ID`,
    `AWS_SECRET_ACCESS_KEY`
  - `search-agent-secret` `SEARCH_AGENT_STAAN_API_KEY`
- **The full ArgoCD configuration.** The bootstrap ArgoCD has no
  Ingress and no domain; the platform chart injects
  `global.domain=argocd.<domain>` and reconciles the real config once
  it syncs. install.sh never needs to know the domain.
- **Object bucket CRDs.** `objectbucketclaims.objectbucket.io` and
  `objectbuckets.objectbucket.io` are required by openwebui/litellm
  but installed by no chart here - apply them manually if the cluster
  does not have them. (The `monitoring.coreos.com` CRDs come with
  prometheus-stack.)
