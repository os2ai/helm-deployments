#!/bin/sh
# Install os2ai onto a cluster.
#
# Works when piped from curl too - it clones the repo itself:
#   curl -fsSL https://raw.githubusercontent.com/os2ai/helm-deployments/<branch>/example/install.sh | sh
#   ./install.sh                     # use the current kubectl context
#   ./install.sh --dry-run           # print what would be applied
#   ./install.sh --kubeconfig PATH   # use PATH instead of KUBECONFIG/current context
#   ./install.sh --context NAME      # use a specific context from the kubeconfig
#   ./install.sh --repo URL --branch REF   # clone from elsewhere (default: this repo, HEAD)
#
set -eu

DRY_RUN=0
KUBECTL="kubectl"
REPO_URL="${OS2AI_REPO_URL:-https://github.com/os2ai/helm-deployments.git}"
REPO_REF="${OS2AI_REPO_REF:-}"
case "$0" in
  */install.sh|*install.sh) SELF_HOSTED=0 ;;
  *) SELF_HOSTED=1 ;;
esac

usage() {
  echo "usage: sh install.sh [--dry-run] [--kubeconfig PATH] [--context NAME] [--repo URL] [--branch REF]" >&2
  exit 2
}

while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run)
      DRY_RUN=1
      echo "# dry-run: nothing will be applied"
      ;;
    --kubeconfig)
      [ $# -ge 2 ] || usage
      shift
      # resolve before any cd: kubectl would resolve a relative path
      # against the script's cwd after we cd to the repo root
      KUBECTL="kubectl --kubeconfig $(realpath "$1")"
      ;;
    --context)
      [ $# -ge 2 ] || usage
      shift
      KUBECTL="$KUBECTL --context $1"
      ;;
    --repo)
      [ $# -ge 2 ] || usage
      shift
      REPO_URL="$1"
      ;;
    --branch)
      [ $# -ge 2 ] || usage
      shift
      REPO_REF="$1"
      ;;
    *)
      echo "unknown argument: $1" >&2
      usage
      ;;
  esac
  shift
done

echo "# kubectl: $KUBECTL"
$KUBECTL cluster-info >/dev/null 2>&1 || { echo "# error: cluster unreachable with: $KUBECTL" >&2; exit 1; }
echo "# cluster reachable"

if [ "$DRY_RUN" = 0 ]; then
  $KUBECTL create namespace argo-cd --dry-run=client -o yaml | $KUBECTL apply -f -
fi

TMPDIR_RUN="$(mktemp -d)"
trap 'rm -rf "$TMPDIR_RUN"' EXIT

if [ "$SELF_HOSTED" = 1 ]; then
  cd "$TMPDIR_RUN"
  echo "# cloning ${REPO_URL} (${REPO_REF:-HEAD})..."

  git clone --depth 1 ${REPO_REF:+"--branch" "$REPO_REF"} "$REPO_URL" helm-deployments >/dev/null 2>&1 \
    || { echo "# error: git clone failed. Is git installed and the repo reachable?" >&2; exit 1; }
  cd helm-deployments
