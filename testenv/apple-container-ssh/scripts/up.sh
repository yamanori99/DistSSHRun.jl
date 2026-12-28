#!/usr/bin/env bash
# Start two Linux SSH workers with Apple `container` (same image/keys/aliases
# as docker-ssh). Optional: ./scripts/up.sh --e2e
#
# Manual DistSSHRun in this shell: source ./scripts/up.sh
# (re-execs this file as a child so `set -e` cannot kill the interactive shell,
#  then sources docker-ssh/.generated/env.sh here. CI keeps ./scripts/up.sh --e2e.)
#
# Writes testenv/docker-ssh/.generated/ssh_config so test/e2e.jl works unchanged.
# Do not run docker-ssh compose workers at the same time (shared ssh_config).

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
  # shellcheck disable=SC2296
  _KIT_UP_SELF="${(%):-%x}"
else
  _KIT_UP_SELF="$0"
fi
_KIT_UP_SELF="$(cd "$(dirname "${_KIT_UP_SELF}")" && pwd)/$(basename "${_KIT_UP_SELF}")"
_KIT_UP_APPLE_ROOT="$(cd "$(dirname "${_KIT_UP_SELF}")/.." && pwd)"
_KIT_UP_DOCKER_ROOT="$(cd "${_KIT_UP_APPLE_ROOT}/../docker-ssh" && pwd)"

if [[ "${_KIT_UP_SOURCED}" -eq 1 ]]; then
  bash "${_KIT_UP_SELF}" "$@" || return $?
  _KIT_UP_ENV="${_KIT_UP_DOCKER_ROOT}/.generated/env.sh"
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

APPLE_ROOT="${_KIT_UP_APPLE_ROOT}"
DOCKER_ROOT="${_KIT_UP_DOCKER_ROOT}"
KIT_ROOT="$(cd "${APPLE_ROOT}/../.." && pwd)"
LOCAL_IMAGE="local/linux-ssh-worker:latest"
NAMES=(child-1 child-2)
RUN_E2E=0
USE_SYSTEM_SSH=0

for arg in "$@"; do
  case "$arg" in
    --e2e) RUN_E2E=1 ;;
    --system-ssh) USE_SYSTEM_SSH=1 ;;
    -h|--help)
      echo "usage: $0 [--e2e] [--system-ssh]"
      echo "  Manual DistSSHRun: source $0   (activates .generated/env.sh in this shell)"
      echo "  Same E2E as docker-ssh (child-1 / child-2)."
      echo "  Needs macOS 26+ Apple silicon and the container CLI."
      echo "  --system-ssh  (macOS only) prepend a temp dir with symlinks to /usr/bin/ssh"
      echo "                and /usr/bin/scp on PATH for this script and --e2e Julia."
      echo "  DISTSSH_CODE_COVERAGE=1  e2e with scoped --code-coverage=@src (kit trees)"
      exit 0
      ;;
    *)
      echo "unknown option: $arg" >&2
      exit 1
      ;;
  esac
done

if [[ "${USE_SYSTEM_SSH}" -eq 1 ]] && [[ "$(uname -s)" != "Darwin" ]]; then
  echo "error: --system-ssh is supported on macOS (Darwin) only" >&2
  exit 1
fi

_KIT_SYSTEM_SSH_DIR=""
_kit_cleanup_system_ssh() {
  if [[ -n "${_KIT_SYSTEM_SSH_DIR}" ]]; then
    rm -rf "${_KIT_SYSTEM_SSH_DIR}"
    _KIT_SYSTEM_SSH_DIR=""
  fi
}

if [[ "${USE_SYSTEM_SSH}" -eq 1 ]]; then
  if [[ ! -x /usr/bin/ssh ]] || [[ ! -x /usr/bin/scp ]]; then
    echo "error: --system-ssh needs /usr/bin/ssh and /usr/bin/scp" >&2
    exit 1
  fi
  _KIT_SYSTEM_SSH_DIR="$(mktemp -d)"
  trap _kit_cleanup_system_ssh EXIT
  ln -s /usr/bin/ssh "${_KIT_SYSTEM_SSH_DIR}/ssh"
  ln -s /usr/bin/scp "${_KIT_SYSTEM_SSH_DIR}/scp"
  export PATH="${_KIT_SYSTEM_SSH_DIR}:${PATH}"
fi

if ! command -v container >/dev/null 2>&1; then
  echo "container CLI not found. Install https://github.com/apple/container" >&2
  exit 1
fi
if [[ "$(uname -s)" != "Darwin" ]] || [[ "$(uname -m)" != "arm64" ]]; then
  echo "apple-container-ssh is macOS Apple silicon only" >&2
  exit 1
