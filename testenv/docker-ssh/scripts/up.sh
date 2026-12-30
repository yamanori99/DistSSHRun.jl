#!/usr/bin/env bash
# Build once, then start docker-ssh workers (ports 2222 / 2223).
# Optional: ./scripts/up.sh --e2e  → also run the SSH E2E suite from kit root.
#
# Manual DistSSHRun in this shell: source ./scripts/up.sh
# (re-execs this file as a child so `set -e` cannot kill the interactive shell,
#  then sources .generated/env.sh here. CI keeps ./scripts/up.sh --e2e.)
#
# CI: DISTSSH_WORKER_IMAGE=ghcr.io/…:sha pulls instead of building.
# DISTSSH_PUSH_IMAGE=… tags+pushes after a local build (retries for GHCR).
# DISTSSH_SKIP_UP=1 skips compose up (image job: build+push only).

# Detect source vs execute before `set -e` (must not run set -e in an interactive shell).
_KIT_UP_SOURCED=0
if [[ -n "${ZSH_VERSION:-}" ]]; then
  case "${ZSH_EVAL_CONTEXT:-}" in *:file*) _KIT_UP_SOURCED=1 ;; esac
elif [[ -n "${BASH_VERSION:-}" && "${BASH_SOURCE[0]:-}" != "$0" ]]; then
  _KIT_UP_SOURCED=1
fi

if [[ -n "${BASH_SOURCE[0]:-}" ]]; then
  _KIT_UP_SELF="${BASH_SOURCE[0]}"
elif [[ -n "${ZSH_VERSION:-}" ]]; then
  # zsh: path of the file being sourced/executed
  # shellcheck disable=SC2296
  _KIT_UP_SELF="${(%):-%x}"
else
  _KIT_UP_SELF="$0"
fi
_KIT_UP_SELF="$(cd "$(dirname "${_KIT_UP_SELF}")" && pwd)/$(basename "${_KIT_UP_SELF}")"
_KIT_UP_ROOT="$(cd "$(dirname "${_KIT_UP_SELF}")/.." && pwd)"

if [[ "${_KIT_UP_SOURCED}" -eq 1 ]]; then
  bash "${_KIT_UP_SELF}" "$@" || return $?
  _KIT_UP_ENV="${_KIT_UP_ROOT}/.generated/env.sh"
  if [[ -f "${_KIT_UP_ENV}" ]]; then
    set -a
    # shellcheck disable=SC1090
    source "${_KIT_UP_ENV}"
    set +a
    echo "Sourced ${_KIT_UP_ENV} into this shell."
  fi
  return 0
fi

set -euo pipefail

ROOT="${_KIT_UP_ROOT}"
KIT_ROOT="$(cd "${ROOT}/../.." && pwd)"
RUN_E2E=0
LOCAL_IMAGE="local/linux-ssh-worker:latest"

for arg in "$@"; do
  case "$arg" in
    --e2e) RUN_E2E=1 ;;
    -h|--help)
      echo "usage: $0 [--e2e]"
      echo "  Manual DistSSHRun: source $0   (activates .generated/env.sh in this shell)"
      echo "  DISTSSH_WORKER_IMAGE  pull this tag (skip compose build)"
      echo "  DISTSSH_PUSH_IMAGE    after build, tag and push (retried)"
      echo "  DISTSSH_SKIP_UP=1     skip compose up (push-only)"
      echo "  DISTSSH_CODE_COVERAGE=1  e2e with scoped --code-coverage=@src (kit trees)"
      echo "  DISTSSH_BUILD_RETRIES=N  image build attempts (default 3)"
      echo "  DISTSSH_BUILD_CACHE=gha  CI only: buildx with the GitHub Actions layer cache"
      exit 0
      ;;
    *)
      echo "unknown option: $arg" >&2
      exit 1
      ;;
  esac
done

cd "${ROOT}"

# shellcheck source=julia-channels.sh
source "${ROOT}/scripts/julia-channels.sh"
# shellcheck source=retry.sh
source "${ROOT}/scripts/retry.sh"
_distsshkit_export_julia_channels "${KIT_ROOT}"

./scripts/gen-keys.sh

if command -v docker >/dev/null 2>&1 && docker compose version >/dev/null 2>&1; then
  COMPOSE=(docker compose)
elif command -v docker-compose >/dev/null 2>&1; then
  COMPOSE=(docker-compose)
else
  echo "docker compose not found" >&2
  exit 1
fi

pull_worker_image() {
  local image="$1"
  local retries="${DISTSSH_WORKER_PULL_RETRIES:-1}"
  local attempt=1
  while true; do
    if docker pull "$image"; then
      docker tag "$image" "$LOCAL_IMAGE"
      return 0
    fi
    if (( attempt >= retries )); then
      echo "docker pull failed after ${retries} attempts: ${image}" >&2
      return 1
    fi
    echo "waiting for worker image (${attempt}/${retries}): ${image}" >&2
    sleep 15
    attempt=$((attempt + 1))
  done
}

