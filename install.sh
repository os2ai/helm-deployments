#!/bin/sh
# Install os2ai onto a cluster.
#
# Works when piped from curl too - it clones the repo itself:
#   curl -fsSL https://raw.githubusercontent.com/os2ai/helm-deployments/<branch>/install.sh | sh
#   ./install.sh                     # use the current kubectl context
#   ./install.sh --dry-run           # print what would be applied
#   ./install.sh --help              # this help
#   ./install.sh --kubeconfig PATH   # use PATH instead of KUBECONFIG/current context
#   ./install.sh --context NAME      # use a specific context from the kubeconfig
#   ./install.sh --repo URL --branch REF   # clone from elsewhere
#                                          # (default: OS2AI_REPO_URL / OS2AI_REPO_REF or this repo, HEAD)
#
# Strict POSIX sh (runs under dash/ash too). All execution lives in main(),
# invoked at the bottom: a script streamed through `curl ... | sh` can be
# truncated mid-transfer, and top-level statements would then execute
# partially - inside a function they only run once the whole body arrived.

set -eu

DRY_RUN=0
SELF_HOSTED=0
KUBECTL="kubectl"
REPO_URL="${OS2AI_REPO_URL:-https://github.com/os2ai/helm-deployments.git}"
REPO_REF="${OS2AI_REPO_REF:-}"
# per-cluster identity; written into the scaffolded os2ai-gitops chart
DOMAIN="${OS2AI_DOMAIN:-}"
TARGET_REVISION="${OS2AI_TARGET_REVISION:-}"
# Johnny's gitops repo: where the os2ai-gitops chart is scaffolded and
# what the root Application tracks once he commits and pushes it
GITOPS_REPO="${OS2AI_GITOPS_REPO:-}"
# effective repoURL: user URL when given, otherwise the in-cluster interim
# git server (set for real after parse_args)
GITOPS_REPO_EFFECTIVE=""
GITOPS_PATH="${OS2AI_GITOPS_PATH:-os2ai-gitops}"
# interim in-cluster git server (used when --gitops-repo is not given)
GIT_SERVER_NS="gitops-git"
GIT_SERVER_REPO="os2ai-gitops.git"
SCAFFOLD_EXISTS=0
# bootstrap of missing dependencies (official static binaries into
# ~/.local/bin, distro package manager only as git fallback)
DEP_BIN_DIR=""
DEP_INSTALLED=""
PLATFORM="${PLATFORM:-}"
# set to 1 by install_k0s_docker: the k0s cluster runs in the
# k0s-controller docker container (darwin path) and deserves a
# stop-the-cluster hint in the final output
K0S_DOCKER=0
# where the app charts (applications/os2ai, platform, core) live
APP_REPO="${OS2AI_APP_REPO:-https://github.com/os2ai/helm-deployments.git}"
APP_REVISION="${OS2AI_APP_REVISION:-HEAD}"
PLAN_NS=""
PLAN_SECRETS=""
SECRETS_APPLIED=0
TMPDIR_RUN=""
# set early: the k0s bootstrap runs before resolve_repo but writes its
# kubeconfig next to the scaffold (the invocation cwd)
INVOCATION_DIR="$(pwd)"

# TTY-gated colors (webi-style): only colorize when stdout AND stderr are
# terminals; captured or piped output stays plain and grep-able.
if [ -t 1 ] && [ -t 2 ]; then
  C_RESET="$(printf '\033[0m')"
  C_ERR="$(printf '\033[31m')"
  C_OK="$(printf '\033[32m')"
  C_DIM="$(printf '\033[2m')"
  C_BOLD="$(printf '\033[1m')"
  C_WARN="$(printf '\033[33m')"
else
  C_RESET=""
  C_ERR=""
  C_OK=""
  C_DIM=""
  C_BOLD=""
  C_WARN=""
fi

log() {
  printf '%s\n' "$*"
}

log_err() {
  printf '%s\n' "${C_ERR}$*${C_RESET}" >&2
}

log_ok() {
  printf '%s\n' "${C_OK}$*${C_RESET}"
}

log_dim() {
  printf '%s\n' "${C_DIM}$*${C_RESET}"
}

log_warn() {
  printf '%s\n' "${C_WARN}$*${C_RESET}"
}

fail() {
  log_err "# error: $*"
  exit 1
}

usage() {
  echo "usage: sh install.sh [--help] [--dry-run] --domain FQDN [--kubeconfig PATH] [--context NAME] [--repo URL] [--branch REF]" >&2
  exit 2
}

need_cmd() {
  command -v "$1" >/dev/null 2>&1 || fail "missing required command: $1"
}

cleanup() {
  # only remove what we actually created; must be non-empty
  if [ -n "$TMPDIR_RUN" ]; then
    rm -rf "$TMPDIR_RUN"
  fi
}

