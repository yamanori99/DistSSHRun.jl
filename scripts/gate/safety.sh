#!/usr/bin/env bash
# Product safety checks for the CI `safety-lint` job: the safety diff lints and the workflow checks.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "${ROOT}"

GATE_DIFF_BASE="${GATE_DIFF_BASE:-origin/main}"
GATE_DIFF_HEAD="${GATE_DIFF_HEAD:-HEAD}"

env GATE_DIFF_BASE="${GATE_DIFF_BASE}" GATE_DIFF_HEAD="${GATE_DIFF_HEAD}" \
  LINT_SET=safety "${ROOT}/scripts/gate/lint.sh"
"${ROOT}/scripts/gate/workflow_checkout_verify.sh"
"${ROOT}/scripts/gate/workflow_gate_wiring_verify.sh"
"${ROOT}/scripts/gate/workflow_cache_verify.sh"
"${ROOT}/scripts/gate/workflow_concurrency_verify.sh"
