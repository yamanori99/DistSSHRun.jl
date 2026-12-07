## Source churn

Lines are non-blank `*.jl` under `src/` and `lib/*/src/`, grouped by package and area.
Columns use git history through `dce65d1` as of 2026-12-07 (JST).
Areas list only directories that hold at least one `*.jl` directly and show any 7d or 30d added/deleted lines.

**(root files)** lists `.jl` files sitting directly in a package `src/` directory, not in a subfolder.

![30-day churn summary](charts/churn-summary.png)

![Weekly churn](charts/churn-weekly.png)

![Net churn heatmap](charts/churn-heatmap.png)

Interactive charts (hover for values): [summary](charts/churn-summary.html) · [weekly](charts/churn-weekly.html) · [heatmap](charts/churn-heatmap.html).

### DistSSHBase
| area | files | LOC | +7d | −7d | net7 | +30d | −30d | net30 | %≥30d old | last touch |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| ssh/ | 9 | 2269 | 0 | 0 | 0 | 1039 | 318 | 721 | 62.9 | 2026-11-24 |
| hosts/ | 6 | 1097 | 0 | 0 | 0 | 1062 | 220 | 842 | 21.8 | 2026-11-24 |
| (root files) | 7 | 453 | 0 | 0 | 0 | 426 | 14 | 412 | 15.6 | 2026-11-24 |
| procs/ | 3 | 275 | 0 | 0 | 0 | 299 | 5 | 294 | 0.0 | 2026-11-24 |
| messages/ | 4 | 403 | 0 | 0 | 0 | 106 | 57 | 49 | 79.6 | 2026-11-22 |
| DistSSHBase.jl | 1 | 91 | 0 | 0 | 0 | 79 | 24 | 55 | 25.5 | 2026-11-24 |
| argv/ | 1 | 31 | 0 | 0 | 0 | 1 | 1 | 0 | 97.4 | 2026-11-08 |

*(root files)*: cli.jl, component_id.jl, component_src.jl, env.jl, namespace.jl, record_writer.jl, tool_require.jl.

### DistSSHHeartbeat
| area | files | LOC | +7d | −7d | net7 | +30d | −30d | net30 | %≥30d old | last touch |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| (root files) | 5 | 204 | 0 | 0 | 0 | 248 | 25 | 223 | 0.0 | 2026-11-24 |
| DistSSHHeartbeat.jl | 1 | 22 | 0 | 0 | 0 | 30 | 2 | 28 | 0.0 | 2026-11-13 |

*(root files)*: config.jl, deliver.jl, monitor.jl, worker.jl, worker_source.jl.

### DistSSHRun
| area | files | LOC | +7d | −7d | net7 | +30d | −30d | net30 | %≥30d old | last touch |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| infra/ | 26 | 10482 | 0 | 0 | 0 | 8255 | 1996 | 6259 | 34.9 | 2026-11-24 |
| (root files) | 11 | 5555 | 0 | 0 | 0 | 2469 | 1701 | 768 | 70.6 | 2026-11-24 |
| argv/ | 8 | 2525 | 0 | 0 | 0 | 1885 | 956 | 929 | 45.6 | 2026-11-24 |
| core/drive/ | 12 | 3450 | 0 | 0 | 0 | 1533 | 1029 | 504 | 72.1 | 2026-11-24 |
| drive/ | 7 | 2160 | 0 | 0 | 0 | 1159 | 851 | 308 | 69.9 | 2026-11-23 |
| core/setup/ | 10 | 4358 | 0 | 0 | 0 | 1530 | 384 | 1146 | 74.7 | 2026-11-24 |
| options/ | 9 | 1206 | 0 | 0 | 0 | 1314 | 132 | 1182 | 6.3 | 2026-11-23 |
| cli/ | 15 | 1157 | 0 | 0 | 0 | 648 | 454 | 194 | 65.3 | 2026-11-24 |
| messages/ | 3 | 2632 | 0 | 0 | 0 | 683 | 278 | 405 | 80.7 | 2026-11-24 |
| DistSSHRun.jl | 1 | 560 | 0 | 0 | 0 | 235 | 159 | 76 | 70.7 | 2026-11-24 |
| core/ | 1 | 172 | 0 | 0 | 0 | 214 | 28 | 186 | 0.0 | 2026-11-23 |