print_banner() {
  # 24-bit-color ASCII logo; TTY-gated so piped output stays clean
  if [ -t 1 ] && [ -t 2 ]; then
    printf '%b' "\
\e[49m              \e[38;2;0;0;0;49m▄▄▄▄▄\e[49m                                            \e[38;2;0;0;0;49m▄▄▄\e[48;2;0;0;0m \e[38;2;0;0;0;49m▄▄\e[49m           \e[m\n\
\e[49m              \e[48;2;0;0;0m     \e[49m                     \e[38;2;0;0;0;49m▄▄▄▄▄▄▄▄▄▄▄▄\e[49m          \e[48;2;0;0;0m   \e[49;38;2;0;0;0m▀▀\e[48;2;0;0;0m   \e[38;2;0;0;0;49m▄\e[49m         \e[m\n\
\e[49m       \e[38;2;0;0;0;49m▄▄\e[48;2;0;0;0m \e[49m    \e[48;2;0;0;0m     \e[49m    \e[48;2;0;0;0m \e[38;2;0;0;0;49m▄▄\e[49m           \e[38;2;0;0;0;49m▄\e[48;2;0;0;0m                \e[38;2;0;0;0;49m▄▄\e[49m        \e[49;38;2;0;0;0m▀\e[49m  \e[38;2;0;0;0;49m▄\e[48;2;0;0;0m   \e[49m         \e[m\n\
\e[49m     \e[38;2;0;0;0;49m▄\e[48;2;0;0;0m     \e[49m   \e[48;2;0;0;0m     \e[49m   \e[48;2;0;0;0m     \e[38;2;0;0;0;49m▄\e[49m       \e[38;2;0;0;0;49m▄\e[48;2;0;0;0m                    \e[49m          \e[38;2;0;0;0;49m▄\e[48;2;0;0;0m  \e[49;38;2;0;0;0m▀\e[49m          \e[m\n\
\e[49m   \e[38;2;0;0;0;49m▄\e[48;2;0;0;0m      \e[49;38;2;0;0;0m▀▀\e[49m  \e[48;2;0;0;0m     \e[49m  \e[49;38;2;0;0;0m▀▀\e[48;2;0;0;0m      \e[38;2;0;0;0;49m▄\e[49m     \e[48;2;0;0;0m      \e[49;38;2;0;0;0m▀\e[49m        \e[49;38;2;0;0;0m▀▀\e[48;2;0;0;0m   \e[49m         \e[38;2;0;0;0;49m▄\e[48;2;0;0;0m   \e[49;38;2;0;0;0m▀\e[49m           \e[m\n\
\e[49m  \e[48;2;0;0;0m      \e[49;38;2;0;0;0m▀\e[49m     \e[48;2;0;0;0m     \e[49m     \e[49;38;2;0;0;0m▀\e[48;2;0;0;0m      \e[49m    \e[48;2;0;0;0m      \e[49m                     \e[38;2;0;0;0;49m▄\e[48;2;0;0;0m    \e[38;2;0;0;0;49m▄▄▄▄\e[49m         \e[m\n\
\e[49m \e[48;2;0;0;0m      \e[49;38;2;0;0;0m▀\e[49m      \e[48;2;0;0;0m     \e[49m       \e[48;2;0;0;0m      \e[49m   \e[48;2;0;0;0m      \e[38;2;0;0;0;49m▄\e[49m                    \e[49;38;2;0;0;0m▀▀▀▀▀▀▀▀▀\e[49m         \e[m\n\
\e[49m \e[48;2;0;0;0m     \e[49;38;2;0;0;0m▀\e[49m                    \e[48;2;0;0;0m     \e[38;2;0;0;0;49m▄\e[49m  \e[49;38;2;0;0;0m▀\e[48;2;0;0;0m        \e[38;2;0;0;0;49m▄▄▄\e[49m                               \e[38;2;87;176;93;49m▄\e[38;2;96;175;96;49m▄\e[m\n\
\e[48;2;0;0;0m      \e[49m                     \e[48;2;0;0;0m      \e[49m    \e[49;38;2;0;0;0m▀\e[48;2;0;0;0m             \e[38;2;0;0;0;49m▄▄\e[49m                        \e[38;2;82;180;83;48;2;81;180;83m▄\e[48;2;82;180;85m \e[38;2;84;179;85;48;2;82;179;87m▄\e[m\n\
\e[48;2;0;0;0m      \e[49m                     \e[48;2;0;0;0m      \e[49m       \e[49;38;2;0;0;0m▀▀▀\e[48;2;0;0;0m           \e[38;2;0;0;0;49m▄\e[49m                       \e[49;38;2;87;176;93m▀\e[49m \e[m\n\
\e[49m \e[48;2;0;0;0m     \e[38;2;0;0;0;49m▄\e[49m                    \e[48;2;0;0;0m     \e[49;38;2;0;0;0m▀\e[49m             \e[49;38;2;0;0;0m▀▀▀\e[48;2;0;0;0m       \e[49m        \e[38;2;93;172;93;49m▄\e[38;2;87;176;89;49m▄\e[38;2;82;178;91;49m▄\e[38;2;84;178;91;49m▄\e[38;2;85;177;91;49m▄\e[38;2;83;179;85;49m▄\e[38;2;81;181;83;49m▄\e[38;2;80;182;78;49m▄\e[49m     \e[38;2;83;178;87;49m▄\e[38;2;82;179;87;49m▄▄\e[m\n\
\e[49m \e[48;2;0;0;0m      \e[38;2;0;0;0;49m▄\e[49m                  \e[48;2;0;0;0m      \e[49m                  \e[49;38;2;0;0;0m▀\e[48;2;0;0;0m      \e[49m      \e[49;38;2;92;172;94m▀\e[38;2;81;179;87;48;2;81;178;93m▄\e[49;38;2;75;181;90m▀\e[49;38;2;85;179;81m▀\e[49;38;2;85;178;81m▀\e[49;38;2;87;178;81m▀\e[49;38;2;90;175;89m▀\e[38;2;87;176;87;48;2;84;179;85m▄\e[38;2;84;178;87;48;2;85;178;87m▄\e[38;2;81;180;83;48;2;79;180;88m▄\e[49m    \e[38;2;85;178;87;48;2;84;178;87m▄▄▄\e[m\n\
\e[49m  \e[48;2;0;0;0m      \e[38;2;0;0;0;49m▄\e[49m               \e[38;2;0;0;0;49m▄\e[48;2;0;0;0m      \e[49m   \e[38;2;0;0;0;49m▄\e[48;2;0;0;0m \e[38;2;0;0;0;49m▄\e[49m              \e[48;2;0;0;0m      \e[49m              \e[48;2;82;179;87m  \e[38;2;85;177;85;48;2;85;177;83m▄\e[49m   \e[38;2;84;178;87;48;2;85;178;87m▄▄\e[48;2;82;179;87m \e[m\n\
\e[49m   \e[49;38;2;0;0;0m▀\e[48;2;0;0;0m      \e[38;2;0;0;0;49m▄▄\e[49m         \e[38;2;0;0;0;49m▄▄\e[48;2;0;0;0m      \e[49;38;2;0;0;0m▀\e[49m   \e[38;2;0;0;0;49m▄\e[48;2;0;0;0m     \e[38;2;0;0;0;49m▄▄\e[49m        \e[38;2;0;0;0;49m▄\e[48;2;0;0;0m      \e[49;38;2;0;0;0m▀\e[49m      \e[38;2;84;179;85;48;2;99;163;99m▄\e[38;2;84;178;87;48;2;85;178;82m▄\e[38;2;84;177;89;48;2;85;177;89m▄\e[38;2;89;174;93;48;2;85;177;89m▄\e[38;2;97;169;95;48;2;85;177;89m▄\e[38;2;103;167;95;48;2;85;177;89m▄\e[38;2;98;169;93;48;2;85;177;89m▄\e[38;2;93;170;105;48;2;84;178;89m▄\e[38;2;82;179;87;48;2;84;178;87m▄\e[48;2;82;179;86m \e[38;2;85;176;89;48;2;85;177;86m▄\e[49m   \e[38;2;84;178;87;48;2;83;178;87m▄\e[48;2;84;178;87m \e[38;2;85;178;87;48;2;84;178;87m▄\e[m\n\
\e[49m     \e[49;38;2;0;0;0m▀\e[48;2;0;0;0m         \e[38;2;0;0;0;49m▄▄▄\e[48;2;0;0;0m         \e[49;38;2;0;0;0m▀▀\e[49m    \e[49;38;2;0;0;0m▀\e[48;2;0;0;0m                     \e[49;38;2;0;0;0m▀\e[49m      \e[38;2;88;177;82;48;2;90;175;90m▄\e[48;2;84;179;85m \e[38;2;84;177;90;48;2;82;179;87m▄\e[49m     \e[38;2;92;168;92;49m▄\e[48;2;82;179;87m \e[48;2;82;179;86m \e[48;2;85;176;89m \e[49m   \e[48;2;85;178;87m   \e[m\n\
\e[49m       \e[49;38;2;0;0;0m▀▀\e[48;2;0;0;0m               \e[49;38;2;0;0;0m▀▀\e[49m          \e[49;38;2;0;0;0m▀\e[48;2;0;0;0m                \e[49;38;2;0;0;0m▀\e[49m        \e[49;38;2;88;176;82m▀\e[48;2;84;179;85m \e[38;2;82;178;90;48;2;82;179;83m▄\e[38;2;87;176;86;48;2;106;159;96m▄\e[38;2;78;181;86;49m▄\e[38;2;87;174;96;49m▄\e[38;2;79;179;94;49m▄\e[38;2;89;173;96;49m▄\e[38;2;85;177;89;48;2;87;176;89m▄\e[38;2;84;178;89;48;2;82;179;87m▄\e[48;2;82;179;86m \e[38;2;85;176;90;48;2;85;176;89m▄\e[49m   \e[48;2;85;178;87m  \e[38;2;81;180;87;48;2;82;179;87m▄\e[m\n\
\e[49m           \e[49;38;2;0;0;0m▀▀▀▀▀▀▀▀▀▀▀\e[49m                  \e[49;38;2;0;0;0m▀▀▀▀▀▀▀▀▀▀▀\e[49m            \e[49;38;2;85;156;85m▀\e[49;38;2;78;180;87m▀\e[49;38;2;84;177;94m▀\e[49;38;2;81;180;86m▀\e[49;38;2;84;179;83m▀\e[49;38;2;85;179;79m▀\e[49;38;2;77;182;82m▀\e[49m \e[49;38;2;85;177;87m▀\e[49;38;2;82;178;92m▀\e[49;38;2;85;173;105m▀\e[49m   \e[49;38;2;79;178;95m▀\e[49;38;2;81;178;97m▀\e[49;38;2;82;177;97m▀\e[m\n\
\e[49m                                                                                \e[m\n\
\e[49m                                                                                \e[m\n\
\e[49m                                                                                \e[m\n"
  fi
}

# ---------------------------------------------------------------------------
# Dependency bootstrap.
#
# Missing tools are installed as official static binaries into
# ~/.local/bin (on PATH if possible) - kubectl and helm ship static
# binaries; git has no canonical static build, so it falls back to the
# distro package manager (no sudo available: fail with instructions).
# Checksums verified where upstream publishes them (kubectl, helm).
#
# If no cluster is reachable (also when a kubeconfig exists but its
# context is unreachable), a k0s single-node cluster is bootstrapped
# (official k0s binary, systemd unit, kubeconfig written to
# <cwd>/k0s-kubeconfig and exported as
# KUBECONFIG for this run and the printed next steps).
# ---------------------------------------------------------------------------
ensure_local_bin() {
  if [ -z "$DEP_BIN_DIR" ]; then
    DEP_BIN_DIR="${DEP_BIN_DIR_OVERRIDE:-$HOME/.local/bin}"
    mkdir -p "$DEP_BIN_DIR"
    case ":$PATH:" in
      *":$DEP_BIN_DIR:"*) ;;
      *) PATH="$DEP_BIN_DIR:$PATH" ;;
    esac
  fi
}

arch_tag() {
  case "$(uname -m)" in
    x86_64) echo amd64 ;;
    aarch64|arm64) echo arm64 ;;
    *) fail "unsupported architecture: $(uname -m)" ;;
  esac
}

verify_sha256() {
  # verify_sha256 <expected-hex> <file> - compute with openssl (portable,
  # GNU sha256sum is absent on macOS) and string-compare. NOTE: sha256sum
  # -c style checking on stdin does NOT work with openssl dgst.
  local ACTUAL
  ACTUAL="$(openssl dgst -sha256 -r "$2" 2>/dev/null | cut -d' ' -f1)" \
    || fail "cannot hash $2"
  [ "$ACTUAL" = "$1" ] || fail "checksum mismatch for $2 - refusing to install"
}

check_platform() {
  # sets PLATFORM; an env-preset PLATFORM is honored only for the two
  # supported values (PLATFORM=darwin doubles as a test hook for the
  # docker path on Linux); anything else is detected from uname
  case "${PLATFORM:-}" in
    linux|darwin) return 0 ;;
  esac
  case "$(uname -s)" in
    Linux)  PLATFORM=linux ;;
    Darwin) PLATFORM=darwin ;;
    *) fail "unsupported platform: $(uname -s)" ;;
  esac
}

