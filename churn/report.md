## Source churn

Lines are non-blank `*.jl` under `src/` and `lib/*/src/`, grouped by package and area.
Columns use git history through `7f3a4a8` as of 2026-12-09 (JST).
Areas list only directories that hold at least one `*.jl` directly and show any 7d or 30d added/deleted lines.

**(root files)** lists `.jl` files sitting directly in a package `src/` directory, not in a subfolder.

![30-day churn summary](charts/churn-summary.png)

![Weekly churn](charts/churn-weekly.png)

![Net churn heatmap](charts/churn-heatmap.png)

Interactive charts (hover for values): [summary](charts/churn-summary.html) · [weekly](charts/churn-weekly.html) · [heatmap](charts/churn-heatmap.html).

### DistSSHBase
| area | files | LOC | +7d | −7d | net7 | +30d | −30d | net30 | %≥30d old | last touch |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| ssh/ | 9 | 2269 | 0 | 0 | 0 | 1029 | 276 | 753 | 64.3 | 2026-11-24 |
| hosts/ | 6 | 1097 | 0 | 0 | 0 | 585 | 159 | 426 | 56.6 | 2026-11-24 |
| (root files) | 7 | 453 | 0 | 0 | 0 | 426 | 14 | 412 | 15.6 | 2026-11-24 |
| procs/ | 3 | 275 | 0 | 0 | 0 | 299 | 5 | 294 | 0.0 | 2026-11-24 |
| messages/ | 4 | 403 | 0 | 0 | 0 | 95 | 29 | 66 | 81.7 | 2026-11-22 |
| DistSSHBase.jl | 1 | 91 | 0 | 0 | 0 | 77 | 24 | 53 | 25.5 | 2026-11-24 |

*(root files)*: cli.jl, component_id.jl, component_src.jl, env.jl, namespace.jl, record_writer.jl, tool_require.jl.

### DistSSHHeartbeat
| area | files | LOC | +7d | −7d | net7 | +30d | −30d | net30 | %≥30d old | last touch |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| (root files) | 5 | 204 | 0 | 0 | 0 | 248 | 25 | 223 | 88.3 | 2026-11-24 |
| DistSSHHeartbeat.jl | 1 | 22 | 0 | 0 | 0 | 30 | 2 | 28 | 89.3 | 2026-11-13 |

*(root files)*: config.jl, deliver.jl, monitor.jl, worker.jl, worker_source.jl.

### DistSSHRun
| area | files | LOC | +7d | −7d | net7 | +30d | −30d | net30 | %≥30d old | last touch |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| infra/ | 26 | 10482 | 0 | 0 | 0 | 8221 | 1994 | 6227 | 47.5 | 2026-11-24 |
| (root files) | 11 | 5555 | 0 | 0 | 0 | 2180 | 1514 | 666 | 77.3 | 2026-11-24 |
| argv/ | 8 | 2525 | 0 | 0 | 0 | 1685 | 891 | 794 | 64.5 | 2026-11-24 |
| core/drive/ | 12 | 3450 | 0 | 0 | 0 | 1504 | 914 | 590 | 74.2 | 2026-11-24 |
| drive/ | 7 | 2160 | 0 | 0 | 0 | 1153 | 822 | 331 | 73.3 | 2026-11-23 |
| core/setup/ | 10 | 4358 | 0 | 0 | 0 | 1251 | 298 | 953 | 78.2 | 2026-11-24 |
| options/ | 9 | 1206 | 0 | 0 | 0 | 1312 | 121 | 1191 | 8.3 | 2026-11-23 |
| cli/ | 15 | 1157 | 0 | 0 | 0 | 631 | 403 | 228 | 72.8 | 2026-11-24 |
| messages/ | 3 | 2632 | 0 | 0 | 0 | 582 | 268 | 314 | 80.9 | 2026-11-24 |
| DistSSHRun.jl | 1 | 560 | 0 | 0 | 0 | 214 | 131 | 83 | 73.3 | 2026-11-24 |
| core/ | 1 | 172 | 0 | 0 | 0 | 214 | 28 | 186 | 0.0 | 2026-11-23 |

*(root files)*: DistSSHRun/drive.jl, DistSSHRun/execute.jl, DistSSHRun/execute_envelope.jl, DistSSHRun/go.jl, DistSSHRun/heartbeat_module.jl, DistSSHRun/hostinfo.jl, DistSSHRun/pool.jl, DistSSHRun/provenance.jl, DistSSHRun/setup.jl, DistSSHRun/ship_module.jl, DistSSHRun/up_module.jl.

### DistSSHShip
| area | files | LOC | +7d | −7d | net7 | +30d | −30d | net30 | %≥30d old | last touch |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| (root files) | 8 | 2075 | 0 | 0 | 0 | 2572 | 356 | 2216 | 54.6 | 2026-11-24 |
| DistSSHShip.jl | 1 | 56 | 0 | 0 | 0 | 89 | 26 | 63 | 50.8 | 2026-11-24 |

*(root files)*: contain.jl, deps.jl, pack.jl, project.jl, record.jl, select.jl, ship.jl, tree_manifest.jl.


### Removed paths
Paths with churn in the window but no file at HEAD.
| package | path | +30d | −30d | last touch |
| --- | --- | ---: | ---: | --- |
| DistSSHRun | `src/DistSSHRun/argv/ride_args.jl` | 101 | 267 | 2026-11-21 |
| DistSSHRun | `src/DistSSHRun/drive/runtime/heartbeat.jl` | 0 | 49 | 2026-11-09 |
| DistSSHRun | `src/DistSSHRun/infra/script_scan.jl` | 0 | 315 | 2026-11-21 |
| DistSSHRun | `src/DistSSHRun/ride.jl` | 259 | 1114 | 2026-11-21 |
| DistSSHRun | `src/cli/ride.jl` | 83 | 161 | 2026-11-21 |
| DistSSHRun | `src/cli/ride/_using.jl` | 0 | 9 | 2026-11-21 |