else
  SCRIPT_PATH="$0"
  while [ -L "$SCRIPT_PATH" ]; do
    LINK="$(readlink "$SCRIPT_PATH")"
    case "$LINK" in
      /*) SCRIPT_PATH="$LINK" ;;
      *) SCRIPT_PATH="$(dirname "$SCRIPT_PATH")/$LINK" ;;
    esac
  done
  cd "$(dirname "$SCRIPT_PATH")/.."
fi

apply() {
  if [ "$DRY_RUN" = 1 ]; then
    echo "# dry-run: kubectl apply -f - <<< $1 skipped"
    return 0
  fi
  echo "# kubectl apply -f - <<< $1"
  awk 'BEGIN{RS="---\n"} NF>0 {printf "%s---\n", $0}' | $KUBECTL apply --validate=false -f -
}

# ---------------------------------------------------------------------------
# Secrets the child charts consume but nothing generates.
#
# CNPG does not mint role passwords (cloudnative-pg#3788), so the CNPG role
# secrets are generated here. Three keys are SHARED between charts and are
# generated once, then mirrored (doc-ingestion->openwebui, vllm->openwebui,
# litellm->search-agent). External credentials (OPENAI keys, S3, Staan) stay
# stubbed/manual - see example/README.md.
#
# Create-if-absent everywhere: re-running install.sh never rotates an
# existing secret, and mirrors only fill keys that are absent in
# openwebui-secrets (a manually-set value is never clobbered).
# ---------------------------------------------------------------------------

ensure_ns() {
  $KUBECTL create namespace "$1" --dry-run=client -o yaml | $KUBECTL apply -f -
}

secret_exists() {
  $KUBECTL -n "$1" get secret "$2" >/dev/null 2>&1
}

key_absent() {
  # empty jsonpath output = key missing on the secret
  [ -z "$($KUBECTL -n "$1" get secret "$2" -o jsonpath="{.data.$3}")" ]
}

rand() {
  openssl rand -hex 24
}

emit_secret() {
  # emit_secret ns name key=value [key=value ...]
  ns=$1
  name=$2
  shift 2
  printf 'apiVersion: v1\nkind: Secret\nmetadata:\n  name: %s\n  namespace: %s\ntype: Opaque\nstringData:\n' "$name" "$ns"
  for kv in "$@"; do
    k=${kv%%=*}
    v=${kv#*=}
    printf '  %s: %s\n' "$k" "$v"
  done
}

apply_secret() {
  # apply_secret ns name key=value ...   (create-if-absent caller's job)
  emit_secret "$@" | awk 'BEGIN{RS="---\n"} NF>0 {printf "%s---\n", $0}' | $KUBECTL apply -n "$1" -f -
}

SECRETS_APPLIED=0
gen_secret() {
  # gen_secret ns name key=value ...  - skip silently if secret exists
  ns=$1
  name=$2
  if [ "$DRY_RUN" = 1 ]; then
    return 0
  fi
  if secret_exists "$ns" "$name"; then
    return 0
  fi
  echo "# generating secret $ns/$name"
  apply_secret "$@"
  SECRETS_APPLIED=$((SECRETS_APPLIED + 1))
}

# --- standalone random secrets -------------------------------------------
ensure_ns openwebui
gen_secret openwebui cloudnative-pg-cluster-openwebui \
  username=openwebui "password=$(rand)"
ensure_ns litellm
gen_secret litellm cloudnative-pg-cluster-litellm \
  username=litellm "password=$(rand)"
gen_secret litellm litellm-secrets \
  "PROXY_MASTER_KEY=sk-$(rand)"
ensure_ns searxng
gen_secret searxng searxng-secrets \
  "SEARXNG_SECRET=$(rand)"

# --- openwebui-secrets: generated once, then shared keys mirrored in ------
ensure_ns openwebui
if [ "$DRY_RUN" = 0 ] && ! secret_exists openwebui openwebui-secrets; then
  echo "# generating secret openwebui/openwebui-secrets"
  apply_secret openwebui openwebui-secrets \
    "WEBUI_SECRET_KEY=$(rand)" \
    "WEBUI_ADMIN_PASSWORD=$(rand)" \
    OPENAI_API_KEY=sk-dummy
  SECRETS_APPLIED=$((SECRETS_APPLIED + 1))
fi

# --- shared key: doc-ingestion API key -> openwebui EXTERNAL_DOCUMENT_LOADER
ensure_ns doc-ingestion
if [ "$DRY_RUN" = 0 ] && ! secret_exists doc-ingestion secrets; then
  echo "# generating secret doc-ingestion/secrets (API key shared with openwebui)"
  LOADER_KEY="$(rand)"
  apply_secret doc-ingestion secrets "API_KEY=$LOADER_KEY"
  SECRETS_APPLIED=$((SECRETS_APPLIED + 1))
  if secret_exists openwebui openwebui-secrets \
     && key_absent openwebui openwebui-secrets EXTERNAL_DOCUMENT_LOADER_API_KEY; then
    $KUBECTL -n openwebui patch secret openwebui-secrets \
      -p "{\"stringData\":{\"EXTERNAL_DOCUMENT_LOADER_API_KEY\":\"$LOADER_KEY\"}}"
  fi
fi

# --- shared key: vllm API key -> openwebui RAG_OPENAI_API_KEY --------------
ensure_ns vllm
if [ "$DRY_RUN" = 0 ] && ! secret_exists vllm vllm-secret; then
  echo "# generating secret vllm/vllm-secret (API key shared with openwebui RAG)"
  VLLM_KEY="$(rand)"
  apply_secret vllm vllm-secret "KEY=$VLLM_KEY"
  SECRETS_APPLIED=$((SECRETS_APPLIED + 1))
  if secret_exists openwebui openwebui-secrets \
     && key_absent openwebui openwebui-secrets RAG_OPENAI_API_KEY; then
    $KUBECTL -n openwebui patch secret openwebui-secrets \
      -p "{\"stringData\":{\"RAG_OPENAI_API_KEY\":\"$VLLM_KEY\"}}"
  fi
fi

# --- shared key: litellm master key -> search-agent LLM key ----------------
ensure_ns search-agent
if [ "$DRY_RUN" = 0 ] && ! secret_exists search-agent search-agent-secret; then
  if secret_exists litellm litellm-secrets; then
    echo "# generating secret search-agent/search-agent-secret (LLM key from litellm-secrets)"
    LLM_KEY="$($KUBECTL -n litellm get secret litellm-secrets -o jsonpath='{.data.PROXY_MASTER_KEY}' | base64 -d)"
    apply_secret search-agent search-agent-secret \
      SEARCH_AGENT_STAAN_API_KEY=dummy \
      "SEARCH_AGENT_LLM_API_KEY=$LLM_KEY"
  else
    echo "# generating secret search-agent/search-agent-secret (stub; litellm-secrets not found yet - re-run install.sh after litellm syncs)"
    apply_secret search-agent search-agent-secret \
      SEARCH_AGENT_STAAN_API_KEY=dummy \
      SEARCH_AGENT_LLM_API_KEY=sk-dummy
  fi
  SECRETS_APPLIED=$((SECRETS_APPLIED + 1))
fi

# --- ArgoCD itself ----------------------------------------------------------
# Bootstrap a minimal, domain-free install. The chart-shaped everything is
# owned by the platform child Application once ArgoCD syncs (its app def
# injects global.domain=argocd.<domain>); this bootstrap only needs
# argocd-server up to accept the root Application. Idempotent: an
# already-installed ArgoCD is left alone by the apply.
if [ "$DRY_RUN" = 0 ]; then
  echo "# helm template applications/argo-cd"
  ( cd applications && helm dependency build argo-cd >/dev/null 2>&1 && helm template argo-cd argo-cd --namespace argo-cd --set argo-cd.server.ingress.enabled=false --set argo-cd.configs.cm.url= ) | apply "applications/argo-cd"
  echo "# waiting for argocd deployments..."
  $KUBECTL rollout status deploy/argo-cd-argocd-server -n argo-cd --timeout=300s
fi

if [ "$DRY_RUN" = 1 ]; then
  echo "# dry-run summary: nothing applied"
  echo "#   would generate secrets (only if absent):"
  echo "#     openwebui/cloudnative-pg-cluster-openwebui"
  echo "#     openwebui/openwebui-secrets (+ mirrored shared keys)"
  echo "#     litellm/cloudnative-pg-cluster-litellm"
  echo "#     litellm/litellm-secrets"
  echo "#     searxng/searxng-secrets"
  echo "#     doc-ingestion/secrets (API key shared with openwebui)"
  echo "#     vllm/vllm-secret (API key shared with openwebui RAG)"
  echo "#     search-agent/search-agent-secret (LLM key copied from litellm-secrets)"
  echo "#   would apply: applications/argo-cd (minimal bootstrap, ns argo-cd), then wait for argocd-server rollout (up to 300s)"
else
  echo "# done. ArgoCD takes over from here"
fi