dl() {
  # dl url dest - curl with progress hidden, failures fatal
  $CURL -fsSL --retry 3 --max-time 300 "$1" -o "$2" \
    || fail "download failed: $1"
}

install_kubectl() {
  log "# installing kubectl -> $DEP_BIN_DIR/kubectl"
  local VER ARCH SUM
  VER="$($CURL -fsSL --max-time 30 https://dl.k8s.io/release/stable.txt)" \
    || fail "could not determine latest kubectl version"
  ARCH="$(arch_tag)"
  dl "https://dl.k8s.io/release/${VER}/bin/${PLATFORM}/${ARCH}/kubectl" "$DEP_BIN_DIR/kubectl"
  SUM="$($CURL -fsSL --max-time 30 "https://dl.k8s.io/release/${VER}/bin/${PLATFORM}/${ARCH}/kubectl.sha256")" \
    || fail "could not fetch kubectl checksum"
  verify_sha256 "$SUM" "$DEP_BIN_DIR/kubectl"
  chmod +x "$DEP_BIN_DIR/kubectl"
  DEP_INSTALLED="$DEP_INSTALLED kubectl@$VER"
}

install_helm() {
  log "# installing helm -> $DEP_BIN_DIR/helm"
  local VER ARCH URL SUM
  VER="$($CURL -fsSL --max-time 30 https://api.github.com/repos/helm/helm/releases/latest \
    | sed -n 's/.*"tag_name": *"\([^"]*\)".*/\1/p' | head -1)"
  [ -n "$VER" ] || fail "could not determine latest helm version"
  ARCH="$(arch_tag)"
  URL="https://get.helm.sh/helm-${VER}-${PLATFORM}-${ARCH}.tar.gz"
  dl "$URL" "$TMPDIR_RUN/helm.tgz"
  SUM="$($CURL -fsSL --max-time 30 "${URL}.sha256sum" | cut -d' ' -f1)" \
    || fail "could not fetch helm checksum"
  verify_sha256 "$SUM" "$TMPDIR_RUN/helm.tgz"
  tar -xzf "$TMPDIR_RUN/helm.tgz" -C "$TMPDIR_RUN"
  mv "$TMPDIR_RUN/${PLATFORM}-${ARCH}/helm" "$DEP_BIN_DIR/helm"
  chmod +x "$DEP_BIN_DIR/helm"
  DEP_INSTALLED="$DEP_INSTALLED helm@$VER"
}

install_git_pkg() {
  # git: no canonical static build - distro package manager fallback
  log "# installing git via the system package manager"
  if command -v apt-get >/dev/null 2>&1; then
    sudo apt-get update -qq && sudo apt-get install -y -qq git \
      || fail "apt-get install git failed"
  elif command -v dnf >/dev/null 2>&1; then
    sudo dnf install -y -q git || fail "dnf install git failed"
  elif command -v yum >/dev/null 2>&1; then
    sudo yum install -y -q git || fail "yum install git failed"
  elif command -v apk >/dev/null 2>&1; then
    sudo apk add --no-cache git || fail "apk add git failed"
  elif command -v zypper >/dev/null 2>&1; then
    sudo zypper --non-interactive install git || fail "zypper install git failed"
  elif command -v pacman >/dev/null 2>&1; then
    sudo pacman -S --noconfirm --needed git || fail "pacman install git failed"
  elif command -v brew >/dev/null 2>&1; then
    brew install git || fail "brew install git failed"
  else
    fail "git is missing and no supported package manager found (apt/dnf/yum/apk/zypper/pacman/brew) - install git manually"
  fi
  DEP_INSTALLED="$DEP_INSTALLED git"
}

install_openssl_pkg() {
  if command -v openssl >/dev/null 2>&1; then
    return 0
  fi
  log "# installing openssl via the system package manager"
  if command -v apt-get >/dev/null 2>&1; then
    sudo apt-get install -y -qq openssl || fail "apt-get install openssl failed"
  elif command -v dnf >/dev/null 2>&1; then
    sudo dnf install -y -q openssl || fail "dnf install openssl failed"
  elif command -v apk >/dev/null 2>&1; then
    sudo apk add --no-cache openssl || fail "apk add openssl failed"
  elif command -v brew >/dev/null 2>&1; then
    brew install openssl || fail "brew install openssl failed"
  else
    fail "openssl is missing and no supported package manager found - install openssl manually"
  fi
  DEP_INSTALLED="$DEP_INSTALLED openssl"
}

install_curl() {
  if command -v curl >/dev/null 2>&1; then
    CURL="curl"
    return 0
  fi
  # curl is the bootstrap tool itself; install via the package manager.
  # No wget fallback: $CURL call sites use curl-only flags (-fsSL,
  # --max-time, -o), so a wget CURL produced garbage downloads.
  if command -v apt-get >/dev/null 2>&1; then
    sudo apt-get install -y -qq curl || fail "apt-get install curl failed"
  elif command -v dnf >/dev/null 2>&1; then
    sudo dnf install -y -q curl || fail "dnf install curl failed"
  elif command -v yum >/dev/null 2>&1; then
    sudo yum install -y -q curl || fail "yum install curl failed"
  elif command -v apk >/dev/null 2>&1; then
    sudo apk add --no-cache curl || fail "apk add curl failed"
  elif command -v zypper >/dev/null 2>&1; then
    sudo zypper --non-interactive install curl || fail "zypper install curl failed"
  elif command -v pacman >/dev/null 2>&1; then
    sudo pacman -S --noconfirm --needed curl || fail "pacman install curl failed"
  elif command -v brew >/dev/null 2>&1; then
    brew install curl || fail "brew install curl failed"
  else
    fail "curl is missing and no supported package manager found (apt/dnf/yum/apk/zypper/pacman/brew) - install curl manually"
  fi
  CURL="curl"
}

bootstrap_dependencies() {
  install_curl
  ensure_local_bin
  command -v kubectl >/dev/null 2>&1 || install_kubectl
  if [ "$DRY_RUN" = 0 ]; then
    command -v helm >/dev/null 2>&1 || install_helm
    # interim mode commits the scaffold locally (external-repo mode never runs git)
    if [ -z "$GITOPS_REPO" ]; then
      command -v git >/dev/null 2>&1 || install_git_pkg
    fi
  fi
  command -v openssl >/dev/null 2>&1 || install_openssl_pkg
  log_dim "# tools: kubectl=$(command -v kubectl) helm=$(command -v helm 2>/dev/null || echo MISSING) git=$(command -v git 2>/dev/null || echo MISSING) openssl=$(command -v openssl)"
}

# --- k0s single-node bootstrap ----------------------------------------------
# No cluster reachable and no usable kubeconfig: install k0s single-node
# (controller+worker in one process) as a systemd service, wait for the
# node to go Ready, and export the admin kubeconfig for the rest of the
# run. Requires root (directly or via sudo) and systemd.
install_k0s() {
  local ARCH URL SUM
  log "# no cluster reachable and no kubeconfig - bootstrapping k0s single-node"
  [ "$(uname -s)" = Linux ] || fail "k0s bootstrap requires Linux"
  command -v systemctl >/dev/null 2>&1 || fail "k0s bootstrap requires systemd"
  command -v sudo >/dev/null 2>&1 || [ "$(id -u)" = 0 ] \
    || fail "k0s bootstrap requires root (sudo not found)"
  ARCH="$(arch_tag)"
  VER="$($CURL -fsSL --max-time 30 https://api.github.com/repos/k0sproject/k0s/releases/latest \
    | sed -n 's/.*"tag_name": *"\([^"]*\)".*/\1/p' | head -1)"
  [ -n "$VER" ] || fail "could not determine latest k0s version"
  case "$VER" in
    v*) ;;
    *) VER="v$VER" ;;
  esac
  URL="https://github.com/k0sproject/k0s/releases/download/${VER}/k0s-${VER}-${ARCH}"
  log "# installing k0s ${VER} -> /usr/local/bin/k0s"
  dl "$URL" "$TMPDIR_RUN/k0s"
  chmod +x "$TMPDIR_RUN/k0s"
  if [ "$(id -u)" = 0 ]; then
    mv "$TMPDIR_RUN/k0s" /usr/local/bin/k0s
  else
    sudo mv "$TMPDIR_RUN/k0s" /usr/local/bin/k0s
  fi
  log "# installing k0s single-node (controller + worker)"
  # k0s's bundled metrics-server (aggregated APIService) breaks the
  # apiserver's protobuf /openapi/v2 with a permanent 503, which wedges
  # ArgoCD's cluster cache in "the server is currently unable to handle
  # the request". Nothing in the os2ai install consumes metrics APIs.
  # A previous run may already have installed the service ("Init already
  # exists: /etc/systemd/system/k0scontroller.service") or be running
  # ("Error: already running") - both are fine, wait_node_ready below
  # is the real gate. But a service file WITHOUT an initialized control
  # plane (e.g. k0s reset kept the service file) produces a dead start
  # and no PKI - detect that and reset the stale unit first.
  if [ "$(id -u)" = 0 ]; then
    SUDO=""
  else
    SUDO="sudo"
  fi
  if [ -f /etc/systemd/system/k0scontroller.service ] \
     && ! sudo test -s /var/lib/k0s/pki/admin.crt; then
    log "# stale k0s service without initialized control plane - resetting"
    $SUDO k0s stop 2>/dev/null || true
    $SUDO k0s reset 2>/dev/null || true
  fi
  $SUDO k0s install controller --single --disable-components=metrics-server || true
  $SUDO k0s start || true
  # kubeconfig: write next to the scaffold so it survives the run
  K0S_KUBECONFIG="$INVOCATION_DIR/k0s-kubeconfig"
  log "# writing admin kubeconfig to $K0S_KUBECONFIG"
  # `k0s start` returns before the control plane has initialized its
  # PKI; `kubeconfig admin` fails with 'admin PKI file ... not found'
  # until then. Wait for it (first init can take a couple of minutes).
  log "# waiting for k0s control plane PKI..."
  i=0
  while [ "$i" -lt 24 ]; do
    if sudo test -s /var/lib/k0s/pki/admin.crt 2>/dev/null; then
      break
    fi
    sleep 5
    i=$((i + 1))
  done
  [ "$i" -lt 24 ] || fail "k0s control plane PKI did not appear in 2 minutes - check: sudo k0s status; journalctl -u k0scontroller -e"
  if [ "$(id -u)" = 0 ]; then
    k0s kubeconfig admin > "$K0S_KUBECONFIG"
  else
    sudo k0s kubeconfig admin > "$K0S_KUBECONFIG"
    sudo chown "$(id -u):$(id -g)" "$K0S_KUBECONFIG"
  fi
  [ -s "$K0S_KUBECONFIG" ] || fail "k0s wrote no admin kubeconfig - control plane not initialized (check: sudo k0s status; journalctl -u k0scontroller -e)"
  export KUBECONFIG="$K0S_KUBECONFIG"
  # rebuild KUBECTL so it picks up the new KUBECONFIG (no --kubeconfig
  # flag was given, otherwise we would not be here)
  KUBECTL="kubectl"
  wait_node_ready
  log_ok "# k0s cluster is up (node Ready)"
  DEP_INSTALLED="$DEP_INSTALLED k0s@$VER"
  # os2ai installs workloads cluster-wide; single-node k0s runs them
  # fine, but tainted control-plane planes would not - single-node
  # k0s ships untainted, nothing to do.
}

# wait_node_ready - poll until the first node reports Ready (uses $KUBECTL);
# shared by install_k0s and install_k0s_docker
wait_node_ready() {
  log "# waiting for node Ready (up to 5 minutes)..."
  local i=0
  while [ $i -lt 60 ]; do
    if $KUBECTL get nodes -o jsonpath='{.items[0].status.conditions[?(@.type=="Ready")].status}' 2>/dev/null | grep -q True; then
      break
    fi
    sleep 5
    i=$((i + 1))
  done
  [ $i -lt 60 ] || fail "k0s node did not become Ready in 5 minutes - check the k0s logs (docker path: docker logs k0s-controller; systemd: journalctl -u k0scontroller -e)"
}

# ensure_docker_macos - macOS prerequisite for k0s-in-docker: reach a
# running docker daemon, otherwise install docker CLI + colima via brew.
ensure_docker_macos() {
  if docker info >/dev/null 2>&1; then
    return 0
  fi
  if command -v docker >/dev/null 2>&1; then
    fail "docker is installed but the daemon is not running - start Docker Desktop or run: colima start"
  fi
  if ! command -v brew >/dev/null 2>&1; then
    fail "docker is missing and Homebrew is not installed - install Docker Desktop (https://docs.docker.com/get-docker/) or Homebrew (https://brew.sh) and re-run"
  fi
  log "# installing docker CLI + colima via Homebrew"
  brew install docker colima || fail "brew install docker colima failed"
  log "# starting colima (docker VM)"
  colima start || fail "colima start failed - run: colima start -v and check colima logs"
  local i=0
  while [ $i -lt 24 ]; do
    if docker info >/dev/null 2>&1; then
      break
    fi
    sleep 5
    i=$((i + 1))
  done
  [ $i -lt 24 ] || fail "colima did not start - run: colima start -v and check colima logs"
  log_ok "# docker daemon is up"
}

# install_k0s_docker - macOS path: k0s controller+worker in one privileged
# container (official k0s-in-docker mode), then extract the admin kubeconfig
# and rewrite the server URL to localhost.
install_k0s_docker() {
  log "# no cluster reachable and no kubeconfig - bootstrapping k0s in docker (macOS)"
  ensure_docker_macos
  local K0S_VER K0S_TAG
  K0S_VER="$($CURL -fsSL --max-time 30 https://api.github.com/repos/k0sproject/k0s/releases/latest \
    | sed -n 's/.*"tag_name": *"\([^"]*\)".*/\1/p' | head -1)"
  [ -n "$K0S_VER" ] || fail "could not determine latest k0s version"
  case "$K0S_VER" in
    v*) ;;
    *) K0S_VER="v$K0S_VER" ;;
  esac
  # docker tags use a dash instead of '+': v1.37.3+k0s.0 -> v1.37.3-k0s.0
  K0S_TAG="${K0S_VER//+/-}"
  # guard against the tag scheme changing (dash -> plus or otherwise)
  docker manifest inspect "docker.io/k0sproject/k0s:${K0S_TAG}" >/dev/null 2>&1 \
    || fail "docker image docker.io/k0sproject/k0s:${K0S_TAG} not found - check the k0s docker tag scheme"
  # idempotent re-run: reuse a healthy container
  if [ "$(docker inspect -f '{{.State.Running}}' k0s-controller 2>/dev/null)" = "true" ]; then
    log "# k0s container already running - reusing it"
  else
    docker rm -f k0s-controller >/dev/null 2>&1 || true
    log "# starting k0s ${K0S_VER} in a privileged container (k0s-controller)"
    # --single implies --enable-worker AND untaints the node (plain
    # --enable-worker leaves node-role.kubernetes.io/control-plane
    # NoSchedule, which blocks every workload pod on the single node)
    docker run -d --name k0s-controller --hostname k0s-controller \
      -v /var/lib/k0s -v /var/log/pods \
      --tmpfs /run \
      --privileged \
      -p 6443:6443 \
      "docker.io/k0sproject/k0s:${K0S_TAG}" \
      k0s controller --single --disable-components=metrics-server \
      || fail "docker run k0s-controller failed - check: docker logs k0s-controller"
  fi
  # wait for k0s inside the container (up to 5 minutes)
  log "# waiting for k0s to come up in the container (up to 5 minutes)..."
  local i=0
  while [ $i -lt 60 ]; do
    if docker exec k0s-controller k0s status >/dev/null 2>&1; then
      break
    fi
    sleep 5
    i=$((i + 1))
  done
  [ $i -lt 60 ] || fail "k0s container did not become ready in 5 minutes - check: docker logs k0s-controller"
  # k0s's bundled metrics-server (aggregated APIService) breaks the
  # apiserver's protobuf /openapi/v2 with a permanent 503, which wedges
  # ArgoCD's cluster cache in "the server is currently unable to handle
  # the request". Nothing in the os2ai install consumes metrics APIs,
  # so the container starts with --disable-components=metrics-server.
  log "# k0s started without metrics-server (its protobuf /openapi/v2 503 wedges ArgoCD)"
  # kubeconfig: write next to the scaffold so it survives the run
  K0S_KUBECONFIG="$INVOCATION_DIR/k0s-kubeconfig"
  log "# writing admin kubeconfig to $K0S_KUBECONFIG"
  docker exec k0s-controller k0s kubeconfig admin > "$K0S_KUBECONFIG" \
    || fail "could not extract kubeconfig from k0s-controller"
  # the container-internal server URL is not reachable from the host;
  # rewrite it to localhost (temp-file sed, no sed -i)
  sed "s|https://[^:]*:6443|https://localhost:6443|" \
    "$K0S_KUBECONFIG" > "$K0S_KUBECONFIG.tmp" \
    && mv "$K0S_KUBECONFIG.tmp" "$K0S_KUBECONFIG"
  export KUBECONFIG="$K0S_KUBECONFIG"
  KUBECTL="kubectl"
  wait_node_ready
  log_ok "# k0s cluster is up (node Ready)"
  DEP_INSTALLED="$DEP_INSTALLED k0s-docker@$K0S_VER"
  K0S_DOCKER=1
}

parse_args() {
  while [ $# -gt 0 ]; do
    case "$1" in
      --help|-h)
        printf '%s\n' "usage: sh install.sh ${C_BOLD}[--help]${C_RESET} [--dry-run] --domain FQDN [--gitops-repo URL] [--gitops-path PATH] [--app-repo URL] [--app-revision REF] [--kubeconfig PATH] [--context NAME] [--repo URL] [--branch REF]"
        printf '\n'
        printf '%s\n' "Install os2ai onto the cluster of the current kubectl context."
        printf '%s\n' "Scaffolds the per-cluster os2ai-gitops chart into ./${C_DIM}os2ai-gitops${C_RESET}/, applies it,"
        printf '%s\n' "and hands over to ArgoCD. Commit+push the scaffold to YOUR repo and it"
        printf '%s\n' "becomes the source of truth."
        printf '\n'
        printf '%s\n' "  ${C_OK}--domain FQDN${C_RESET}        cluster domain, e.g. ai.example.com (required)"
        printf '%s\n' "  ${C_OK}--gitops-repo URL${C_RESET}    repo the root Application should track (optional;"
        printf '%s\n' "                                without it a temporary in-cluster git server hosts"
        printf '%s\n' "                                the gitops chart until you hand over by re-running"
        printf '%s\n' "                                with --gitops-repo)"
        printf '%s\n' "  ${C_OK}--gitops-path PATH${C_RESET}   subdir in cwd to scaffold into (default os2ai-gitops)"
        printf '%s\n' "  ${C_OK}--app-repo URL${C_RESET}       repo holding the app charts (default os2ai/helm-deployments)"
        printf '%s\n' "  ${C_OK}--app-revision REF${C_RESET}   app charts ref to track (default HEAD)"
        printf '%s\n' "  ${C_OK}--revision REF${C_RESET}       alias: sets both targetRevision and app-revision"
        printf '%s\n' "  ${C_OK}--dry-run${C_RESET}           print the plan; touch nothing"
        printf '%s\n' "  ${C_OK}--kubeconfig PATH${C_RESET}   use PATH instead of KUBECONFIG/current context"
        printf '%s\n' "  ${C_OK}--context NAME${C_RESET}      use a specific context from the kubeconfig"
        printf '%s\n' "  ${C_OK}--repo URL${C_RESET}          clone the installer's repo from URL"
        printf '%s\n' "  ${C_OK}--branch REF${C_RESET}        install from REF (default HEAD)"
        printf '%s\n' "                               (env: OS2AI_DOMAIN, OS2AI_GITOPS_REPO, OS2AI_GITOPS_PATH,"
        printf '%s\n' "                                OS2AI_APP_REPO, OS2AI_APP_REVISION, OS2AI_REPO_URL, OS2AI_REPO_REF)"
        exit 0
        ;;
      --dry-run)
        DRY_RUN=1
        log "# dry-run: nothing will be applied"
        ;;
      --kubeconfig)
        [ $# -ge 2 ] || usage
        shift
        # resolve before any cd: kubectl would resolve a relative path
        # against the script's cwd after we cd to the repo root.
        # POSIX (no realpath): join the physical dir with the base name.
        KUBECTL="kubectl --kubeconfig $(cd "$(dirname "$1")" && pwd)/$(basename "$1")"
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
      --domain)
        [ $# -ge 2 ] || usage
        shift
        DOMAIN="$1"
        ;;
      --revision)
        [ $# -ge 2 ] || usage
        shift
        TARGET_REVISION="$1"
        APP_REVISION="$1"
        ;;
      --gitops-repo)
        [ $# -ge 2 ] || usage
        shift
        GITOPS_REPO="$1"
        ;;
      --gitops-path)
        [ $# -ge 2 ] || usage
        shift
        GITOPS_PATH="$1"
        ;;
      --app-repo)
        [ $# -ge 2 ] || usage
        shift
        APP_REPO="$1"
        ;;
      --app-revision)
        [ $# -ge 2 ] || usage
        shift
        APP_REVISION="$1"
        ;;
      *)
        echo "unknown argument: $1" >&2
        usage
        ;;
    esac
    shift
  done
}