*(root files)*: DistSSHRun/drive.jl, DistSSHRun/execute.jl, DistSSHRun/execute_envelope.jl, DistSSHRun/go.jl, DistSSHRun/heartbeat_module.jl, DistSSHRun/hostinfo.jl, DistSSHRun/pool.jl, DistSSHRun/provenance.jl, DistSSHRun/setup.jl, DistSSHRun/ship_module.jl, DistSSHRun/up_module.jl.

### DistSSHShip
| area | files | LOC | +7d | −7d | net7 | +30d | −30d | net30 | %≥30d old | last touch |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| (root files) | 8 | 2075 | 0 | 0 | 0 | 2572 | 356 | 2216 | 0.0 | 2026-11-24 |
| DistSSHShip.jl | 1 | 56 | 0 | 0 | 0 | 89 | 26 | 63 | 0.0 | 2026-11-24 |

*(root files)*: contain.jl, deps.jl, pack.jl, project.jl, record.jl, select.jl, ship.jl, tree_manifest.jl.

### DistSSHUp
| area | files | LOC | +7d | −7d | net7 | +30d | −30d | net30 | %≥30d old | last touch |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| (root files) | 6 | 602 | 0 | 0 | 0 | 33 | 37 | -4 | 100.0 | 2026-11-07 |

*(root files)*: body.jl, hosts.jl, local.jl, remote.jl, status.jl, version.jl.


### Removed paths
Paths with churn in the window but no file at HEAD.
| package | path | +30d | −30d | last touch |
| --- | --- | ---: | ---: | --- |
| DistSSHSize | `lib/DistSSHSize/src/DistSSHSize.jl` | 0 | 14 | 2026-11-08 |
| DistSSHSize | `lib/DistSSHSize/src/body.jl` | 0 | 12 | 2026-11-08 |
| DistSSHSize | `lib/DistSSHSize/src/compute_worker_plan.jl` | 0 | 45 | 2026-11-08 |
| DistSSHSize | `lib/DistSSHSize/src/worker_plan.jl` | 0 | 112 | 2026-11-08 |
| DistSSHRun | `src/DistSSHRun/argv/ride_args.jl` | 102 | 268 | 2026-11-21 |
| DistSSHRun | `src/DistSSHRun/argv/size_args.jl` | 0 | 148 | 2026-11-08 |
| DistSSHRun | `src/DistSSHRun/argv/size_report.jl` | 0 | 134 | 2026-11-08 |
| DistSSHRun | `src/DistSSHRun/drive/runtime/heartbeat.jl` | 0 | 49 | 2026-11-09 |
| DistSSHRun | `src/DistSSHRun/drive/size.jl` | 0 | 67 | 2026-11-08 |
| DistSSHRun | `src/DistSSHRun/infra/script_scan.jl` | 0 | 315 | 2026-11-21 |
| DistSSHRun | `src/DistSSHRun/ride.jl` | 259 | 1114 | 2026-11-21 |
| DistSSHRun | `src/DistSSHRun/size/measure.jl` | 0 | 247 | 2026-11-08 |
| DistSSHRun | `src/DistSSHRun/size_module.jl` | 0 | 18 | 2026-11-08 |
| DistSSHRun | `src/cli/ride.jl` | 83 | 161 | 2026-11-21 |
| DistSSHRun | `src/cli/ride/_using.jl` | 0 | 9 | 2026-11-21 |
| DistSSHRun | `src/cli/size/_using.jl` | 0 | 9 | 2026-11-08 |