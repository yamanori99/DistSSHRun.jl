## Source churn

Lines are non-blank `*.jl` under `src/` and `lib/*/src/`, grouped by package and area.
Columns use git history through `d84a168` as of 2026-12-24 (JST).
Areas list only directories that hold at least one `*.jl` directly and show any 7d or 30d added/deleted lines.

**(root files)** lists `.jl` files sitting directly in a package `src/` directory, not in a subfolder.

![30-day churn summary](charts/churn-summary.png)

![Weekly churn](charts/churn-weekly.png)

![Net churn heatmap](charts/churn-heatmap.png)

Interactive charts (hover for values): [summary](charts/churn-summary.html) · [weekly](charts/churn-weekly.html) · [heatmap](charts/churn-heatmap.html).

### DistSSHBase
| area | files | LOC | +7d | −7d | net7 | +30d | −30d | net30 | %≥30d old | last touch |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| (root files) | 7 | 453 | 0 | 0 | 0 | 77 | 0 | 77 | 100.0 | 2026-11-24 |
| procs/ | 3 | 275 | 0 | 0 | 0 | 49 | 5 | 44 | 100.0 | 2026-11-24 |
| hosts/ | 6 | 1097 | 0 | 0 | 0 | 11 | 5 | 6 | 100.0 | 2026-11-24 |
| DistSSHBase.jl | 1 | 91 | 0 | 0 | 0 | 4 | 0 | 4 | 100.0 | 2026-11-24 |
| messages/ | 4 | 403 | 1 | 1 | 0 | 1 | 1 | 0 | 99.8 | 2026-12-23 |
| ssh/ | 9 | 2269 | 0 | 0 | 0 | 1 | 1 | 0 | 100.0 | 2026-11-24 |

*(root files)*: cli.jl, component_id.jl, component_src.jl, env.jl, namespace.jl, record_writer.jl, tool_require.jl.

### DistSSHHeartbeat
| area | files | LOC | +7d | −7d | net7 | +30d | −30d | net30 | %≥30d old | last touch |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| (root files) | 5 | 204 | 0 | 0 | 0 | 1 | 1 | 0 | 100.0 | 2026-11-24 |

*(root files)*: config.jl, deliver.jl, monitor.jl, worker.jl, worker_source.jl.

### DistSSHRun
| area | files | LOC | +7d | −7d | net7 | +30d | −30d | net30 | %≥30d old | last touch |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| messages/ | 3 | 2632 | 0 | 0 | 0 | 62 | 158 | -96 | 100.0 | 2026-11-24 |
| core/setup/ | 10 | 4358 | 1 | 1 | 0 | 58 | 58 | 0 | 100.0 | 2026-12-23 |
| infra/ | 26 | 10482 | 3 | 3 | 0 | 66 | 36 | 30 | 100.0 | 2026-12-23 |
| (root files) | 11 | 5572 | 30 | 11 | 19 | 46 | 20 | 26 | 99.5 | 2026-12-24 |
| cli/ | 15 | 1157 | 0 | 0 | 0 | 28 | 28 | 0 | 100.0 | 2026-11-24 |
| core/drive/ | 12 | 3455 | 5 | 0 | 5 | 18 | 20 | -2 | 99.9 | 2026-12-23 |
| DistSSHRun.jl | 1 | 560 | 0 | 0 | 0 | 17 | 0 | 17 | 100.0 | 2026-11-24 |
| argv/ | 8 | 2526 | 2 | 1 | 1 | 6 | 5 | 1 | 99.9 | 2026-12-23 |
| drive/ | 7 | 2160 | 1 | 1 | 0 | 1 | 1 | 0 | 100.0 | 2026-12-23 |

*(root files)*: DistSSHRun/drive.jl, DistSSHRun/execute.jl, DistSSHRun/execute_envelope.jl, DistSSHRun/go.jl, DistSSHRun/heartbeat_module.jl, DistSSHRun/hostinfo.jl, DistSSHRun/pool.jl, DistSSHRun/provenance.jl, DistSSHRun/setup.jl, DistSSHRun/ship_module.jl, DistSSHRun/up_module.jl.

### DistSSHShip
| area | files | LOC | +7d | −7d | net7 | +30d | −30d | net30 | %≥30d old | last touch |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| (root files) | 8 | 2141 | 117 | 46 | 71 | 121 | 62 | 59 | 95.5 | 2026-12-23 |
| DistSSHShip.jl | 1 | 55 | 0 | 1 | -1 | 1 | 1 | 0 | 100.0 | 2026-11-18 |

*(root files)*: contain.jl, deps.jl, pack.jl, project.jl, record.jl, select.jl, ship.jl, tree_manifest.jl.
