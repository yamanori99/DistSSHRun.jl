#!/usr/bin/env bash
# Local push gate. Same pins as CI. Does not install tools.
#
#   ./scripts/check.sh
#   ./scripts/check.sh --verbose
#
# Default: one ok/FAIL line per step; subprocess output only on failure.
# --verbose: legacy ---- check: ... ---- banners and streamed output.
# On success prints `HEAD <sha>: passed` (optional total seconds).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${ROOT}"
# shellcheck source=section.sh
source "${ROOT}/scripts/section.sh"
# shellcheck source=julia.sh
source "${ROOT}/scripts/julia.sh"

die() {
  echo "check: $*" >&2
  exit 1
}

CHECK_VERBOSE=0
for arg in "$@"; do
  case "${arg}" in
    --verbose) CHECK_VERBOSE=1 ;;
    -h | --help)
      echo "usage: ./scripts/check.sh [--verbose]" >&2
      exit 0
      ;;
    *)
      die "unknown argument: ${arg}"
      ;;
  esac
done
export CHECK_VERBOSE
export CHECK_GATE_QUIET=$((CHECK_VERBOSE ? 0 : 1))

# A linked worktree's .git is a file. hooksPath may point outside the repo.
git_path() {
  local p hooks
  hooks="$(git config --path --get core.hooksPath 2>/dev/null || true)"
  if [[ "$1" == hooks/* && -n "${hooks}" ]]; then
    p="${hooks}/${1#hooks/}"
  else
    p="$(git rev-parse --git-path "$1")"
  fi
  if [[ "${p}" != /* ]]; then
    p="${ROOT}/${p}"
  fi
  printf '%s\n' "${p}"
}

install_pre_push() {
  local src="${ROOT}/scripts/pre-push.sh"
  local dest
  [[ -f "${src}" ]] || return 0
  dest="$(git_path hooks/pre-push)"
  mkdir -p "$(dirname "${dest}")"
  if [[ -e "${dest}" ]] && ! grep -q 'distsshrun-check-gate' "${dest}"; then
    echo "check: pre-push hook exists and is not the gate. Left it in place." >&2
    return 0
  fi
  cp "${src}" "${dest}"
  chmod +x "${dest}"
}
install_pre_push

RUNIC_COMPAT="${ROOT}/.github/runic/Project.toml"

pin_help() {
  echo "check: pin: $1" >&2
  echo "check: do not install unless the person asked" >&2
  exit 1
}

if [[ -n "$(git status --porcelain)" ]]; then
  die "git status is not empty. Commit first, then rerun ./scripts/check.sh on that commit."
fi

gate_sha="$(git rev-parse HEAD)"
stamp_path="$(git_path check-gate-ok)"
rm -f "${stamp_path}"
GATE_T0=$SECONDS
# macOS and Linux, including WSL2, use this same gate.
# Native Windows is not a supported environment.
case "$(uname -s)" in
  Darwin | Linux) ;;
  MINGW* | MSYS* | CYGWIN*)
    die "native Windows is not supported. Use WSL2 Ubuntu. This gate then uses the Linux conditions."
    ;;
  *)
    die "unsupported OS $(uname -s). Supported environments are macOS and Linux, including WSL2 Ubuntu."
    ;;
esac

if [[ "${CHECK_VERBOSE}" == 1 ]]; then
  section "check: pins"
fi
_pins_start=$SECONDS
use_julia_1_13 || pin_help "Julia 1.13 is not on PATH"
depot="$("${JULIA[@]}" --startup-file=no -e 'print(DEPOT_PATH[1])')"

runic_pin="$(sed -n -E 's/^Runic = "=([^"]+)".*/\1/p' "${RUNIC_COMPAT}" | head -1)"
if [[ ! "${runic_pin}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  pin_help "Runic compat pin missing in .github/runic/Project.toml"
fi

runic_bin="${depot}/bin/runic"

if [[ ! -x "${runic_bin}" ]]; then
  pin_help "Runic ${runic_pin} app is missing (${runic_bin})"
fi
runic_ver="$(JULIA_APPS_JULIA_CMD="${JULIA_BIN}" "${runic_bin}" --version 2>/dev/null | sed -n 's/^runic version \([^,]*\).*/\1/p' || true)"
if [[ "${runic_ver}" != "${runic_pin}" ]]; then
  pin_help "Runic app is ${runic_ver:-unknown}, pin is ${runic_pin}"
fi
gate_ok "pins" "(Runic ${runic_pin})" "$((SECONDS - _pins_start))"

gate_capture "runic ${runic_pin}" env JULIA_APPS_JULIA_CMD="${JULIA_BIN}" "${runic_bin}" --check --diff .

# jetls-check.sh compares the installed JETLS with the pin.
gate_capture "jetls" env JULIA_APPS_JULIA_CMD="${JULIA_BIN}" "${ROOT}/.github/jetls-check.sh" --progress=none

gate_capture "gitleaks" "${ROOT}/scripts/gate/gitleaks.sh"
gate_capture "news-fragment" "${ROOT}/.github/news-fragment.sh" --offline origin/main HEAD
gate_capture "removed names" "${ROOT}/scripts/lint/run.sh" removed-names
gate_capture "docs static" "${ROOT}/scripts/docs.sh" static
gate_capture "docs maybe" "${ROOT}/scripts/docs.sh" maybe

if [[ -n "$(git status --porcelain)" ]]; then
  die "git status is not empty. Commit first, then rerun ./scripts/check.sh on that commit."
fi
head_now="$(git rev-parse HEAD)"
if [[ "${head_now}" != "${gate_sha}" ]]; then
  die "HEAD moved during the gate (${gate_sha} -> ${head_now}). Rerun ./scripts/check.sh on ${head_now}."
fi
printf '%s\n' "${gate_sha}" >"${stamp_path}"
_total=$((SECONDS - GATE_T0))
if (( _total >= 3 )); then
  echo "HEAD ${gate_sha}: passed (${_total}s)"
else
  echo "HEAD ${gate_sha}: passed"
fi