fi
if ! command -v python3 >/dev/null 2>&1; then
  echo "python3 is required to read container inspect JSON" >&2
  exit 1
fi

container_ipv4() {
  local name="$1"
  container inspect "${name}" | python3 -c '
import json, sys
data = json.load(sys.stdin)
nets = data[0].get("status", {}).get("networks") or []
if not nets:
    sys.exit(1)
addr = nets[0].get("ipv4Address") or ""
print(addr.split("/")[0])
'
}

write_ssh_config() {
  local ip1="$1" ip2="$2"
  local gen="${DOCKER_ROOT}/.generated"
  local ctrl="${gen}/controller"
  local kh="${gen}/known_hosts"
  mkdir -p "${gen}"
  umask 077
  cat > "${gen}/ssh_config" <<EOF
Host child-1
  HostName ${ip1}
  User dev
  Port 22
  IdentityFile ${ctrl}
  IdentitiesOnly yes
  BatchMode yes
  ConnectTimeout 10
  StrictHostKeyChecking accept-new
  UserKnownHostsFile ${kh}
  ServerAliveInterval 60
  ServerAliveCountMax 10
  TCPKeepAlive yes

Host child-2
  HostName ${ip2}
  User dev
  Port 22
  IdentityFile ${ctrl}
  IdentitiesOnly yes
  BatchMode yes
  ConnectTimeout 10
  StrictHostKeyChecking accept-new
  UserKnownHostsFile ${kh}
  ServerAliveInterval 60
  ServerAliveCountMax 10
  TCPKeepAlive yes
EOF
}

# Fail fast when this process's ssh cannot route to Apple container bridge IPs
# (macOS local network permission). sshd-not-ready errors are left to wait-ready.
preflight_ssh_local_network() {
  local cfg="$1"
  local container_ip="$2"
  local ssh_bin err rc
  ssh_bin="$(command -v ssh)"
  if [[ -z "${ssh_bin}" ]]; then
    echo "ssh not found on PATH" >&2
    exit 1
  fi
  err="$(mktemp)"
  rc=0
  ssh -F "${cfg}" -o BatchMode=yes -o ConnectTimeout=5 child-1 true 2>"${err}" || rc=$?
  if [[ "${rc}" -ne 0 ]] && grep -qiE 'no route to host|network is unreachable' "${err}"; then
    {
      echo "error: ${ssh_bin} cannot reach container ip ${container_ip} (no route to host);" >&2
      echo "this process likely lacks macOS local network permission for ssh." >&2
      echo "remedies: run from a terminal that has local network permission, or rerun with --system-ssh." >&2
    }
    rm -f "${err}"
    exit 1
  fi
  rm -f "${err}"
}

inject_child_hosts() {
  local ip1="$1" ip2="$2"
  local cfg="${DOCKER_ROOT}/.generated/ssh_config"
  # Apple default network does not resolve peer names; e2e git uses dev@child-1.
  ssh -F "${cfg}" child-1 \
    "grep -q ' child-2\$' /etc/hosts || echo '${ip2} child-2' | sudo tee -a /etc/hosts >/dev/null"
  ssh -F "${cfg}" child-2 \
    "grep -q ' child-1\$' /etc/hosts || echo '${ip1} child-1' | sudo tee -a /etc/hosts >/dev/null"
}

echo "Starting container system (no-op if already up)..."
container system start

"${DOCKER_ROOT}/scripts/gen-keys.sh"

# shellcheck source=../../docker-ssh/scripts/julia-channels.sh
source "${DOCKER_ROOT}/scripts/julia-channels.sh"
# shellcheck source=../../docker-ssh/scripts/retry.sh
source "${DOCKER_ROOT}/scripts/retry.sh"
_distsshkit_export_julia_channels "${KIT_ROOT}"

# Always build so channel pins and resolved releases take effect
# (1.13.0-rc4 → 1.13.1 keeps the channel name 1.13). Layer cache stays
# when that release string is unchanged.
_distsshkit_export_julia_releases
echo "Building ${LOCAL_IMAGE} from docker-ssh/Dockerfile..."
_build_worker_image() {
  (cd "${DOCKER_ROOT}" && container build \
    --build-arg "JULIA_DEFAULT_CHANNEL=${JULIA_DEFAULT_CHANNEL}" \
    --build-arg "JULIA_ALT_CHANNEL=${JULIA_ALT_CHANNEL}" \
    --build-arg "JULIA_DEFAULT_RELEASE=${JULIA_DEFAULT_RELEASE}" \
    --build-arg "JULIA_ALT_RELEASE=${JULIA_ALT_RELEASE}" \
    -t "${LOCAL_IMAGE}" .)
}
_distsshkit_retry "worker image build" _build_worker_image

