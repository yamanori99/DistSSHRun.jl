## Source churn

Lines are non-blank `*.jl` under `src/` and `lib/*/src/`, grouped by package and area.
Columns use git history through `50cedf2` as of 2026-12-30 (JST).
Areas list only directories that hold at least one `*.jl` directly and show any 7d or 30d added/deleted lines.

**(root files)** lists `.jl` files sitting directly in a package `src/` directory, not in a subfolder.

![30-day churn summary](charts/churn-summary.png)

![Weekly churn](charts/churn-weekly.png)

![Net churn heatmap](charts/churn-heatmap.png)

Interactive charts (hover for values): [summary](charts/churn-summary.html) · [weekly](charts/churn-weekly.html) · [heatmap](charts/churn-heatmap.html).

### DistSSHBase
| area | files | LOC | +7d | −7d | net7 | +30d | −30d | net30 | %≥30d old | last touch |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| ssh/ | 9 | 2237 | 102 | 135 | -33 | 102 | 135 | -33 | 96.1 | 2026-12-29 |
| hosts/ | 6 | 1072 | 12 | 38 | -26 | 12 | 38 | -26 | 99.0 | 2026-12-29 |
| messages/ | 4 | 387 | 3 | 22 | -19 | 3 | 22 | -19 | 99.6 | 2026-12-24 |
| (root files) | 7 | 454 | 1 | 0 | 1 | 1 | 0 | 1 | 99.8 | 2026-12-24 |

*(root files)*: cli.jl, component_id.jl, component_src.jl, env.jl, namespace.jl, record_writer.jl, tool_require.jl.

### DistSSHHeartbeat
| area | files | LOC | +7d | −7d | net7 | +30d | −30d | net30 | %≥30d old | last touch |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| (root files) | 5 | 206 | 2 | 0 | 2 | 2 | 0 | 2 | 99.1 | 2026-12-24 |

*(root files)*: config.jl, deliver.jl, monitor.jl, worker.jl, worker_source.jl.

### DistSSHRun
| area | files | LOC | +7d | −7d | net7 | +30d | −30d | net30 | %≥30d old | last touch |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| infra/ | 26 | 10328 | 532 | 702 | -170 | 532 | 702 | -170 | 95.3 | 2026-12-30 |
| core/setup/ | 9 | 3494 | 163 | 376 | -213 | 163 | 376 | -213 | 95.7 | 2026-12-30 |
| (root files) | 11 | 5744 | 365 | 163 | 202 | 365 | 163 | 202 | 95.5 | 2026-12-30 |
| core/drive/ | 12 | 3578 | 274 | 136 | 138 | 274 | 136 | 138 | 93.3 | 2026-12-30 |
| messages/ | 3 | 2429 | 54 | 268 | -214 | 54 | 268 | -214 | 98.2 | 2026-12-30 |
| argv/ | 8 | 2397 | 28 | 166 | -138 | 28 | 166 | -138 | 98.9 | 2026-12-24 |
| drive/ | 7 | 2084 | 17 | 94 | -77 | 17 | 94 | -77 | 99.2 | 2026-12-30 |
| cli/ | 15 | 1069 | 8 | 101 | -93 | 8 | 101 | -93 | 99.3 | 2026-12-24 |
| DistSSHRun.jl | 1 | 560 | 7 | 7 | 0 | 7 | 7 | 0 | 98.9 | 2026-12-24 |
| core/ | 1 | 168 | 2 | 6 | -4 | 2 | 6 | -4 | 98.9 | 2026-12-24 |
| options/ | 9 | 1207 | 3 | 3 | 0 | 3 | 3 | 0 | 99.8 | 2026-12-30 |

*(root files)*: DistSSHRun/drive.jl, DistSSHRun/execute.jl, DistSSHRun/execute_envelope.jl, DistSSHRun/go.jl, DistSSHRun/heartbeat_module.jl, DistSSHRun/hostinfo.jl, DistSSHRun/pool.jl, DistSSHRun/provenance.jl, DistSSHRun/setup.jl, DistSSHRun/ship_module.jl, DistSSHRun/up_module.jl.

### DistSSHShip
| area | files | LOC | +7d | −7d | net7 | +30d | −30d | net30 | %≥30d old | last touch |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| (root files) | 8 | 2097 | 117 | 94 | 23 | 117 | 94 | 23 | 95.4 | 2026-12-23 |
| DistSSHShip.jl | 1 | 55 | 0 | 1 | -1 | 0 | 1 | -1 | 100.0 | 2026-11-18 |

*(root files)*: contain.jl, deps.jl, pack.jl, project.jl, record.jl, select.jl, ship.jl, tree_manifest.jl.

### DistSSHUp
| area | files | LOC | +7d | −7d | net7 | +30d | −30d | net30 | %≥30d old | last touch |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| (root files) | 6 | 603 | 1 | 0 | 1 | 1 | 0 | 1 | 99.8 | 2026-12-24 |

*(root files)*: body.jl, hosts.jl, local.jl, remote.jl, status.jl, version.jl.


### Removed paths
Paths with churn in the window but no file at HEAD.
| package | path | +30d | −30d | last touch |
| --- | --- | ---: | ---: | --- |
| DistSSHRun | `src/DistSSHRun/core/setup/git.jl` | 1 | 718 | 2026-12-24 |