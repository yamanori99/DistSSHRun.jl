# Apple container SSH workers (macOS, optional)

Linux SSH workers on a Mac via Apple
[`container`](https://github.com/apple/container). Same image, keys, and
`child-1` / `child-2` aliases as [`../docker-ssh`](../docker-ssh),
so [`test/e2e.jl`](../../test/e2e.jl) is unchanged.

**Not CI and not `Pkg.test()`.** Compose path stays the default for GitHub
and for Linux / Docker Desktop / WSL.

Do not run `docker-ssh` compose workers at the same time: both write
`docker-ssh/.generated/ssh_config`.

## Requirements

- macOS 26+, Apple silicon
- [`container`](https://github.com/apple/container) CLI
- `python3` (reads `container inspect` JSON)

## Local use

From this directory (kit root also works if you keep the path):

```bash
./scripts/up.sh --e2e    # workers + suite (executable; CI-style)
source ./scripts/up.sh   # workers + activate DistSSHRun SSH env in this shell
./scripts/down.sh
```

Each `up.sh` runs `container system start` and rebuilds
`local/linux-ssh-worker:latest` from
[`../docker-ssh/Dockerfile`](../docker-ssh/Dockerfile)
with juliaup channels from `.github/julia-slots.env` (same as Compose).
Layer cache if the Dockerfile and the resolved Julia releases are unchanged.
Then it removes and recreates
`child-1` / `child-2`.
Keys come from `docker-ssh/scripts/gen-keys.sh` (mounted from
`docker-ssh/mounted-keys`).

Each worker gets 1 CPU / 3.5GB (`DISTSSH_APPLE_WORKER_CPUS` /
`DISTSSH_APPLE_WORKER_MEMORY` override), so the pair together matches one
`ubuntu-latest` CI runner (2 CPU / 7GB). Workers are created with
`CAP_SYS_PTRACE` (same intent as `cap_add: SYS_PTRACE` in
`docker-ssh/compose.yml`) so `test/e2e.jl` can `strace` remote Julia
`--worker` processes.

SSH aliases after `up.sh`:

- `child-1` → that container's IP, port 22, user `dev`
- `child-2` → the other child; its login shell sets `noclobber`

```bash
# source (not ./) so DistSSHRun SSH env is loaded into this shell:
source ./scripts/up.sh
julia --project=../.. -m DistSSHRun \
  up status child-1 child-2 --verbose
# One-shot without sourcing the shell:
# ../docker-ssh/scripts/with-env.sh julia --project=../.. -m DistSSHRun …
# Or plain ssh:
ssh -F ../docker-ssh/.generated/ssh_config child-1 \
  'echo ok; julia --version'
```

Apple’s default network does not resolve `child-1` / `child-2` between
containers. `up.sh` appends those names to each child `/etc/hosts` so git
E2E (`dev@child-1`) matches Compose DNS.

## Manual smoke (no E2E)

`source ./scripts/up.sh` starts workers and sources
`../docker-ssh/.generated/env.sh` into that shell. `./scripts/up.sh` alone
cannot change the parent (CI still uses `./scripts/up.sh --e2e`).
After workers are ready, `up.sh` always runs
[`../docker-ssh/scripts/prepare-manual-remote-root.sh`](../docker-ssh/scripts/prepare-manual-remote-root.sh)
then `write-kit-env.sh` (including before `--e2e`), so the DistSSHRun
default remote root (`~/Parent/RepoName`, mode 755) exists for manual
`setup ship-tree` without `--deploy-root`. A prepare failure aborts
`up` before E2E. `container exec` has no `--` (that flag is Docker):

```bash
container exec -it -u dev child-1 bash -l
```

## Teardown

```bash
./scripts/down.sh
```

Leaves `buildkit` and the image. Optional:

```bash
container image rm local/linux-ssh-worker:latest
```

Switch back to Docker: `docker-ssh/scripts/up.sh` rewrites `ssh_config` to
`127.0.0.1:2222` / `2223`.

## macOS local network permission (ssh to container IPs)

On macOS 26+, processes without **Local Network** permission often cannot
reach Apple container IPs (`192.168.64.0/24` on `bridge100`). Non-exempt
`ssh` binaries (for example Homebrew `/opt/homebrew/bin/ssh`) then fail with
**No route to host** (errno 65 / `EHOSTUNREACH`). Apple **`/usr/bin/ssh`** is
exempt and still works. Whether your shell has permission depends on the
parent app (a local Terminal vs a remote-SSH IDE terminal).

After worker IPs are known, `up.sh` runs a short preflight with the same
`ssh` on `PATH` the kit uses (`command -v ssh`, like `Sys.which("ssh")`).
If stderr shows **no route to host**, it stops immediately, for example:

```text
error: /opt/homebrew/bin/ssh cannot reach container ip 192.168.64.2 (no route to host);
this process likely lacks macOS local network permission for ssh.
remedies: run from a terminal that has local network permission, or rerun with --system-ssh.
```

**`--system-ssh`** (opt-in, macOS only) prepends a temporary directory
containing only symlinks to `/usr/bin/ssh` and `/usr/bin/scp` for this
script and any `julia` it launches (`./scripts/up.sh --system-ssh --e2e`).
It does not change `python3`, `git`, or other tools. Unsupported on
Linux/non-Darwin.

[`../docker-ssh`](../docker-ssh) uses `127.0.0.1` port forwarding and is
not affected.

## Troubleshooting

- `container CLI not found`: install Apple `container`, then retry
- `apiserver is not running`: `container system start` (also done by
  `up.sh`)
- `dockerfile not found`: run `up.sh` from this `scripts/` tree
- `401` pulling the worker image: let `up.sh` build, or build in
  `../docker-ssh`
- SSH timeout: `container ls`; empty IP → `container start` or `up.sh`
- Host key failed / changed: `wait-ready.sh` truncates docker-ssh
  `known_hosts` before probing (Apple IPs reuse; host keys do not).
  Re-run `up.sh` if a leftover file still fails.
- git E2E cannot clone `dev@child-1`: re-run `up.sh` (injects
  `/etc/hosts`)
