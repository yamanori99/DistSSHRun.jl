#!/usr/bin/env bash
# Cheap mechanical guards for the CI `gate` job. Product safety lints run in safety.sh.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "${ROOT}"
# shellcheck source=../section.sh
source "${ROOT}/scripts/section.sh"
# shellcheck source=../julia.sh
source "${ROOT}/scripts/julia.sh"

GATE_DIFF_BASE="${GATE_DIFF_BASE:-origin/main}"
GATE_DIFF_HEAD="${GATE_DIFF_HEAD:-HEAD}"
export GATE_DIFF_BASE GATE_DIFF_HEAD

run_step() {
  local label="$1"
  shift
  if [[ "${CHECK_VERBOSE:-0}" == 1 ]]; then
    section "check: ${label}"
    "$@"
    section "check: ${label} ok"
  else
    gate_capture "${label}" "$@"
  fi
}

use_julia_1_13 || exit 1
RUNIC_COMPAT="${ROOT}/.github/runic/Project.toml"
runic_pin="$(sed -n -E 's/^Runic = "=([^"]+)".*/\1/p' "${RUNIC_COMPAT}" | head -1)"
if [[ -n "${GATE_RUNIC_FROM_PATH:-}" ]] && command -v runic >/dev/null 2>&1; then
  runic_bin="$(command -v runic)"
elif [[ -n "${GATE_RUNIC_BIN:-}" && -x "${GATE_RUNIC_BIN}" ]]; then
  runic_bin="${GATE_RUNIC_BIN}"
else
  depot="$("${JULIA[@]}" --startup-file=no -e 'print(DEPOT_PATH[1])')"
  runic_bin="${depot}/bin/runic"
  [[ -x "${runic_bin}" ]] || {
    echo "cheap: Runic app missing (${runic_bin})" >&2
    exit 1
  }
fi

run_step "runic ${runic_pin}" env JULIA_APPS_JULIA_CMD="${JULIA_BIN}" "${runic_bin}" --check --diff .

run_step "lint" env GATE_DIFF_BASE="${GATE_DIFF_BASE}" GATE_DIFF_HEAD="${GATE_DIFF_HEAD}" \
  LINT_SET=other "${ROOT}/scripts/gate/lint.sh"

run_step "shellcheck" "${ROOT}/scripts/gate/shellcheck.sh"

run_step "removed names" "${ROOT}/scripts/lint/run.sh" removed-names
run_step "bash 3.2 compat" "${ROOT}/scripts/gate/bash32_compat_verify.sh"
run_step "docs static" "${ROOT}/scripts/docs.sh" static