check_cluster() {
  log "# kubectl: $KUBECTL"
  if ! $KUBECTL cluster-info >/dev/null 2>&1; then
    log_err "# error: cluster unreachable with: $KUBECTL"
    # context to help diagnose: client version, current context, env hints
    $KUBECTL version --client 2>/dev/null | head -2 | sed 's/^/#   kubectl: /' || true
    $KUBECTL config current-context 2>/dev/null | sed 's/^/#   context: /' || true
    if [ -n "${KUBECONFIG:-}" ]; then
      log_err "#   KUBECONFIG is set to: $KUBECONFIG"
    fi
    if [ -n "${KUBERNETES_SERVICE_HOST:-}" ]; then
      log_err "#   running inside a pod (KUBERNETES_SERVICE_HOST is set)"
    fi
    log_err "#   check: kubeconfig exists, cluster API reachable (vpn/proxy?), context valid"
    exit 1
  fi
  # name the cluster: context name, falling back to the API server URL
  CLUSTER_NAME="$($KUBECTL config current-context 2>/dev/null || true)"
  if [ -z "$CLUSTER_NAME" ]; then
    CLUSTER_NAME="$($KUBECTL config view --minify -o jsonpath='{.clusters[0].cluster.server}' 2>/dev/null || true)"
  fi
  if [ -n "$CLUSTER_NAME" ]; then
    log_ok "# cluster reachable: $CLUSTER_NAME"
  else
    log_ok "# cluster reachable (context and server unknown)"
  fi
}

