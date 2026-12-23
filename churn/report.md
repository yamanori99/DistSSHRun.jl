## Source churn

Lines are non-blank `*.jl` under `src/` and `lib/*/src/`, grouped by package and area.
Columns use git history through `2381e91` as of 2026-12-23 (JST).
Areas list only directories that hold at least one `*.jl` directly and show any 7d or 30d added/deleted lines.

**(root files)** lists `.jl` files sitting directly in a package `src/` directory, not in a subfolder.

![30-day churn summary](charts/churn-summary.png)

![Weekly churn](charts/churn-weekly.png)

![Net churn heatmap](charts/churn-heatmap.png)

Interactive charts (hover for values): [summary](charts/churn-summary.html) · [weekly](charts/churn-weekly.html) · [heatmap](charts/churn-heatmap.html).

### DistSSHBase
| area | files | LOC | +7d | −7d | net7 | +30d | −30d | net30 | %≥30d old | last touch |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| (root files) | 7 | 453 | 0 | 0 | 0 | 186 | 3 | 183 | 84.6 | 2026-11-24 |
| ssh/ | 9 | 2269 | 0 | 0 | 0 | 70 | 60 | 10 | 100.0 | 2026-11-24 |
| procs/ | 3 | 275 | 0 | 0 | 0 | 49 | 5 | 44 | 83.3 | 2026-11-24 |
| hosts/ | 6 | 1097 | 0 | 0 | 0 | 13 | 7 | 6 | 99.1 | 2026-11-24 |
| DistSSHBase.jl | 1 | 91 | 0 | 0 | 0 | 9 | 0 | 9 | 95.9 | 2026-11-24 |

*(root files)*: cli.jl, component_id.jl, component_src.jl, env.jl, namespace.jl, record_writer.jl, tool_require.jl.

### DistSSHHeartbeat
| area | files | LOC | +7d | −7d | net7 | +30d | −30d | net30 | %≥30d old | last touch |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| (root files) | 5 | 204 | 0 | 0 | 0 | 16 | 10 | 6 | 99.6 | 2026-11-24 |

*(root files)*: config.jl, deliver.jl, monitor.jl, worker.jl, worker_source.jl.

### DistSSHRun
| area | files | LOC | +7d | −7d | net7 | +30d | −30d | net30 | %≥30d old | last touch |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| infra/ | 26 | 10482 | 0 | 0 | 0 | 860 | 292 | 568 | 99.4 | 2026-11-24 |
| (root files) | 11 | 5555 | 0 | 0 | 0 | 505 | 450 | 55 | 99.7 | 2026-11-24 |
| core/setup/ | 10 | 4358 | 0 | 0 | 0 | 317 | 126 | 191 | 98.8 | 2026-11-24 |
| drive/ | 7 | 2160 | 0 | 0 | 0 | 189 | 181 | 8 | 100.0 | 2026-11-23 |
| core/drive/ | 12 | 3450 | 0 | 0 | 0 | 188 | 179 | 9 | 99.6 | 2026-11-24 |
| messages/ | 3 | 2632 | 0 | 0 | 0 | 76 | 217 | -141 | 97.8 | 2026-11-24 |
| options/ | 9 | 1206 | 0 | 0 | 0 | 207 | 25 | 182 | 100.0 | 2026-11-23 |
| argv/ | 8 | 2525 | 0 | 0 | 0 | 91 | 73 | 18 | 99.8 | 2026-11-24 |
| cli/ | 15 | 1157 | 0 | 0 | 0 | 40 | 40 | 0 | 97.8 | 2026-11-24 |
| DistSSHRun.jl | 1 | 560 | 0 | 0 | 0 | 45 | 18 | 27 | 97.2 | 2026-11-24 |
| core/ | 1 | 172 | 0 | 0 | 0 | 22 | 21 | 1 | 100.0 | 2026-11-23 |

*(root files)*: DistSSHRun/drive.jl, DistSSHRun/execute.jl, DistSSHRun/execute_envelope.jl, DistSSHRun/go.jl, DistSSHRun/heartbeat_module.jl, DistSSHRun/hostinfo.jl, DistSSHRun/pool.jl, DistSSHRun/provenance.jl, DistSSHRun/setup.jl, DistSSHRun/ship_module.jl, DistSSHRun/up_module.jl.

### DistSSHShip
| area | files | LOC | +7d | −7d | net7 | +30d | −30d | net30 | %≥30d old | last touch |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| (root files) | 8 | 2075 | 0 | 0 | 0 | 4 | 16 | -12 | 99.8 | 2026-11-24 |
| DistSSHShip.jl | 1 | 56 | 0 | 0 | 0 | 1 | 0 | 1 | 98.4 | 2026-11-24 |

*(root files)*: contain.jl, deps.jl, pack.jl, project.jl, record.jl, select.jl, ship.jl, tree_manifest.jl.
