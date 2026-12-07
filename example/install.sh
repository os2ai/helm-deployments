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

# Secrets the child charts consume but nothing generates:
#   CNPG does not mint role passwords (cloudnative-pg#3788) and openwebui,
#   litellm, searxng pods crashloop until their secrets exist. Values are
#   random where that is acceptable; external credentials (API keys, S3,
#   search-agent) stay a documented manual step (see BOOTSTRAP.md).
# Create-if-absent: re-running install.sh never rotates an existing secret.
gen_secret() {
  ns=$1
  name=$2
  if [ "$DRY_RUN" = 1 ]; then
    return 0
  fi
  $KUBECTL create namespace "$ns" --dry-run=client -o yaml | $KUBECTL apply -f -
  if ! $KUBECTL -n "$ns" get secret "$name" >/dev/null 2>&1; then
    echo "# generating secret $ns/$name"
    gen_secret_data "$name" "$ns" | awk 'BEGIN{RS="---\n"} NF>0 {printf "%s---\n", $0}' | $KUBECTL apply -n "$ns" -f -
  fi
}

gen_secret_data() {
  name=$1
  ns=$2
  case "$name" in
    cloudnative-pg-cluster-openwebui)
      # username/password consumed by CNPG role management and openwebui's
      # DATABASE_URL (postgresql://$(POSTGRES_USER):$(POSTGRES_PASSWORD)@...)
      printf 'apiVersion: v1\nkind: Secret\nmetadata:\n  name: %s\n  namespace: %s\ntype: Opaque\nstringData:\n  username: openwebui\n  password: %s\n' "$name" "$ns" "$(rand)"
      ;;
    cloudnative-pg-cluster-litellm)
      printf 'apiVersion: v1\nkind: Secret\nmetadata:\n  name: %s\n  namespace: %s\ntype: Opaque\nstringData:\n  username: litellm\n  password: %s\n' "$name" "$ns" "$(rand)"
      ;;
    searxng-secrets)
      printf 'apiVersion: v1\nkind: Secret\nmetadata:\n  name: %s\n  namespace: %s\ntype: Opaque\nstringData:\n  SEARXNG_SECRET: %s\n' "$name" "$ns" "$(rand)"
      ;;
    litellm-secrets)
      printf 'apiVersion: v1\nkind: Secret\nmetadata:\n  name: %s\n  namespace: %s\ntype: Opaque\nstringData:\n  PROXY_MASTER_KEY: sk-%s\n' "$name" "$ns" "$(rand)"
      ;;
    openwebui-secrets)
      # OPENAI_API_KEY etc. are external credentials - stubbed here so the
      # pods boot; set real values manually when needed.
      printf 'apiVersion: v1\nkind: Secret\nmetadata:\n  name: %s\n  namespace: %s\ntype: Opaque\nstringData:\n  WEBUI_SECRET_KEY: %s\n  WEBUI_ADMIN_PASSWORD: %s\n  OPENAI_API_KEY: sk-dummy\n  RAG_OPENAI_API_KEY: sk-dummy\n  EXTERNAL_DOCUMENT_LOADER_API_KEY: dummy\n' "$name" "$ns" "$(rand)" "$(rand)"
      ;;
    *) echo "# error: no generator for secret $1" >&2; exit 1 ;;
  esac
}

rand() {
  openssl rand -hex 24
}

gen_secret openwebui cloudnative-pg-cluster-openwebui
gen_secret openwebui openwebui-secrets
gen_secret litellm cloudnative-pg-cluster-litellm
gen_secret litellm litellm-secrets
gen_secret searxng searxng-secrets

# ArgoCD itself: bootstrap a minimal, domain-free install. The chart-shaped
# everything is owned by the platform child Application once ArgoCD syncs
# (its app def injects global.domain=argocd.<domain>); this bootstrap only
# needs argocd-server up to accept the root Application. Idempotent:
# an already-installed ArgoCD is left alone by the apply.
if [ "$DRY_RUN" = 0 ]; then
  echo "# helm template applications/argo-cd"
  ( cd applications && helm dependency build argo-cd >/dev/null 2>&1 && helm template argo-cd argo-cd --namespace argo-cd --set argo-cd.server.ingress.enabled=false --set argo-cd.configs.cm.url= ) | apply "applications/argo-cd"
  echo "# waiting for argocd deployments..."
  $KUBECTL rollout status deploy/argo-cd-argocd-server -n argo-cd --timeout=300s
fi

if [ "$DRY_RUN" = 1 ]; then
  echo "# dry-run summary: nothing applied"
  echo "#   would apply: applications/argo-cd (minimal bootstrap, ns argo-cd), then wait for argocd-server rollout (up to 300s)"
  echo "#   would generate secrets (only if absent):"
  echo "#     openwebui/cloudnative-pg-cluster-openwebui"
  echo "#     openwebui/openwebui-secrets"
  echo "#     litellm/cloudnative-pg-cluster-litellm"
  echo "#     litellm/litellm-secrets"
  echo "#     searxng/searxng-secrets"
else
  echo "# done."
fi