ensure_argocd_ns() {
  [ "$DRY_RUN" = 0 ] || return 0
  $KUBECTL create namespace argo-cd --dry-run=client -o yaml | $KUBECTL apply -f -
}

# ensure_local_storage - bootstrap clusters (k0s single-node) ship no
# StorageClass, so ANY chart PVC without an explicit storageClassName
# (loki, tempo, ...) would never bind. When the cluster has no
# StorageClass, provide a hostPath-backed default one plus a PV pool.
# Real clusters ship a default StorageClass and need nothing.
ensure_local_storage() {
  [ "$DRY_RUN" = 0 ] || return 0
  [ "$($KUBECTL get storageclass -o name 2>/dev/null | wc -l)" != 0 ] && return 0
  log "# no StorageClass in the cluster - creating hostPath default (single-node bootstrap)"
  # PV pool: several workloads want 10Gi-ish RWO volumes; hostPath
  # volumes bind 1:1, so pre-create a pool sized for the stack.
  PV_MANIFESTS=""
  i=1
  while [ "$i" -le 6 ]; do
    PV_MANIFESTS="$PV_MANIFESTS
---
apiVersion: v1
kind: PersistentVolume
metadata:
  name: bootstrap-hostpath-pv$i
  annotations:
    # default binder picks any PV matching the PVC; labels not required
spec:
  capacity:
    storage: 10Gi
  accessModes: [ReadWriteOnce]
  persistentVolumeReclaimPolicy: Delete
  storageClassName: bootstrap-hostpath
  hostPath:
    path: /var/lib/bootstrap-pv/pv$i
    type: DirectoryOrCreate"
    i=$((i + 1))
  done
  printf '%s\n' "apiVersion: storage.k8s.io/v1
kind: StorageClass
metadata:
  name: bootstrap-hostpath
  annotations:
    storageclass.kubernetes.io/is-default-class: \"true\"
provisioner: kubernetes.io/no-provisioner
volumeBindingMode: WaitForFirstConsumer
reclaimPolicy: Delete$PV_MANIFESTS" | apply "bootstrap-storage"
}

resolve_repo() {
  # remember where the user invoked us: the scaffold must land in THEIR
  # cwd, not wherever the script cd's to find the charts
  INVOCATION_DIR="$(pwd)"
  if [ "$SELF_HOSTED" = 1 ]; then
    need_cmd git
    need_cmd mktemp
    TMPDIR_RUN="$(mktemp -d)"
    cd "$TMPDIR_RUN"
    log "# cloning ${REPO_URL} (${REPO_REF:-HEAD})..."
    # clone to a .part dir and rename atomically on success, so an
    # interrupted clone never leaves a partial tree behind (webi pattern)
    rm -rf helm-deployments helm-deployments.part
    if ! git clone --depth 1 ${REPO_REF:+"--branch" "$REPO_REF"} "$REPO_URL" helm-deployments.part >/dev/null 2>&1; then
      rm -rf helm-deployments.part
      fail "git clone failed. Is git installed and the repo reachable?"
    fi
    mv helm-deployments.part helm-deployments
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
    # repo root is the script's directory (install.sh sits at repo root)
    cd "$(dirname "$SCRIPT_PATH")"
  fi
  REPO_DIR="$(pwd)"
}

apply() {
  if [ "$DRY_RUN" = 1 ]; then
    return 0
  fi
  log "# kubectl apply -f - <<< $1"
  awk 'BEGIN{RS="---\n"} NF>0 {printf "%s---\n", $0}' | $KUBECTL apply --validate=false -f -
}

# ---------------------------------------------------------------------------
# Secrets the child charts consume but nothing generates.
#
# CNPG does not mint role passwords (cloudnative-pg#3788), so the CNPG role
# secrets are generated here. Three keys are SHARED between charts and are
# generated once, then mirrored (doc-ingestion->openwebui, vllm->openwebui,
# litellm->search-agent). External credentials (OPENAI keys, S3, Staan) stay
# stubbed/manual - see README.md.
#
# Create-if-absent everywhere: re-running install.sh never rotates an
# existing secret, and mirrors only fill keys that are absent in
# openwebui-secrets (a manually-set value is never clobbered).
#
# In dry-run mode nothing is written: existence probes are read-only
# `get secret` calls, and anything that would be created is collected
# into PLAN_NS / PLAN_SECRETS and reported by print_plan().
# ---------------------------------------------------------------------------

