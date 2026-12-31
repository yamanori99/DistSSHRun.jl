#!/usr/bin/env bash
# Reject stdlib 0.0.0 unions. DistSSHRun is Julia 1.13; `< 0.0.1` is only
# for the historical Pkg.test sandbox on older Julias.
# Also reject a stdlib JLL bound that starts at a patch while julia starts
# at x.y.0: that Julia may ship an older JLL.
#
#   ./.github/pkg-compat-check.sh
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"

if grep -n -E '<[[:space:]]*0\.0\.1\b' Project.toml test/Project.toml docs/Project.toml; then
  echo "Pkg compat: do not add < 0.0.1. Comma is a union; this package does not support Julia < 1.13." >&2
  exit 1
fi

if grep -q -E '^julia = "[0-9]+\.[0-9]+(\.0)?"' Project.toml &&
  grep -n -E '^[A-Za-z0-9_]+_jll = "[^"]*[0-9]+\.[0-9]+\.[1-9]' Project.toml; then
  echo "Pkg compat: a JLL bound starts at a patch, but julia starts at x.y.0. Use a two-component bound, or raise julia to a patch." >&2
  exit 1
fi
