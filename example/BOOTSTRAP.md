# Bootstrapping

To bootstrap, first template out argo-cd and apply to cluster. Probably also sealed-secrets.

Then emplate out this chart as os2ai:

helm template os2ai . | kubectl apply -f -

That pulls the lynchpin, argo-cd picks up this application, renders out sub-applications, etc etc. What a wonderful time to be alive.

---

`bootstrap.sh` automates the above: it creates the `argo-cd` namespace, applies
`applications/argo-cd` + `applications/sealed-secrets` (with `helm dependency
build` first), waits for the ArgoCD rollout, then applies the os2ai
Application.

```sh
./bootstrap.sh
```

Or in a single line, straight from GitHub (clones the repo to a temp
dir; needs git, helm, kubectl on PATH):

```sh
curl -fsSL https://raw.githubusercontent.com/os2ai/helm-deployments/<branch>/example/bootstrap.sh | sh -s -- [--dry-run] [--context NAME] [--kubeconfig PATH] [--branch REF]
```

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

3. **Secrets expected but never generated.** openwebui pods
   crashloop until these exist (CNPG does not mint role passwords,
   cloudnative-pg#3788):

   - `openwebui/openwebui-secrets`: OPENAI_API_KEY,
     RAG_OPENAI_API_KEY, EXTERNAL_DOCUMENT_LOADER_API_KEY,
     WEBUI_ADMIN_PASSWORD, WEBUI_SECRET_KEY
   - `openwebui/s3-openwebui`: AWS_ACCESS_KEY_ID,
     AWS_SECRET_ACCESS_KEY
   - `openwebui/cloudnative-pg-cluster-openwebui`: username, password

   Stub values suffice for kind. Chart gap - fix properly (generated
   secret or documented inputs).

4. **Environment noise**: keycloak-operator crashloops on 1-node kind
   (memory), searxng `CreateContainerConfigError` (missing secret),
   otel export errors in openwebui logs (no alloy deployed; harmless).
