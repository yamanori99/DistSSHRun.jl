## Source churn

Lines are non-blank `*.jl` under `src/` and `lib/*/src/`, grouped by package and area.
Columns use git history through `55deffc` as of 2026-12-10 (JST).
Areas list only directories that hold at least one `*.jl` directly and show any 7d or 30d added/deleted lines.

**(root files)** lists `.jl` files sitting directly in a package `src/` directory, not in a subfolder.

![30-day churn summary](charts/churn-summary.png)

![Weekly churn](charts/churn-weekly.png)

![Net churn heatmap](charts/churn-heatmap.png)

Interactive charts (hover for values): [summary](charts/churn-summary.html) · [weekly](charts/churn-weekly.html) · [heatmap](charts/churn-heatmap.html).

### DistSSHBase
| area | files | LOC | +7d | −7d | net7 | +30d | −30d | net30 | %≥30d old | last touch |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| ssh/ | 9 | 2269 | 0 | 0 | 0 | 997 | 262 | 735 | 65.6 | 2026-11-24 |
| hosts/ | 6 | 1097 | 0 | 0 | 0 | 584 | 158 | 426 | 57.2 | 2026-11-24 |
| (root files) | 7 | 453 | 0 | 0 | 0 | 426 | 14 | 412 | 15.6 | 2026-11-24 |
| procs/ | 3 | 275 | 0 | 0 | 0 | 299 | 5 | 294 | 0.0 | 2026-11-24 |
| messages/ | 4 | 403 | 0 | 0 | 0 | 91 | 25 | 66 | 81.7 | 2026-11-22 |
| DistSSHBase.jl | 1 | 91 | 0 | 0 | 0 | 77 | 24 | 53 | 26.5 | 2026-11-24 |

*(root files)*: cli.jl, component_id.jl, component_src.jl, env.jl, namespace.jl, record_writer.jl, tool_require.jl.

### DistSSHHeartbeat
| area | files | LOC | +7d | −7d | net7 | +30d | −30d | net30 | %≥30d old | last touch |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| (root files) | 5 | 204 | 0 | 0 | 0 | 33 | 25 | 8 | 88.3 | 2026-11-24 |
| DistSSHHeartbeat.jl | 1 | 22 | 0 | 0 | 0 | 3 | 2 | 1 | 89.3 | 2026-11-13 |

*(root files)*: config.jl, deliver.jl, monitor.jl, worker.jl, worker_source.jl.

### DistSSHRun
| area | files | LOC | +7d | −7d | net7 | +30d | −30d | net30 | %≥30d old | last touch |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| infra/ | 26 | 10482 | 0 | 0 | 0 | 6418 | 1847 | 4571 | 54.4 | 2026-11-24 |
| (root files) | 11 | 5555 | 0 | 0 | 0 | 1894 | 1443 | 451 | 78.8 | 2026-11-24 |
| core/drive/ | 12 | 3450 | 0 | 0 | 0 | 1333 | 832 | 501 | 74.9 | 2026-11-24 |
| argv/ | 8 | 2525 | 0 | 0 | 0 | 1157 | 691 | 466 | 66.3 | 2026-11-24 |
| drive/ | 7 | 2160 | 0 | 0 | 0 | 945 | 700 | 245 | 74.6 | 2026-11-23 |
| options/ | 9 | 1206 | 0 | 0 | 0 | 1280 | 116 | 1164 | 8.3 | 2026-11-23 |
| core/setup/ | 10 | 4358 | 0 | 0 | 0 | 1077 | 264 | 813 | 80.4 | 2026-11-24 |
| cli/ | 15 | 1157 | 0 | 0 | 0 | 492 | 352 | 140 | 73.5 | 2026-11-24 |
| messages/ | 3 | 2632 | 0 | 0 | 0 | 576 | 265 | 311 | 80.9 | 2026-11-24 |
| DistSSHRun.jl | 1 | 560 | 0 | 0 | 0 | 203 | 128 | 75 | 73.4 | 2026-11-24 |
| core/ | 1 | 172 | 0 | 0 | 0 | 214 | 28 | 186 | 0.0 | 2026-11-23 |

*(root files)*: DistSSHRun/drive.jl, DistSSHRun/execute.jl, DistSSHRun/execute_envelope.jl, DistSSHRun/go.jl, DistSSHRun/heartbeat_module.jl, DistSSHRun/hostinfo.jl, DistSSHRun/pool.jl, DistSSHRun/provenance.jl, DistSSHRun/setup.jl, DistSSHRun/ship_module.jl, DistSSHRun/up_module.jl.

### DistSSHShip
| area | files | LOC | +7d | −7d | net7 | +30d | −30d | net30 | %≥30d old | last touch |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| (root files) | 8 | 2075 | 0 | 0 | 0 | 1200 | 356 | 844 | 70.7 | 2026-11-24 |
| DistSSHShip.jl | 1 | 56 | 0 | 0 | 0 | 49 | 26 | 23 | 68.3 | 2026-11-24 |

*(root files)*: contain.jl, deps.jl, pack.jl, project.jl, record.jl, select.jl, ship.jl, tree_manifest.jl.


### Removed paths
Paths with churn in the window but no file at HEAD.
| package | path | +30d | −30d | last touch |
| --- | --- | ---: | ---: | --- |
| DistSSHRun | `src/DistSSHRun/argv/ride_args.jl` | 54 | 265 | 2026-11-21 |
| DistSSHRun | `src/DistSSHRun/infra/script_scan.jl` | 0 | 315 | 2026-11-21 |
| DistSSHRun | `src/DistSSHRun/ride.jl` | 245 | 1109 | 2026-11-21 |
| DistSSHRun | `src/cli/ride.jl` | 79 | 160 | 2026-11-21 |
| DistSSHRun | `src/cli/ride/_using.jl` | 0 | 9 | 2026-11-21 |