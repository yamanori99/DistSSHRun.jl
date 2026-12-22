## Source churn

Lines are non-blank `*.jl` under `src/` and `lib/*/src/`, grouped by package and area.
Columns use git history through `cda691f` as of 2026-12-22 (JST).
Areas list only directories that hold at least one `*.jl` directly and show any 7d or 30d added/deleted lines.

**(root files)** lists `.jl` files sitting directly in a package `src/` directory, not in a subfolder.

![30-day churn summary](charts/churn-summary.png)

![Weekly churn](charts/churn-weekly.png)

![Net churn heatmap](charts/churn-heatmap.png)

Interactive charts (hover for values): [summary](charts/churn-summary.html) · [weekly](charts/churn-weekly.html) · [heatmap](charts/churn-heatmap.html).

### DistSSHBase
| area | files | LOC | +7d | −7d | net7 | +30d | −30d | net30 | %≥30d old | last touch |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| ssh/ | 9 | 2269 | 0 | 0 | 0 | 171 | 103 | 68 | 97.3 | 2026-11-24 |
| (root files) | 7 | 453 | 0 | 0 | 0 | 186 | 3 | 183 | 62.9 | 2026-11-24 |
| procs/ | 3 | 275 | 0 | 0 | 0 | 49 | 5 | 44 | 83.3 | 2026-11-24 |
| messages/ | 4 | 403 | 0 | 0 | 0 | 26 | 0 | 26 | 100.0 | 2026-11-22 |
| hosts/ | 6 | 1097 | 0 | 0 | 0 | 13 | 7 | 6 | 98.9 | 2026-11-24 |
| DistSSHBase.jl | 1 | 91 | 0 | 0 | 0 | 9 | 0 | 9 | 90.8 | 2026-11-24 |

*(root files)*: cli.jl, component_id.jl, component_src.jl, env.jl, namespace.jl, record_writer.jl, tool_require.jl.

### DistSSHHeartbeat
| area | files | LOC | +7d | −7d | net7 | +30d | −30d | net30 | %≥30d old | last touch |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| (root files) | 5 | 204 | 0 | 0 | 0 | 16 | 10 | 6 | 92.8 | 2026-11-24 |

*(root files)*: config.jl, deliver.jl, monitor.jl, worker.jl, worker_source.jl.

### DistSSHRun
| area | files | LOC | +7d | −7d | net7 | +30d | −30d | net30 | %≥30d old | last touch |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| infra/ | 26 | 10482 | 0 | 0 | 0 | 1289 | 361 | 928 | 92.4 | 2026-11-24 |
| (root files) | 11 | 5555 | 0 | 0 | 0 | 608 | 502 | 106 | 96.2 | 2026-11-24 |
| core/setup/ | 10 | 4358 | 0 | 0 | 0 | 545 | 148 | 397 | 93.3 | 2026-11-24 |
| drive/ | 7 | 2160 | 0 | 0 | 0 | 399 | 263 | 136 | 97.2 | 2026-11-23 |
| core/drive/ | 12 | 3450 | 0 | 0 | 0 | 382 | 232 | 150 | 97.4 | 2026-11-24 |
| messages/ | 3 | 2632 | 0 | 0 | 0 | 132 | 217 | -85 | 97.6 | 2026-11-24 |
| argv/ | 8 | 2525 | 0 | 0 | 0 | 180 | 133 | 47 | 96.6 | 2026-11-24 |
| options/ | 9 | 1206 | 0 | 0 | 0 | 260 | 34 | 226 | 84.5 | 2026-11-23 |
| cli/ | 15 | 1157 | 0 | 0 | 0 | 41 | 40 | 1 | 96.8 | 2026-11-24 |
| DistSSHRun.jl | 1 | 560 | 0 | 0 | 0 | 54 | 21 | 33 | 93.2 | 2026-11-24 |
| core/ | 1 | 172 | 0 | 0 | 0 | 42 | 25 | 17 | 95.2 | 2026-11-23 |

*(root files)*: DistSSHRun/drive.jl, DistSSHRun/execute.jl, DistSSHRun/execute_envelope.jl, DistSSHRun/go.jl, DistSSHRun/heartbeat_module.jl, DistSSHRun/hostinfo.jl, DistSSHRun/pool.jl, DistSSHRun/provenance.jl, DistSSHRun/setup.jl, DistSSHRun/ship_module.jl, DistSSHRun/up_module.jl.

### DistSSHShip
| area | files | LOC | +7d | −7d | net7 | +30d | −30d | net30 | %≥30d old | last touch |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| (root files) | 8 | 2075 | 0 | 0 | 0 | 108 | 22 | 86 | 99.8 | 2026-11-24 |
| DistSSHShip.jl | 1 | 56 | 0 | 0 | 0 | 1 | 0 | 1 | 98.4 | 2026-11-24 |

*(root files)*: contain.jl, deps.jl, pack.jl, project.jl, record.jl, select.jl, ship.jl, tree_manifest.jl.
