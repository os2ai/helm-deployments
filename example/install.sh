#!/bin/sh
# Install os2ai.
#
# Works when piped from curl too - it clones the repo itself:
#   curl -fsSL https://raw.githubusercontent.com/os2ai/helm-deployments/<branch>/example/install.sh | sh
#   ./install.sh                     # use the current kubectl context
#   ./install.sh --dry-run           # print what would be applied
#   ./install.sh --kubeconfig PATH   # use PATH instead of KUBECONFIG/current context
#   ./install.sh --context NAME      # use a specific context from the kubeconfig
#   ./install.sh --repo URL --branch REF   # clone from elsewhere (default: this repo, HEAD)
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
      KUBECTL="kubectl --kubeconfig $1"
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

if ! command -v helm >/dev/null; then
  echo "# error: helm not found. Install from https://helm.sh/docs/intro/install/" >&2
  exit 1
fi

apply() {
  echo "# kubectl apply -f - <<< $1"
  awk 'BEGIN{RS="---\n"} NF>0 {printf "%s---\n", $0}' | $KUBECTL apply --validate=false -f -
}

if [ "$DRY_RUN" = 0 ]; then
  $KUBECTL create namespace argo-cd --dry-run=client -o yaml | $KUBECTL apply -f -
fi
for dep in argo-cd sealed-secrets; do
  echo "# helm template applications/$dep"
  case "$dep" in
    argo-cd) DEST_NS=argo-cd ;;
    sealed-secrets) DEST_NS=kube-system ;;
  esac
  ( cd applications && helm dependency build "$dep" >/dev/null 2>&1 && helm template "$dep" "$dep" --namespace "$DEST_NS" ) | apply "applications/$dep"
done

if [ "$DRY_RUN" = 0 ]; then
  echo "# waiting for argocd deployments..."
  $KUBECTL rollout status deploy/argo-cd-argocd-server -n argo-cd --timeout=300s
fi

echo "# helm template example (os2ai Application + project)"
helm template os2ai example | apply "example"

echo "# done. ArgoCD takes over from here"
