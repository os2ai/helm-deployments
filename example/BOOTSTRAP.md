# Bootstrapping

`example/install.sh` installs os2ai onto a cluster that already runs
ArgoCD. It checks the `argo-cd` namespace exists, generates the secrets
the app charts consume but nothing else creates (see below), then
applies the example chart (the os2ai AppProject + root Application).
ArgoCD picks up the root Application and syncs the platform and core
child Applications from git; everything chart-shaped - argo-cd,
traefik, cert-manager, sealed-secrets, observability, apps - is owned
by those child Applications, not by the script.

```sh
./install.sh [--kubeconfig PATH] [--branch REF]
```

Or in a single line, straight from GitHub (clones the repo to a temp
dir; needs git, helm, kubectl, openssl on PATH):

```sh
curl -fsSL https://raw.githubusercontent.com/os2ai/helm-deployments/<branch>/example/install.sh | sh -s -- [--dry-run] [--context NAME] [--kubeconfig PATH] [--branch REF]
```

For a from-scratch cluster (no ArgoCD yet), bootstrap ArgoCD first, the
manual way:

```sh
cd applications && helm dependency build argo-cd
helm template argo-cd argo-cd --namespace argo-cd \
  --set argo-cd.server.ingress.enabled=false | kubectl apply --validate=false -f -
kubectl rollout status deploy/argo-cd-argocd-server -n argo-cd
cd ../example && helm template os2ai . | kubectl apply -f -
```

(the `--set` keeps the bootstrap domain-free; the platform chart injects
`global.domain` once it syncs)

## Problems seen bootstrapping on kind

kind 0.30, k8s 1.35, ArgoCD v3.2.0. Platform + core operators sync
clean; the app layer needs the fixes below, in order.

1. **Children pinned to a revision without the new paths.**
   `targetRevision: HEAD` = origin/develop, which lacks
   `applications/{core,platform}`:

   ```sh
   kubectl patch application os2ai-core -n argo-cd --type merge \
     -p '{"spec":{"source":{"targetRevision":"<branch>"}}}'
   # same for os2ai-platform
   ```

   Parent resync reverts this; real fix is merging the branch.

2. **Missing CRDs block app syncs** ("synchronization tasks are not
   valid"): `objectbucketclaims.objectbucket.io`, `objectbuckets...`
   and `servicemonitors.monitoring.coreos.com` are not installed by
   any chart here. Install them, then force a sync - ArgoCD never
   retries a failed revision ("Skipping auto-sync"):

   ```sh
   kubectl patch application openwebui -n argo-cd --type merge \
     -p '{"operation":{"sync":{"revision":"<branch>"}}}'
   ```

3. **Secrets.** install.sh generates these before first sync (values
   random, create-if-absent — re-running never rotates them):

   - `openwebui/cloudnative-pg-cluster-openwebui`: username, password
   - `openwebui/openwebui-secrets`: WEBUI_ADMIN_PASSWORD,
     WEBUI_SECRET_KEY, plus stub external credentials
   - `litellm/cloudnative-pg-cluster-litellm`: username, password
   - `litellm/litellm-secrets`: PROXY_MASTER_KEY
   - `searxng/searxng-secrets`: SEARXNG_SECRET

   External credentials are never generated and remain a manual step
   (stub values suffice for kind):

   - `openwebui/openwebui-secrets`: OPENAI_API_KEY,
     RAG_OPENAI_API_KEY, EXTERNAL_DOCUMENT_LOADER_API_KEY
   - `openwebui/s3-openwebui`: AWS_ACCESS_KEY_ID,
     AWS_SECRET_ACCESS_KEY
   - `search-agent/search-agent-secret`: SEARCH_AGENT_STAAN_API_KEY,
     SEARCH_AGENT_LLM_API_KEY

   Chart gap - fix properly (generated secret or documented inputs).

4. **Environment noise**: keycloak-operator crashloops on 1-node kind
   (memory), searxng `CreateContainerConfigError` (missing secret),
   otel export errors in openwebui logs (no alloy deployed; harmless).
