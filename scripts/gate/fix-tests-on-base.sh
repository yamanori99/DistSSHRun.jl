#!/usr/bin/env bash
# Run on pull requests whose title starts with fix: or fix( (Conventional Commits).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "${ROOT}"

BASE="${BASE:?BASE must name the pull request base commit}"

git fetch --no-tags origin "${BASE}"
julia --project=test --startup-file=no -e 'using Pkg; Pkg.instantiate()'
# A file under `test/` needs the setup of the runner, so it runs by name there.
# A file under `lib/<package>/test/` runs with the whole suite of that package.
known="$(julia --project=test --startup-file=no test/parallel.jl --list)"
names=()
packages=()
while IFS= read -r f; do
  case "${f}" in
    lib/*/test/*)
      package="${f%%/test/*}"
      case " ${packages[*]-} " in
        *" ${package} "*) ;;
        *) packages+=("${package}") ;;
      esac
      ;;
    test/*)
      name="${f#test/}"
      name="${name%.jl}"
      # A line of the list is a mark, the name, and sometimes the last run time.
      if awk -v name="${name}" '$2 == name { found = 1 } END { exit !found }' <<<"${known}"; then
        names+=("${name}")
      fi
      ;;
  esac
done < <(git diff --name-only --diff-filter=d "${BASE}"...HEAD -- 'test/*.jl' 'lib/*/test/*.jl' | grep -v '/e2e.jl$' || true)
if [ "${#names[@]}" -eq 0 ] && [ "${#packages[@]}" -eq 0 ]; then
  echo "no added or changed test files (e2e.jl and support files are not run here)" >&2
  exit 1
fi

run_selected() {
  local failed=0 package
  if [ "${#names[@]}" -gt 0 ]; then
    julia --project=test --startup-file=no test/parallel.jl "${names[@]}" || failed=1
  fi
  for package in ${packages[@]+"${packages[@]}"}; do
    julia --project="${package}" --startup-file=no -e 'using Pkg; Pkg.test()' || failed=1
  done
  return "${failed}"
}

if ! run_selected; then
  echo "selected tests failed on pull request source" >&2
  exit 1
fi
git checkout "${BASE}" -- src lib/DistSSHBase/src lib/DistSSHUp/src lib/DistSSHShip/src lib/DistSSHHeartbeat/src
if run_selected; then
  echo "new tests also passed on merge-base src" >&2
  exit 1
fi