"${APPLE_ROOT}/scripts/down.sh"
MOUNT="type=bind,source=${DOCKER_ROOT}/mounted-keys,target=/mounted-keys,readonly"
# Sized to match one ubuntu-latest CI runner shared by both workers (2 CPU / 7GB).
WORKER_CPUS="${DISTSSH_APPLE_WORKER_CPUS:-1}"
WORKER_MEMORY="${DISTSSH_APPLE_WORKER_MEMORY:-3584M}"
for name in "${NAMES[@]}"; do
  # Match docker-ssh compose cap_add: SYS_PTRACE so e2e strace can attach to
  # remote --worker PIDs (detached drive kill reaps remote workers).
  # Same as docker-ssh compose: `noclobber` is on in the login shell of child-2.
  noclobber=0
  [[ "${name}" == child-2 ]] && noclobber=1
  container create -d --name "${name}" --network default \
    -c "${WORKER_CPUS}" -m "${WORKER_MEMORY}" \
    --cap-add CAP_SYS_PTRACE \
    -e "DISTSSH_HOSTNAME=${name}" \
    -e "DISTSSH_NOCLOBBER=${noclobber}" \
    -u root --mount "${MOUNT}" "${LOCAL_IMAGE}"
  container start "${name}"
done

echo "Waiting for worker IPs..."
IP1="" IP2=""
for ((i = 1; i <= 30; i++)); do
  IP1="$(container_ipv4 child-1 2>/dev/null || true)"
  IP2="$(container_ipv4 child-2 2>/dev/null || true)"
  if [[ -n "${IP1}" && -n "${IP2}" ]]; then
    break
  fi
  sleep 1
done
if [[ -z "${IP1}" || -z "${IP2}" ]]; then
  echo "workers have no IPv4 yet; container ls:" >&2
  container ls >&2
  exit 1
fi

write_ssh_config "${IP1}" "${IP2}"
echo "Workers: child-1 -> ${IP1}:22  child-2 -> ${IP2}:22"
echo "SSH config: ${DOCKER_ROOT}/.generated/ssh_config"

preflight_ssh_local_network "${DOCKER_ROOT}/.generated/ssh_config" "${IP1}"

"${DOCKER_ROOT}/scripts/wait-ready.sh"
inject_child_hosts "${IP1}" "${IP2}"
echo "Inter-child DNS: child-1 / child-2 in each /etc/hosts"
# First peer SSH needs accept-new (BatchMode cannot prompt). Same as e2e git warmup.
ssh -F "${DOCKER_ROOT}/.generated/ssh_config" child-1 \
  "ssh -o BatchMode=yes -o StrictHostKeyChecking=accept-new -o LogLevel=ERROR -o ConnectTimeout=5 dev@child-2 true"
ssh -F "${DOCKER_ROOT}/.generated/ssh_config" child-2 \
  "ssh -o BatchMode=yes -o StrictHostKeyChecking=accept-new -o LogLevel=ERROR -o ConnectTimeout=5 dev@child-1 true"

"${DOCKER_ROOT}/scripts/prepare-manual-remote-root.sh"
"${DOCKER_ROOT}/scripts/write-kit-env.sh"
echo "DistSSHRun in this shell: source ${APPLE_ROOT}/scripts/up.sh"
echo "One-shot: ${DOCKER_ROOT}/scripts/with-env.sh julia --project=. -m DistSSHRun …"

if [[ "$RUN_E2E" -eq 1 ]]; then
  export DISTSSH_SSH_E2E=1
  export DISTSSH_YES=1
  "${DOCKER_ROOT}/scripts/ensure-kit-parent-juliaup.sh"
  cd "${KIT_ROOT}"
  # Same as docker-ssh: e2e loads DistSSHRun, so a fresh tree needs its deps.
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
    done < <("${DOCKER_ROOT}/../scripts/e2e-coverage-flags.sh" "${KIT_ROOT}")
    julia_e2e+=("${_cov_flags[@]}")
  fi
  e2e_status=0
  "${julia_e2e[@]}" test/e2e.jl || e2e_status=$?
  if [[ "$e2e_status" -eq 0 ]]; then
    "${APPLE_ROOT}/scripts/down.sh"
  else
    echo "e2e failed (exit ${e2e_status}) — leaving workers up for debugging; ${APPLE_ROOT}/scripts/down.sh to tear down" >&2
  fi
  exit "$e2e_status"
fi