ensure_ns() {
  # plan_ns in dry-run mode: never touch the cluster
  if [ "$DRY_RUN" = 1 ]; then
    plan_ns "$1"
    return 0
  fi
  $KUBECTL create namespace "$1" --dry-run=client -o yaml | $KUBECTL apply -f -
}

plan_ns() {
  case " $PLAN_NS " in
    *" $1 "*) return 0 ;;
  esac
  PLAN_NS="$PLAN_NS $1"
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

plan_secret() {
  # plan_secret ns name [note]
  if [ -n "$PLAN_SECRETS" ]; then
    PLAN_SECRETS="$PLAN_SECRETS
$1/$2${3:+ ($3)}"
  else
    PLAN_SECRETS="$1/$2${3:+ ($3)}"
  fi
}

gen_secret() {
  # gen_secret ns name key=value ...  - skip silently if secret exists
  ns=$1
  name=$2
  if secret_exists "$ns" "$name"; then
    return 0
  fi
  if [ "$DRY_RUN" = 1 ]; then
    plan_secret "$ns" "$name"
    return 0
  fi
  log_ok "# generating secret $ns/$name"
  apply_secret "$@"
  SECRETS_APPLIED=$((SECRETS_APPLIED + 1))
}

# ---------------------------------------------------------------------------
# Pre-provision namespaces that charts WATCH but nothing creates.
#
# keycloak-operator hard-watches adgangskomponent (watchNamespaces in
# applications/keycloak-operator/values.yaml) and renders its RBAC there;
# no chart ever creates that namespace (the adgangskomponent app is
# wave 2, automated:false - too late for the wave-0 operator). Extract
# watchNamespaces from the chart's values so script and chart can't drift.
# ---------------------------------------------------------------------------
provision_watch_namespaces() {
  cd "$REPO_DIR"
  WATCHED_NS="$(awk '/watchNamespaces:/{f=1;next} f&&/^[[:space:]]*-/ {gsub(/[[:space:]-]/,"",$0); print; next} f&&/^[^[:space:]]/ {exit}' applications/keycloak-operator/values.yaml)"
  for ns in $WATCHED_NS; do
    ensure_ns "$ns"
  done
  cd "$INVOCATION_DIR"
}

generate_secrets() {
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
  if ! secret_exists openwebui openwebui-secrets; then
    if [ "$DRY_RUN" = 1 ]; then
      plan_secret openwebui openwebui-secrets "generated once, then shared keys mirrored in"
    else
      log_ok "# generating secret openwebui/openwebui-secrets"
      apply_secret openwebui openwebui-secrets \
        "WEBUI_SECRET_KEY=$(rand)" \
        "WEBUI_ADMIN_PASSWORD=$(rand)" \
        OPENAI_API_KEY=sk-dummy
      SECRETS_APPLIED=$((SECRETS_APPLIED + 1))
    fi
  fi

  # --- shared key: doc-ingestion API key -> openwebui EXTERNAL_DOCUMENT_LOADER
  ensure_ns doc-ingestion
  if ! secret_exists doc-ingestion secrets; then
    if [ "$DRY_RUN" = 1 ]; then
      plan_secret doc-ingestion secrets "API key shared with openwebui"
    else
      log_ok "# generating secret doc-ingestion/secrets (API key shared with openwebui)"
      LOADER_KEY="$(rand)"
      apply_secret doc-ingestion secrets "API_KEY=$LOADER_KEY"
      SECRETS_APPLIED=$((SECRETS_APPLIED + 1))
      if secret_exists openwebui openwebui-secrets \
         && key_absent openwebui openwebui-secrets EXTERNAL_DOCUMENT_LOADER_API_KEY; then
        $KUBECTL -n openwebui patch secret openwebui-secrets \
          -p "{\"stringData\":{\"EXTERNAL_DOCUMENT_LOADER_API_KEY\":\"$LOADER_KEY\"}}"
      fi
    fi
  fi

  # --- shared key: vllm API key -> openwebui RAG_OPENAI_API_KEY --------------
  ensure_ns vllm
  if ! secret_exists vllm vllm-secret; then
    if [ "$DRY_RUN" = 1 ]; then
      plan_secret vllm vllm-secret "API key shared with openwebui RAG"
    else
      log_ok "# generating secret vllm/vllm-secret (API key shared with openwebui RAG)"
      VLLM_KEY="$(rand)"
      apply_secret vllm vllm-secret "KEY=$VLLM_KEY"
      SECRETS_APPLIED=$((SECRETS_APPLIED + 1))
      if secret_exists openwebui openwebui-secrets \
         && key_absent openwebui openwebui-secrets RAG_OPENAI_API_KEY; then
        $KUBECTL -n openwebui patch secret openwebui-secrets \
          -p "{\"stringData\":{\"RAG_OPENAI_API_KEY\":\"$VLLM_KEY\"}}"
      fi
    fi
  fi

  # --- shared key: litellm master key -> search-agent LLM key ----------------
  ensure_ns search-agent
  if ! secret_exists search-agent search-agent-secret; then
    if [ "$DRY_RUN" = 1 ]; then
      plan_secret search-agent search-agent-secret "LLM key copied from litellm-secrets"
    else
      if secret_exists litellm litellm-secrets; then
        log_ok "# generating secret search-agent/search-agent-secret (LLM key from litellm-secrets)"
        LLM_KEY="$($KUBECTL -n litellm get secret litellm-secrets -o jsonpath='{.data.PROXY_MASTER_KEY}' | base64 -d 2>/dev/null || base64 -D)"
        apply_secret search-agent search-agent-secret \
          SEARCH_AGENT_STAAN_API_KEY=dummy \
          "SEARCH_AGENT_LLM_API_KEY=$LLM_KEY"
      else
        log_ok "# generating secret search-agent/search-agent-secret (stub; litellm-secrets not found yet - re-run install.sh after litellm syncs)"
        apply_secret search-agent search-agent-secret \
          SEARCH_AGENT_STAAN_API_KEY=dummy \
          SEARCH_AGENT_LLM_API_KEY=sk-dummy
      fi
      SECRETS_APPLIED=$((SECRETS_APPLIED + 1))
    fi
  fi
}

# ---------------------------------------------------------------------------
# Scaffold the os2ai-gitops chart.
#
# The per-cluster definition should be owned by the cluster's operator,
# not buried in the installer's monorepo. install.sh writes a complete
# os2ai-gitops chart (Chart.yaml, AppProject + root Application, values
# with domain/revision baked in) into ./os2ai-gitops/ (or GITOPS_PATH).
# The root Application has a SINGLE source: that repo+path — no more
# two-source $gitops indirection, no install-time template overrides.
# The user never needs to run git to get a working install: in interim
# mode (no --gitops-repo) the installer commits the scaffold and pushes
# it to the in-cluster git server itself; with --gitops-repo the user
# commits+pushes and ArgoCD tracks that repo.
# ---------------------------------------------------------------------------
# write_app_yaml - (re)write the scaffolded os2ai Application manifest
# from the current run's args. Called on fresh scaffolds and on
# existing ones (so a rerun with e.g. --app-revision updates the
# deployed Application instead of leaving a stale targetRevision).
write_app_yaml() {
  # portable replace: GNU sed -i needs no suffix, BSD sed needs -i ''
  # - do it as write-temp-then-mv instead
  sed "s|APP_REPO_VALUE|$APP_REPO|; s|APP_REVISION_VALUE|$APP_REVISION|; s|DOMAIN_VALUE|$DOMAIN|" \
    "$GITOPS_PATH/templates/app.yaml" > "$GITOPS_PATH/templates/app.yaml.tmp" \
    && mv "$GITOPS_PATH/templates/app.yaml.tmp" "$GITOPS_PATH/templates/app.yaml"
}

