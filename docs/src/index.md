# DistSSHRun

DistSSHRun is one run on shared machines over SSH: `setup`, `go`,
`drive`, `hostinfo`, `pool`, `demo`, and `progress`.
Supported on **macOS, Linux, and WSL2 Ubuntu** (not native Windows).

The command is `julia -m DistSSHRun`. Exit streams and codes follow
[clap](https://docs.rs/clap) [`Command::arg_required_else_help`](https://docs.rs/clap/latest/clap/struct.Command.html#method.arg_required_else_help)
(bare invocation with no operands → full help on stderr, exit 2);
see [CLI conventions](cli.md).

`pkg> app add DistSSHRun` still installs `distsshrun`. That command is
experimental. The binary is the Apps copy, not `--project=.`. Apps
fixes `JULIA_LOAD_PATH`, so `drive`, `hostinfo`, and `pool` still need
`julia -m DistSSHRun`. Worker processes (local and SSH) set
`JULIA_LOAD_PATH=@:@stdlib` and `--project=` of the job tree; they do not
see `@v#.#`. Local workers also put the parent project, then DistSSHRun's
package directory, on that path so` `drive` can load DistSSHRun when the job
tree does not. Parent `LOAD_PATH` mutations do not otherwise affect workers.

`drive` and` `drive` set the Distributed cluster cookie from
`RandomDevice` before the first worker starts when you have not already
initialized Distributed (for example with `Distributed.cluster_cookie` or
`addprocs`). An existing cookie is kept. Launch runs inside a controller-task
wrapper that saves and restores that task's default RNG afterward, so launch
does not permanently perturb your random stream whether or not Distributed
uses the default RNG internally. Julia has no public API to rewind child-task
RNG streams spawned during launch; after the cluster is up, call `Random.seed!`
again if you need bit-identical streams to a script that never started workers.
The cookie is never logged.

By default, drive workers **do not** self-exit when the controller (master)
stops answering. The startup summary says so, and run provenance records
`self_exit = false`.

Opt in with CLI `--unsafe-master-silence-exit` or
`DISTSSH_UNSAFE_MASTER_SILENCE_EXIT=1`, and set a **positive**
`DISTSSH_HEARTBEAT_DEADLINE_SEC` (seconds). There is no default
deadline when self-exit is on. Optionally set
`DISTSSH_HEARTBEAT_INTERVAL_SEC` (default 30). When enabled, workers
ping the controller on that interval; if it does not answer within the
deadline, they exit with status 75. That deadline is also the longest the
controller may go without yielding while the monitor runs. A worker that
does not yield for more than twice the interval resets its last-success
time so that stall is not treated as a dead controller. The monitor stays
on the default thread.

An SSH worker does end when the ssh connection that started it ends: a small
shell process next to it looks for the connection's `sshd` process once per
second. This needs `ps` and OpenSSH on the host. Each `drive` also has its own
tag on its workers and a record under `.distssh/launches/` in the project
until every host confirmed that no worker is left. When a `drive` was killed or
cut off, the next `drive` in that project ends its workers before it starts
its own. A job id does not take part in this, so two projects can use the same
one.

While a script runs, `go` and `drive` open a new ssh connection to each host every
2 minutes and say when a host stops answering and when it answers again. This does not
end the run: it goes on if the network comes back before ssh gives up (10 minutes,
`DISTSSH_WAIT_PEER_SILENT`).

The same connection looks for the processes that the run waits for: the workers of
`drive`, and the slots of `go`. When one is gone but its ssh connection stays open,
the run names it and does not wait for it any longer. It must have been seen before
and be missing twice, 15 seconds apart. `drive` then goes on as after any lost
worker. A slot of `go` that had finished its script counts as finished, and its
results are copied. When the host cannot tell (it needs `ps`), the run says so and waits.

`cancel!` reaps the workers tagged with the run's own job id, here and on the
hosts listed in `kit.hosts`. `setup cleanup --job-id ID` does the same for
that job id on the listed hosts. Nothing here ends the workers of every run on
a host.

DistSSHKit does not install a terminal command. When that package is
installed, `julia -m DistSSHKit` is the same entry.

The longer guide is the
[DistSSHKit manual](https://yamanori99.github.io/DistSSHKit.jl/stable/).

## Install

```julia
pkg> add DistSSHRun
```

Julia **1.13+**. Hosts need **`ssh`**. Collect, `collect!`, and go slot
pull-back use stdlib Tar over SSH. The remote Julia executable is `--julia`,
or auto-detect. Original mtimes are not kept. Pull-back `touch`es extracted
files. A git repository among the results is not copied: every `.git`, and a
file `HEAD` that git would take for the head of a repository. The other results
are copied, and a warning names what stayed on the host. Results are also not
written into a git repository of this machine. Ship does not `touch`; files keep the extract-time mtime. A
non-executable file arrives as mode `0644`, and an executable file as
`0755`. `setup ship-tree` ships regular files read-only: `0444` by
default and `0555` when the source had execute permission, in a folder
`ships/ID` that only your account on the host can open; the deploy
record’s `content_tree_hash` still detects content or mode drift. A
symlink that points outside the copied tree is refused.
`push_cache!` uses stdlib Tar over SSH and needs a remote Julia executable
(`--julia`, or auto-detect) that can load stdlib `Tar` and `SHA`. Ship uses
stdlib Tar over SSH and needs **`git`** on the controller to read
`.gitignore`.

`setup ship-tree` walks the
ship root and applies each directory's `.gitignore` (case-sensitive).
`.git/info/exclude`, `core.excludesFile`, and a `.gitignore` above the
project directory are not used. The controller's `git` matches the rules, and
the project does not have to be a git repository. The tar root is that
project directory when every path dependency stays inside it. A relative
path dependency outside it, or a workspace member, is shipped under the
common ancestor so the relative path still resolves. The recorded project
path is `ships/<ship_id>/src/` plus that relative directory. An absolute
`[sources]` path, or a layout that would root the tar at `$HOME` or `/`,
is an error. A parent `.gitignore` does not drop a declared path dependency.
Files that dependency's own `.gitignore` excludes are left out. A workspace
member also ships the workspace `Project.toml` and the shared Manifest.
Sibling workspace members are not walked. `--extra-file PATH` may be
repeated; this version accepts one file and a second is an error
(`more than one extra file is not yet supported`). `setup!`, `sync!`, and
`ship_tree!` take `extra_files::Vector{String}` with that same error. The file
is stored at `_distsshrun_external/<basename>` under the remote project. A
symlink is followed once: the archive name is the link name and the bytes
are the target. Siblings of that file are not sent. `Project.toml`,
`Manifest.toml`, and `LocalPreferences.toml` ship also when `.gitignore` names
them, because the hosts need them to load the same packages; `ship-tree` names
each one. A file that git ignores by another rule (`core.excludesFile`,
`.git/info/exclude`, a `.gitignore` above the project, or upper and lower case)
ships, and `ship-tree` names it before it sends anything. A named pipe or a
socket cannot ship and is named too. A file over 50 MiB, or a send list over
100 MiB, prints a warning (`DISTSSH_SHIP_WARN_FILE_BYTES`,
`DISTSSH_SHIP_WARN_TOTAL_BYTES`; an invalid value is an error). The 256 MiB
cap still stops the ship. Declared inputs are
left out of the tar and recorded in `run.toml`; they are not a way to send
gitignored trees such as `data/`. `--extra-file` is one extra file, not a
directory. Controller-local result copies are not visible to remote scripts.
`ship-tree`, `go`, and `drive` name the files that `.gitignore` keeps from the
hosts, first those whose name is in the script or in `src/`. The project files
above, `.DS_Store`, editor folders, `*.cov`, `*.mem`, results of a run, and
declared inputs are not named.
Put `.distssh/` in the project `.gitignore` (this repository already does).
Ship skips that directory by name; git still tracks it if you add it.
`ship_send_list(root)` is that path list for the directory it is
given. It is public and is not exported. `git_send_list` is the list
that git gives for a work tree; `setup` does not use it. Extract is into
`<remote_root>/ships/<ship_id>/src/` (`ship_id` is UTC plus 6 hex). The same leaf also gets an empty
`<remote_root>/ships/<ship_id>/out/`. A repeated host is refused. A missing
`remote_root` is created when safe: a `~/…` layout may create components
under the remote home with mode `700`; an absolute path requires its parent
and creates only the final component (same rule as `setup remote-root`).
A symlink at the target, unsafe ownership or permissions, `/`, a single
directory under `/` (for example `/scratch`), a path with `.` or `..`, this
machine's home, and the remote home itself are refused. Existing ancestor
directory symlinks are followed; components this operation creates must not
be symlinks. Existing directories are not chmod'd. Transfer failure after
create leaves the safe directory. Run-time `sync=` on
`go!` / `drive!` / `pipeline!` / detached `execute!` is an error; deploy with
[`sync!`](@ref) / [`setup!`](@ref) or CLI `setup` first. Ship with
`setup!` / `setup ship-tree`, including one outside script as `extra_files`
/ `--extra-file`, then `execute!(…; ship_id=id)` or `go` / `drive --ship-id ID`
with that same local script. The remote command is
[`remote_script_path`](@ref DistSSHRun.remote_script_path) (`_distsshrun_external/<basename>` under the
selected project). The `go` / `drive` CLI does not take `--ship-tree`: run
`setup ship-tree`, then `setup instantiate`, then `go` / `drive` with
`--ship-id ID`.
Later `setup instantiate` / `doctor --deploy` / `go` / `drive` select a
shipped run with `--ship-id ID` (or `ship_id=` on `setup!` / `go!` / `drive!`),
else the deploy record on the hosts (`.distssh/deploy.toml` under the deploy
root, written by the last `setup ship-tree` there), else the local
`.distssh/last-ship.toml` written after a
successful ship, else a git checkout that has `Project.toml` at the deploy
root on every host. Without `--ship-id`, `go` and `drive` stop before they start
the script when the selected ship is not the tree of this project: another
project was sent to the same deploy root (it has one deploy record), or this
project changed after it was sent. Give each project its own `--deploy-root`.
The results and log directories of the run itself do not count. Both commands
also compare the files on each host with the ship and stop when one changed
there. With `--ship-id` of a ship that the deploy record does not describe,
there is no list of files to compare, and the run says so. When a `go` with
head slots and remote slots ends and this project has changed since the start,
it fails (`failed_step` is `"code"`) and keeps the results. A successful delete
clears that local record for the matching deploy root. `go` / `drive` do not
copy on run (`--git-sync` / `--ship-tree` were removed); deploy with
`setup ship-tree` first. DistSSHRun does not update a git checkout on a host;
update it there yourself, or ship. Lexical
latest `runs/*/src` is not used. An explicit
ID is validated on every host and never falls back. After extract, the remote
leaf `run.toml` records `complete = true` and the shipped `content_tree_hash`
(Git tree hash of the tar contents; transfer finished, not a fresh remote
re-hash). Selection requires DistSSHRun ownership, `complete = true`,
`algorithm = "git-sha1"`, and a 40-digit hex hash on every host. Incomplete
or legacy leaves are not selectable. Collect recovery with
`DISTSSH_RUN_DIR` uses that execution's `provenance.selection` instead of a
newer last-ship record. A recorded `content_tree_hash` there must match
the selected remote stamp. A local last-ship record without a matching
40-digit hash is not used. `doctor --deploy` still prints SSH diagnostics
when selection cannot probe, then fails closed if the ship id is invalid. `--rsync` was removed in 0.2.0. Workers `--project=` that tree.
`pack_ship_tree`, `pack_shipment`, and `ship_project_to_dest` send the same
verified tar as worker ship to a caller-chosen remote directory (DistSSHQueue
can call this for client→qhost staging). They do not create `ships/`, write Run
`run.toml`, or instantiate. Pass an explicit `transfer_id` when the consumer
needs a stage job id in `shipment.toml`; use `ShipmentReceipt.content_tree_hash`
as the shipped-tree id (not lexical-latest under the stage parent).
`ship_tree!(project, hosts, deploy_root)` packs with `DistSSHShip.pack_tree`
(declared-input omission and warnings), ships into `ships/<ship_id>/src/`, then
deletes the temporary pack directory. `ship_tree!(pack, hosts, deploy_root)`
sends an existing [`Shipment`](@ref DistSSHRun.DistSSHShip.Shipment) without repacking or
deleting it (a pack from a project with declared inputs is refused; use the
project method). After `DistSSHShip.ship`, files under `<dest>/.distssh/`
(for example `shipment.toml`) are remote metadata and are **not** part of
`content_tree_hash`; any code that re-hashes an extracted tree must exclude
`.distssh/`. The tar is `ship.tar` under the pack directory. Sending refuses
depot preferences, re-hashes the tar immediately before transfer, and throws
`ArgumentError` when the hash differs or the tar is missing. The `Shipment`
method defaults `confirm=false`; the project method confirms unless disabled.
`provenance=false` does not keep the ship for controller `run.toml` in this
process. `setup ship-tree` still confirms unless `-y` is used.
`setup remote-root --deploy-root /absolute/path` creates that one
directory with mode `700`. Group and other write are cleared again after
`mkdir`. The parent must already exist. `~` and
`DISTSSH_REMOTE_PROJECT_ROOT` are not a source for this command.
Confirmation is required unless `-y` is used.
The directory must be owned by the SSH user and must not be group-writable
or world-writable. No marker file is written, and `ships/` is not created.
Controller provenance lives under `DISTSSH_RUN_DIR/run.toml`
(`writer = "DistSSHRun x.y.z"`; readers require the same `major.minor`). When the run that wrote
this file shipped a tree, `provenance.selection` records `content_tree_hash`
(`git-sha1`) and `ship_id` (the remote `ships/<ship_id>/` leaf). An absent
or empty key means that ship was not recorded. `result_content_tree_hash`
and `result_ship_id` read those strings from a `DriveResult`,
`GoResult`, or `DistSSHJobResult`. They also read a `:ship_tree` `SyncResult`
and a `ShipTreeResult`. A `SyncResult` from any other mode returns `nothing`
for both. `result_run_dir` reads
`DISTSSH_RUN_DIR` from those results and from `DetachedProcess`. Each remote
`ships/<ship_id>/` also gets a minimal `run.toml` with only `writer` and
`kind = "ship"` so `setup delete` can refuse a Ship leaf
that is not DistSSHRun-owned. That stamp is not controller provenance.
`setup prune` searches `.distssh` (and legacy `.distsshkit`) candidates and applies the same
ownership check there; it does not inspect those Ship leaves. Older leaves
without that file still use structural checks only. DistSSHQueue
`teardown` is a different command; it may reuse the same remote stamp later.
Unknown keys are ignored when reading. A ship that sees
`.distssh/inputs.toml` writes those inputs into this run's `run.toml`.
With hashing on, it also writes a manifest under `inputs/<sha256>.manifest`.
The file name is the SHA-256 of `ncodeunits(name):name`, a newline, and the
host. Each line is `hex *path`. A regular file is the SHA-256 of its bytes.
A symlink is the SHA-256 of its link text and is not followed.
`sha256sum -c` follows the symlink and normally reports `FAILED`; use
`check_input_manifest` to verify symlink rows. A declared path that is a
symlink to a file is recorded as that link, not as the target bytes.
A link target with a tab or newline is refused, including when the
declared path itself is a symlink. A path with a backslash is refused.
`check_input_manifest(manifest, root)` checks both and resolves each
path component by NFC form when the filesystem kept NFD. `sha256sum -c`
opens paths literally, so use `check_input_manifest` for those trees.
`hash = false` records only stat fields in `run.toml` and does not write
a manifest. A later ship into the same run directory replaces the row
for the same input name and host. Standalone `setup ship-tree` waits
for hashing before it returns. `go` / `drive` do not copy on run;
hashing for a ship finishes under `setup ship-tree` before selection.
`setup ship-tree` keeps what it found in `.distssh/shipped-inputs/` of the project.
`outputs` is reserved and not written. There is no
`run.private.toml`; public records keep relative paths and aliases only.

When a run is stopped (Ctrl-C, `cancel!`, an item that fails, a controller that
dies), the programs that its script started, such as with `run`, end with it.
They get SIGTERM after the `catch` and `finally` of the script, and SIGKILL 3 s
later. To let one go on after a stop, give it a session of its own:
``run(detach(`program`); wait = false)`` in Julia, or `setsid` in a shell. When
the script ends by itself, a program that it leaves running is only named.

`cancel!` records how the stop ended. `DistSSHJobResult.stop`
is `:within_grace` when the process exited after one SIGINT and before
SIGTERM, `:sigterm` or `:sigkill` when that `interrupt_grace` window ended
and the ladder escalated, and `:no_sigint` when `interrupt_grace` was 0.
`nothing` means this call did not run the ladder. The same string is `stop`
in `kit.result`. When the kit run directory already has this package's
`run.toml`, `stop` is set there too. `cancel!(run_dir)` finds that directory
from `kit.run_dir` next to `kit.pid`. A `run.toml` in the artifact
`output_dir` or log directory is left alone unless the supplied
`output_dir` already holds this package's `run.toml`; `cancel!(run_dir)`
updates that file. `schema` stays 1. Read it from
the return value or from `kit_result_from_dir` / `read_kit_run_toml`.

The remote login shell (`$SHELL`) must be POSIX-compatible (`sh`, `bash`,
`dash`, or `zsh`). `ssh host command` runs that shell as `$SHELL -c`, not
as a login shell. Distributed's `SSHManager` starts workers with `sh -l -c`,
and that wrap cannot be changed. `fish` and `csh` are unsupported. `fish`
can silently change quoting (a backslash inside single quotes). An SSH
name that starts with `-`, including `user@-host`, is rejected. A host or
remote path that contains a control character (NUL, newline, or any other)
is rejected. See `julia -m DistSSHRun help setup`.

## Commands

`doctor --deploy` fails when the worker Julia patch or prerelease differs
from this process. A build suffix alone still passes.
`--ignore-julia-version` turns that skew into a warning. `go` and
`drive` compare the full VERSION string and the Julia commit. `up`
runs `juliaup update` even when the channel name already matches.

```bash
julia -m DistSSHRun doctor --deploy host1
julia -m DistSSHRun go SCRIPT.jl
julia -m DistSSHRun drive --head-workers 2 SCRIPT.jl
julia -m DistSSHRun drive --head-workers 2 --hosts '2*host1' SCRIPT.jl
julia -m DistSSHRun go --head-slots 2 SCRIPT.jl
julia -m DistSSHRun hostinfo
julia -m DistSSHRun pool
```

```julia
using DistSSHRun
go!("job.jl")
```

A script for `drive` defines `main()` without arguments. `drive` loads the script,
starts the workers, and then calls `main()`. Code outside of `main()` runs before
the workers start, on this machine only. A script without `main()` is an error.
Two more functions are called when the script has them: `init_output_dir!(args)`
before the workers start, and `prepare_workers!()` before `main()`. One of these
names with other arguments is an error.

## Collect, worker env, and provenance

`drive` collect after `main()` takes files that were written, moved, or copied
to the collect root after this run's sentinel, also when they kept an old file
time (`cp -p`, `mv`). Two results whose names are one file on this machine's
disk (`Result.txt` and `result.txt` on most Macs) are an error: the second one
stays on its host, and `drive` or `go` fails.
The default root is `--output-dir`, else
`{script}/.distssh/drive/<stem>_<UTC>/`. Files written under the project
(for example `data/sims`) are not collected unless
`DISTSSH_COLLECT_DIRS` lists those directories (colon-separated,
relative to the project root or absolute). Example in the driver:
`ENV["DISTSSH_COLLECT_DIRS"] = "data/sims"`. A second `drive --ship-id`
that does not rewrite those files prints `(nothing to collect)`. Use
`drive --collect-missing ROOT HOST...` with `--ship-id` to pull files that
already exist. A new `setup ship-tree` starts an empty tree; files left
from an earlier ship do not carry over.

Collecting replaces a local file only when a run left it there and nobody
changed it since. When a result of an earlier run was changed, `drive` stops
before the script starts and names the file. A new result stays out when the
file in its place is of another kind: made by hand, written here during the run,
or from another host in the same run (the same bytes from two hosts are fine). It
goes to `.distssh/not-copied/`, and `drive` fails with the names. The size and
the write time tell whether a file changed. `drive --collect-overwrite` still
replaces everything.

On a host, the slots of one `go` are in a `launch-<id>` folder that is new in
each run, inside the batch folder. `go` pull-back is the slot output directory only
(`DISTSSH_OUTPUT_DIR`). Project-relative files outside that slot stay
on the remote.

An input that is listed in `.distssh/inputs.toml` is not sent. Each host has its
own copy at the same path below the deploy root:

```toml
[[inputs]]
name = "params"
path = "data/params.csv"
```

`go` and `drive` compare the copies before the script starts. They stop when the
copies differ between the hosts, when one changed after `setup ship-tree`, or
when one is missing. The copy in this project is compared too when head slots or
head workers run. A copy with the same sizes and times as before is not read
again. Two keys change this for one input:

- `per_host = true`: each host has other data on purpose. Only a change after
  the ship stops the run.
- `hash = false`: the content is not compared. Each run says so.

Data that is not listed there is not noticed.

A results folder of `drive` outside the project has the same absolute path on every
machine. When a host does not have it and cannot create it, `drive` says that
nothing is collected from there. Workers cannot write to it on that host either.

Julia does not tell a script that a disk is full: `write` returns, and the file
is empty or cut. `go` and `drive` therefore write a test file of 1 MiB where the
results go, on each host and here, before the script starts and after it ends.
When it fails before, the script does not start. When it fails after, the results
are copied and the run fails (`failed_step` of `go` is `"disk"` when nothing else
failed). `drive --best-effort` names the place and ends with exit code 0, as it does
when results could not be copied. When a host does not answer the test after the
script, the run says so, and the results of the other hosts are copied.

A large file that does not fit can leave the space free, so the test at the end
passes. Results with 0 bytes are therefore named at the end of the output, with
the space that was left. That alone does not fail the run, because an empty file
can be right. A disk that was full only for a while in between is not noticed: a
result that was cut then looks like any other.

SSH workers and `go` slots receive `JULIA_PROJECT`, `JULIA_LOAD_PATH`,
`JULIA_NUM_THREADS`, optional BLAS/OMP thread variables, and when a rank
or job id is set `DISTSSH_JOB_SEED`, `DISTSSH_WORKER_RANK`,
`DISTSSH_WORKER_SEED`, and `DISTSSH_JOB_ID`. `go` also sets
`DISTSSH_OUTPUT_DIR` to the slot directory. Other controller
environment variables are sent only when you name them: `--env NUM_SAMPLES`,
once for each name (`forward_env = ["NUM_SAMPLES"]` in the API). The value is the
one that is set where you start the run. It goes through ssh to the Julia process that runs your
code, and is not on a command line there. It is set after that process has
started, so a variable that Julia or a system library reads at its own start,
such as `LD_LIBRARY_PATH`, has no effect this way.

Code like `get(ENV, "NUM_SAMPLES", "1000")` would use its default on a host that
does not have the variable. `go` and `drive` therefore stop before the script runs when
the code reads a variable that is set here and not on a host. A detached run
stops when the variable would not reach it. Pass `--env NUM_SAMPLES`, or
`unset NUM_SAMPLES` here when the run must not use it. A variable that is set on both sides with
different values is not an error, because a host can have its own.

The names are found by reading the code: the script, the `src/` of the project,
and the files that these include by a literal path. Some reads are not found:

- a name that is computed, such as `ENV[k]`
- a read in another package

These names are never reported: `LANG`, `LC_*`, `TERM`, `DISPLAY`, `SSH_*`,
`JULIA_*`, `DISTSSH_*`, and the thread variables that a launch sets. A package
that reads a variable into a `const` keeps the value from when it was
precompiled, on every machine. `--env` does not change that.

Results are copied as soon as the script ends. A process that the script started
and did not wait for can still be writing then, and its file arrives cut off,
without an error. Wait for such a process before the script ends (`wait(proc)`,
or `run` without `wait = false`). `go` and `drive` do not wait for it. They warn
and name the processes that are left. Not seen are a process that made its own
session (`detach`, a daemon), and one that a shell left in the background on this
machine or in a `drive`.

`.git` is not shipped. After `setup ship-tree`, the remote
`ships/<ship_id>/run.toml` (one directory above `src/`) records `ship_id` and
`content_tree_hash`. That file is the supported place for a worker-side
script to read those values. A git walk from the deploy path can report
some other repository.

## Passwords, keys, and other users

- The arguments of a script are in the log, and other users of a host can see them
  in its list of processes. Pass a password or a token with `--env NAME`: only its
  name is in the command line and in the log.
- `setup ship-tree` names files whose names are usual for passwords or private keys
  (`.env`, `*.pem`, `*.key`, `id_ed25519`, and others). It sends them all the same.
  To keep one from the hosts, name it in the `.gitignore` of the project.
- Workers and their tunnels listen on 127.0.0.1. Other users of that machine can
  open a connection there, and the cookie of Distributed keeps them out. It is
  random, unless the script seeds the generator and starts Distributed itself
  before it calls `drive!`.
- `drive` ends workers that an earlier run left, on the hosts that
  `.distssh/launches/` in the project names. A project folder from someone else can
  name hosts there, so look into it before you run it.

## Continue a stopped `drive`

`drive` does not take up a run that stopped, and it refuses an `--output-dir` that
has files: old results could be taken for new ones. The script can keep its finished
parts itself, one file for each item, in a folder outside of the project and of
`--output-dir`:

```julia
using Distributed, Serialization

@everywhere compute(i) = i^2    # the long calculation of one item

function main()
    parts = ENV["PARTS"]        # an absolute path on this machine
    mkpath(parts)
    file(i) = joinpath(parts, "$i.jls")
    todo = filter(i -> !isfile(file(i)), 1:1000)
    asyncmap(todo; ntasks = nworkers()) do i
        result = remotecall_fetch(compute, default_worker_pool(), i)
        serialize(file(i) * ".tmp", result)
        mv(file(i) * ".tmp", file(i))    # a file with the final name is whole
    end
    all_results = [deserialize(file(i)) for i in 1:1000]
    write(joinpath(ENV["DISTSSH_OUTPUT_DIR"], "sum.txt"), string(sum(all_results)))
end
```

```bash
PARTS=/data/parts julia -m DistSSHRun drive --env PARTS --output-dir out/1 '2*host1' job.jl
# It stopped. The same command with a new output folder does the items that are missing:
PARTS=/data/parts julia -m DistSSHRun drive --env PARTS --output-dir out/2 '2*host1' job.jl
```

Use a new parts folder after a change of the code or of an input. `drive` does not
compare the parts with either.

## Delete and prune

`setup delete` and `setup prune` remove a remote tree only when
`--confirm-path` is the path that command prints. `-y`, `--yes`, and
`DISTSSH_YES` do not authorize those two modes. Without that flag and
without `-y`, the command still asks you to type `delete` or `prune`.

To see first what would go, add `--dry-run`. It asks every host, makes the
same checks, prints each path with its size, and removes nothing. It needs no
`--confirm-path`, and `--quiet` does not hide the list. `setup cleanup --dry-run`
lists the processes in the same way. From Julia: `setup!(session, :prune; dry_run = true)`.

`delete` also refuses when a present `ships/<ship_id>/run.toml` under the
deploy root is not DistSSHRun-owned, including a symlink `ships/` or a
symlink directly under `ships/`. The confirmed path may be a git-work-tree
ancestor of that deploy root; the stamp check still uses the deploy root.
`delete` also refuses a directory that setup did not make (no
`ships/<ship_id>/run.toml` and no `.distssh/deploy.toml` in the deploy root),
one that holds another deploy root, and one that a run still uses: a live
output lock, or a Julia process on that host whose command line names a path in
it. An empty directory is removed. A tree without those files, such as a
checkout you made yourself, has to be removed by hand.
`prune` uses the same ownership rule on `.distssh` and legacy `.distsshkit`
candidates. A
missing stamp (older trees) still uses structural checks only.

`prune` refuses a folder that a live run holds with its output lock
(`.distssh.lock`): the results folders of a `drive` on each host, a `go` slot
(until its results are collected), and the `runs/<kind>/<leaf>` folder of a run on the machine where it runs. A
folder in `.distssh` that only your script knows about has no lock. Wait until
such a run has ended. The lock names the machine that started the run. When that
run ended without collecting (it was killed), run `prune` from that machine.

From Julia, `setup!(session, :delete; confirm_path)` and `:prune` follow
the same rule. `session.yes` does not delete. One SSH host accepts a
`String`. More than one host needs a `Dict` whose keys are the configured
host aliases. A host with no key is left in place. An unknown key is an
error. A mismatch throws `ConfirmPathMismatch`. Do not copy the target out
of that error into a retry. See `help setup`. `teardown` is DistSSHQueue,
not this package.