if [[ -n "${DISTSSH_WORKER_IMAGE:-}" ]]; then
  pull_worker_image "$DISTSSH_WORKER_IMAGE"
else
  # Build a single service so logs are not interleaved (both share the same image).
  # Compose passes JULIA_*_CHANNEL and the resolved releases into Dockerfile ARGs.
  _distsshkit_export_julia_releases
  # A failed RUN layer is discarded, so a rebuild starts that layer clean
  # and reuses the cached layers before it.
  if [[ "${DISTSSH_BUILD_CACHE:-}" == "gha" ]]; then
    # CI: reuse layers across runs. The release ARGs are the cache key for the
    # juliaup layer, so a hit skips julialang-s3 entirely.
    # PR and other events read the cache only; main pushes refresh it.
    _gha_cache_args=(--cache-from "type=gha,scope=distsshrun-ssh-worker")
    if [[ "${GITHUB_ACTIONS:-}" == "true" && "${GITHUB_EVENT_NAME:-}" == "push" && "${GITHUB_REF:-}" == "refs/heads/main" ]]; then
      _gha_cache_args+=(--cache-to "type=gha,scope=distsshrun-ssh-worker,mode=max")
    fi
    _distsshkit_retry "worker image build" docker buildx build --load \
      -t "${LOCAL_IMAGE}" \
      "${_gha_cache_args[@]}" \
      --build-arg JULIA_DEFAULT_CHANNEL \
      --build-arg JULIA_ALT_CHANNEL \
      --build-arg JULIA_DEFAULT_RELEASE \
      --build-arg JULIA_ALT_RELEASE \
      -f Dockerfile .
  else
    _distsshkit_retry "worker image build" "${COMPOSE[@]}" -f compose.yml build child-1
  fi
  if [[ -n "${DISTSSH_PUSH_IMAGE:-}" ]]; then
    DISTSSH_LOCAL_IMAGE="$LOCAL_IMAGE" ./scripts/push-image.sh "$DISTSSH_PUSH_IMAGE"
  fi
fi

if [[ "${DISTSSH_SKIP_UP:-}" == "1" ]]; then
  echo "DISTSSH_SKIP_UP=1: image ready, not starting workers"
  exit 0
fi

./scripts/down.sh
"${COMPOSE[@]}" -f compose.yml up -d --no-build
./scripts/wait-ready.sh
echo "Workers ready: child-1 (2222), child-2 (2223)"
echo "SSH config: ${ROOT}/.generated/ssh_config"
./scripts/prepare-manual-remote-root.sh
./scripts/write-kit-env.sh
echo "DistSSHRun in this shell: source ${ROOT}/scripts/up.sh"
echo "One-shot: ${ROOT}/scripts/with-env.sh julia --project=. -m DistSSHRun …"

if [[ "$RUN_E2E" -eq 1 ]]; then
  export DISTSSH_SSH_E2E=1
  export DISTSSH_YES=1
  # `/small` of child-1 (compose.yml). `test/e2e.jl` then fails when it is not there.
  export DISTSSH_E2E_SMALL_DISK=1
  # Parent --juliaup E2E needs local juliaup (CI setup-julia alone has none).
  "${ROOT}/scripts/ensure-kit-parent-juliaup.sh"
  cd "${KIT_ROOT}"
  # WSL weekly has no julia-buildpkg. Fresh juliaup has no registries
  # (`Registry.update` then fails). linux/macOS already instantiated (no-op).
  julia --project=. --color=yes -e '
    using Pkg
    isempty(Pkg.Registry.reachable_registries()) && Pkg.Registry.add("General")
    Pkg.Registry.update()
    Pkg.resolve()
    Pkg.instantiate()
  '
  julia_e2e=(julia --project=. --color=yes)
  if [[ "${DISTSSH_CODE_COVERAGE:-}" == "1" ]]; then
    _cov_flags=()
    while IFS= read -r -d '' _cov_line; do
      _cov_flags+=("${_cov_line}")
    done < <("${ROOT}/../scripts/e2e-coverage-flags.sh" "${KIT_ROOT}")
    julia_e2e+=("${_cov_flags[@]}")
  fi
  e2e_status=0
  "${julia_e2e[@]}" test/e2e.jl || e2e_status=$?
  if [[ "$e2e_status" -eq 0 ]]; then
    "${ROOT}/scripts/down.sh"
  else
    echo "e2e failed (exit ${e2e_status}) — leaving workers up for debugging; ${ROOT}/scripts/down.sh to tear down" >&2
  fi
  exit "$e2e_status"
fi