scaffold_gitops() {
  # scaffold in the user's invocation directory, regardless of where the
  # script cd'd to reach the charts
  cd "$INVOCATION_DIR"
  if [ -z "$DOMAIN" ]; then
    log_warn "--domain not given (or OS2AI_DOMAIN): defaulting to localhost (example.com-style FQDNs are expected for real installs)"
    DOMAIN="localhost"
  fi
  if [ -e "$GITOPS_PATH" ]; then
    if [ -f "$GITOPS_PATH/Chart.yaml" ] && grep -q '^name: os2ai-gitops' "$GITOPS_PATH/Chart.yaml"; then
      SCAFFOLD_EXISTS=1
      log "# using existing scaffold in $GITOPS_PATH/"
    else
      fail "refusing to overwrite existing $GITOPS_PATH (move it away or choose another --gitops-path)"
    fi
  fi
  if [ "$DRY_RUN" = 1 ]; then
    # plan-only: report what would be scaffolded, write nothing
    log "# would scaffold os2ai-gitops chart into $PWD/$GITOPS_PATH/"
    return 0
  fi
  if [ "$SCAFFOLD_EXISTS" = 1 ]; then
    # handover rerun: repoint the scaffold's own URLs to the new repo.
    # This is the only case where an existing scaffold's URLs change;
    # a plain interim re-run keeps them as-is.
    if [ -n "$GITOPS_REPO" ]; then
      # portable replace: GNU sed -i needs no suffix, BSD sed needs -i ''
      # - do it as write-temp-then-mv instead
      sed "s|^\([[:space:]]*repoURL: \).*|\\1$GITOPS_REPO|" \
        "$GITOPS_PATH/templates/seed.yaml" > "$GITOPS_PATH/templates/seed.yaml.tmp" \
        && mv "$GITOPS_PATH/templates/seed.yaml.tmp" "$GITOPS_PATH/templates/seed.yaml"
      sed "s|^\([[:space:]]*gitopsRepo: \).*|\\1$GITOPS_REPO|" \
        "$GITOPS_PATH/values.yaml" > "$GITOPS_PATH/values.yaml.tmp" \
        && mv "$GITOPS_PATH/values.yaml.tmp" "$GITOPS_PATH/values.yaml"
    fi
    # app.yaml is fully derived from the current run's args (repoURL,
    # path, targetRevision, domain); regenerate it so changed args
    # (e.g. --app-revision) actually reach the deployed Application
    write_app_yaml
  fi
  log "# scaffolding os2ai-gitops chart into $PWD/$GITOPS_PATH/"
  mkdir -p "$GITOPS_PATH/templates"
  cat > "$GITOPS_PATH/Chart.yaml" <<EOF
apiVersion: v2
name: os2ai-gitops
version: 0.1.0
EOF
  cat > "$GITOPS_PATH/values.yaml" <<EOF
# Cluster identity for this os2ai install.
domain: $DOMAIN
targetRevision: $TARGET_REVISION
appRepo: $APP_REPO
appRevision: $APP_REVISION
# this chart's own home: the seed Application below tracks this repo+path
gitopsRepo: $GITOPS_REPO_EFFECTIVE
gitopsPath: $GITOPS_PATH

platform:
  enabled: true

core:
  enabled: true
EOF
  # localhost install = dev: auto-sync the apps that ship
  # automated: false (heavy images, sealed-secret prerequisites)
  if [ "$DOMAIN" = "localhost" ]; then
    cat >> "$GITOPS_PATH/values.yaml" <<'EOF'
  # dev mode: sync everything automatically
  openwebui:
    automated: true
  litellm:
    automated: true
  doc-ingestion:
    automated: true
  vllm:
    automated: true
  searxng:
    automated: true
  adgangskomponent:
    automated: true
EOF
  fi
  cat > "$GITOPS_PATH/templates/project.yaml" <<'EOF'
apiVersion: argoproj.io/v1alpha1
kind: AppProject
metadata:
  name: os2ai
  namespace: argo-cd
spec:
  destinations:
  - name: in-cluster
    namespace: '*'
    server: https://kubernetes.default.svc
  clusterResourceWhitelist:
  - group: apiextensions.k8s.io
    kind: CustomResourceDefinition
  - group: rbac.authorization.k8s.io
    kind: ClusterRole
  - group: rbac.authorization.k8s.io
    kind: ClusterRoleBinding
  namespaceResourceWhitelist:
  - group: '*'
    kind: '*'
  orphanedResources:
    warn: false
  sourceRepos:
  - '*'
EOF
  cat > "$GITOPS_PATH/templates/app.yaml" <<'EOF'
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: os2ai
  namespace: argo-cd
spec:
  project: os2ai
  source:
    repoURL: APP_REPO_VALUE
    path: applications/os2ai
    targetRevision: APP_REVISION_VALUE
    helm:
      valuesObject:
        domain: DOMAIN_VALUE
        # child apps (os2ai-core/os2ai-platform) track the same revision
        # as this app itself: TARGET_REVISION is the gitops repo's
        # revision, APP_REVISION the app repo's - the child apps live
        # in the app repo.
        targetRevision: APP_REVISION_VALUE
        repoURL: APP_REPO_VALUE
        platform:
          enabled: true
        core:
          enabled: true
  destination:
    server: https://kubernetes.default.svc
    namespace: argo-cd
  syncPolicy:
    automated:
      prune: true
      selfHeal: true
    syncOptions:
      - CreateNamespace=true
EOF
  write_app_yaml
  cat > "$GITOPS_PATH/templates/seed.yaml" <<EOF
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: os2ai-deployment
  namespace: argo-cd
spec:
  project: os2ai
  source:
    repoURL: $GITOPS_REPO_EFFECTIVE
    path: $GITOPS_PATH
    targetRevision: HEAD
  destination:
    server: https://kubernetes.default.svc
    namespace: argo-cd
  syncPolicy:
    automated:
      prune: true
      selfHeal: true
    syncOptions:
      - CreateNamespace=true
EOF
  if [ -n "$GITOPS_REPO" ]; then
    log_ok "# scaffolded: $GITOPS_PATH/ (commit + push it to $GITOPS_REPO, then ArgoCD tracks your repo)"
  else
    log_ok "# scaffolded: $GITOPS_PATH/ (pushed to the in-cluster git server; hand over later with --gitops-repo)"
  fi
}

# ---------------------------------------------------------------------------
# Interim in-cluster git server.
#
# When --gitops-repo is not given, install.sh stands up a minimal
# read-only git daemon (alpine/git + git-daemon apk, ~1Gi PVC) so the
# install is fully self-contained: the scaffolded os2ai-gitops chart is
# committed locally and pushed into the pod via git bundle + kubectl
# exec - no network push path exists (no receive-pack over the wire).
# Handover later: re-run install.sh --gitops-repo <URL>, push the same
# scaffold, delete the gitops-git namespace.
# ---------------------------------------------------------------------------
interim_git_mode() {
  [ "$DRY_RUN" = 0 ] && [ -z "$GITOPS_REPO" ]
}

deploy_git_server() {
  interim_git_mode || return 0
  ensure_ns "$GIT_SERVER_NS"
  log "# deploying in-cluster git server ($GIT_SERVER_NS/gitops-git)"
  # bootstrap clusters (k0s single-node, both bare-metal and in-docker)
  # ship no StorageClass; ensure_local_storage (run before this) then
  # provides a default one and a PV pool, so the PVC below binds there.
  # Real clusters have a default StorageClass and need nothing.
  cat <<EOF | apply "git-server"
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: gitops-git-data
  namespace: $GIT_SERVER_NS
spec:
  accessModes: [ReadWriteOnce]
  resources:
    requests:
      storage: 1Gi
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: gitops-git
  namespace: $GIT_SERVER_NS
spec:
  replicas: 1
  selector:
    matchLabels:
      app: gitops-git
  template:
    metadata:
      labels:
        app: gitops-git
    spec:
      containers:
      - name: git
        image: alpine/git:v2.47.2
        command: ["/bin/sh", "-c"]
        args:
        - |
          apk add --no-cache git-daemon >/dev/null
          mkdir -p /repos
          if [ ! -f /repos/$GIT_SERVER_REPO/HEAD ]; then
            git init -q --bare /repos/$GIT_SERVER_REPO
          fi
          exec git daemon --base-path=/repos --export-all --reuseaddr --port=9418 --verbose
        ports:
        - containerPort: 9418
        resources:
          requests:
            cpu: 10m
            memory: 32Mi
          limits:
            memory: 128Mi
        volumeMounts:
        - name: data
          mountPath: /repos
      volumes:
      - name: data
        persistentVolumeClaim:
          claimName: gitops-git-data
---
apiVersion: v1
kind: Service
metadata:
  name: gitops-git
  namespace: $GIT_SERVER_NS
spec:
  selector:
    app: gitops-git
  ports:
  - port: 9418
    targetPort: 9418
EOF
  log "# waiting for gitops-git deployment..."
  $KUBECTL rollout status deploy/gitops-git -n "$GIT_SERVER_NS" --timeout=120s
}

seed_git_server() {
  interim_git_mode || return 0
  # bundle needs a writable temp dir of its own: TMPDIR_RUN is only set
  # when we cloned the repo ourselves (SELF_HOSTED=1)
  if [ -z "$TMPDIR_RUN" ]; then
    need_cmd mktemp
    TMPDIR_RUN="$(mktemp -d)"
  fi
  # the interim repo mirrors the external gitops repo layout: the chart
  # lives at $GITOPS_PATH/ inside the repo, so os2ai-deployment's source
  # (repoURL + path) is identical before and after handover. The commit
  # is built in a temp parent dir - the user's scaffold directory stays
  # git-free (no add -A in their cwd, no .git to collide with).
  REPO_STAGE="$TMPDIR_RUN/interim-repo"
  rm -rf "$REPO_STAGE"
  mkdir -p "$REPO_STAGE/$GITOPS_PATH"
  cp -R "$INVOCATION_DIR/$GITOPS_PATH/." "$REPO_STAGE/$GITOPS_PATH/"
  git -C "$REPO_STAGE" init -q -b main
  git -C "$REPO_STAGE" add -A
  git -C "$REPO_STAGE" -c user.name=os2ai-installer -c user.email=os2ai@localhost commit -q -m "os2ai gitops scaffold" || true
  git -C "$REPO_STAGE" bundle create "$TMPDIR_RUN/scaffold.bundle" --all >/dev/null
  log "# pushing gitops chart into the in-cluster git server"
  # import: clone on first run, fetch-update on later runs
  if $KUBECTL -n "$GIT_SERVER_NS" exec deploy/gitops-git -- test -f "/repos/$GIT_SERVER_REPO/HEAD" >/dev/null 2>&1; then
    $KUBECTL -n "$GIT_SERVER_NS" exec -i deploy/gitops-git -- sh -c \
      "cat > /tmp/scaffold.bundle && git -C /repos/$GIT_SERVER_REPO fetch -q /tmp/scaffold.bundle '+refs/heads/*:refs/heads/*' && git -C /repos/$GIT_SERVER_REPO symbolic-ref HEAD refs/heads/main && git -C /repos/$GIT_SERVER_REPO update-server-info" \
      < "$TMPDIR_RUN/scaffold.bundle"
  else
    $KUBECTL -n "$GIT_SERVER_NS" exec -i deploy/gitops-git -- sh -c \
      "cat > /tmp/scaffold.bundle && git clone -q --bare /tmp/scaffold.bundle /repos/$GIT_SERVER_REPO && git -C /repos/$GIT_SERVER_REPO symbolic-ref HEAD refs/heads/main && git -C /repos/$GIT_SERVER_REPO update-server-info" \
      < "$TMPDIR_RUN/scaffold.bundle"
  fi
  log_ok "# gitops chart pushed to in-cluster git ($GITOPS_REPO_EFFECTIVE)"
}

# --- ArgoCD itself ----------------------------------------------------------
# Bootstrap a minimal, domain-free install. The chart-shaped everything is
# owned by the platform child Application once ArgoCD syncs (its app def
# injects global.domain=argocd.<domain>); this bootstrap only needs
# argocd-server up to accept the root Application. Idempotent: an
# already-installed ArgoCD is left alone by the apply.
bootstrap_argocd() {
  [ "$DRY_RUN" = 0 ] || return 0
  need_cmd helm
  # repo root (charts live here); scaffold_gitops already cd'd back to
  # the user's invocation dir, so return explicitly
  cd "$REPO_DIR"
  log "# helm template applications/argo-cd"
  ( cd applications && helm dependency build argo-cd >/dev/null 2>&1 && helm template argo-cd argo-cd --namespace argo-cd --set argo-cd.server.ingress.enabled=false --set argo-cd.configs.cm.url= ) | apply "applications/argo-cd"
  log "# waiting for argocd deployments..."
  $KUBECTL rollout status deploy/argo-cd-argocd-server -n argo-cd --timeout=300s
  # apply-now: render the scaffolded chart and apply it immediately, so
  # the cluster is live now. When Johnny pushes the identical scaffold
  # to GITOPS_REPO, ArgoCD adopts it with zero drift.
  log "# helm template os2ai $GITOPS_PATH (os2ai AppProject + root Application)"
  helm template os2ai "$INVOCATION_DIR/$GITOPS_PATH" | apply "$GITOPS_PATH"
  # seed: an Application tracking HIS repo. Stays Missing until he pushes
  # the scaffold; then it takes ownership and ArgoCD watches his repo.
  # In interim mode the URL is the in-cluster git server, already seeded.
  log "# seeding os2ai-deployment Application (tracks $GITOPS_REPO_EFFECTIVE @ $GITOPS_PATH)"
  cat <<EOF | $KUBECTL apply -n argo-cd -f -
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: os2ai-deployment
  namespace: argo-cd
spec:
  project: os2ai
  source:
    repoURL: $GITOPS_REPO_EFFECTIVE
    path: $GITOPS_PATH
    targetRevision: HEAD
  destination:
    server: https://kubernetes.default.svc
    namespace: argo-cd
  syncPolicy:
    automated:
      prune: true
      selfHeal: true
EOF
}

print_plan() {
  log "# dry-run summary - no changes were made:"
  log "#   namespaces to create:"
  for ns in $PLAN_NS; do
    log "#     $ns"
  done
  log "#   secrets to generate (only if absent):"
  if [ -n "$PLAN_SECRETS" ]; then
    printf '%s\n' "$PLAN_SECRETS" | while IFS= read -r entry; do
      log "#     $entry"
    done
  else
    log "#     (none - all present)"
  fi
  log "#   apply: applications/argo-cd (minimal bootstrap, ns argo-cd)"
  log "#   wait: argocd-server rollout (up to 300s)"
  log "#   scaffold: $GITOPS_PATH/ (os2ai-gitops chart, domain=$DOMAIN)"
  if [ -z "$GITOPS_REPO" ]; then
    log "#   deploy: gitops-git (in-cluster git server, ns $GIT_SERVER_NS, 1Gi PVC)"
    log "#   seed: push $GITOPS_PATH/ into the in-cluster git server (git bundle via kubectl exec)"
  fi
  log "#   apply: $GITOPS_PATH (os2ai AppProject + root Application)"
  log "#   seed: os2ai-deployment Application tracking $GITOPS_REPO_EFFECTIVE @ $GITOPS_PATH"
  log "#   then: commit + push $GITOPS_PATH to $GITOPS_REPO_EFFECTIVE - os2ai-deployment adopts it with zero drift"
  log "#   after that ArgoCD syncs the child Applications"
}

main() {
  print_banner
  # $0 names the script only when executed from a file; when piped via
  # `curl | sh` it is the shell itself, so we must clone the repo.
  case "$0" in
    *install.sh) SELF_HOSTED=0 ;;
    *) SELF_HOSTED=1 ;;
  esac

  parse_args "$@"
  # effective repoURL: the user's repo, or the interim in-cluster git server
  if [ -n "$GITOPS_REPO" ]; then
    GITOPS_REPO_EFFECTIVE="$GITOPS_REPO"
  else
    GITOPS_REPO_EFFECTIVE="git://gitops-git.${GIT_SERVER_NS}.svc.cluster.local:9418/${GIT_SERVER_REPO}"
  fi
  trap cleanup EXIT INT TERM

  check_platform
  bootstrap_dependencies
  if [ -n "$DEP_INSTALLED" ]; then
    log_ok "# installed missing dependencies:$DEP_INSTALLED"
    log "#   (binaries in $DEP_BIN_DIR - ensure it is on PATH in future shells)"
  fi

  # kubectl must exist before cluster detection (bootstrap_dependencies
  # guarantees it). If --kubeconfig was given explicitly, the user owns
  # the target: no k0s bootstrap. Otherwise: no reachable cluster ->
  # k0s single-node bootstrap (also when a kubeconfig exists but its
  # context is unreachable, e.g. a stale config on a brand-new VM).
  if [ "$DRY_RUN" = 0 ] && [ "$KUBECTL" = "kubectl" ]; then
    if ! kubectl version >/dev/null 2>&1; then
      if [ -s "${KUBECONFIG:-$HOME/.kube/config}" ]; then
        log "# no cluster reachable via ${KUBECONFIG:-$HOME/.kube/config} - ignoring it and bootstrapping k0s"
      fi
      # TMPDIR_RUN may not exist yet (resolve_repo creates it later);
      # k0s download needs a temp dir now
      if [ -z "$TMPDIR_RUN" ]; then
        need_cmd mktemp
        TMPDIR_RUN="$(mktemp -d)"
      fi
      if [ "$PLATFORM" = linux ]; then
        install_k0s
      else
        install_k0s_docker
      fi
    fi
  fi

  check_cluster
  ensure_local_storage
  ensure_argocd_ns
  resolve_repo
  provision_watch_namespaces
  generate_secrets
  scaffold_gitops
  deploy_git_server
  seed_git_server
  bootstrap_argocd

  [ "$SECRETS_APPLIED" = 0 ] || log_ok "# generated $SECRETS_APPLIED secrets (existing secrets were left untouched)"

  if [ "$DRY_RUN" = 1 ]; then
    print_plan
  elif [ -z "$GITOPS_REPO" ]; then
    log_ok "# done. ArgoCD takes over from here"
    log "#   ArgoCD is syncing from the temporary in-cluster git server"
    log "#   hand over to your own repo later: re-run install.sh --gitops-repo <URL>"
    log "#   and push ./$GITOPS_PATH to it (git already initialized), then:"
    log "#   kubectl delete ns $GIT_SERVER_NS"
  elif [ "$SCAFFOLD_EXISTS" = 1 ]; then
    log_ok "# done. ArgoCD takes over from here"
    log "#   repointed os2ai-deployment to $GITOPS_REPO - push ./$GITOPS_PATH to it"
    log "#   (git init -b main && git add -A && git commit && git push), and"
    log "#   ArgoCD adopts it with zero drift; then: kubectl delete ns $GIT_SERVER_NS"
  else
    log_ok "# done. ArgoCD takes over from here"
    log "#   git add $GITOPS_PATH && git commit && git push to $GITOPS_REPO"
    log "#   ArgoCD then tracks YOUR repo as the source of truth"
  fi

  if [ "$PLATFORM" = darwin ] && { [ "$K0S_DOCKER" = 1 ] || docker inspect k0s-controller >/dev/null 2>&1; }; then
    log "#   to stop the cluster later: docker rm -f k0s-controller"
  fi
}

main "$@"
