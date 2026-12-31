## Source churn

Lines are non-blank `*.jl` under `src/` and `lib/*/src/`, grouped by package and area.
Columns use git history through `007b7b6` as of 2026-12-31 (JST).
Areas list only directories that hold at least one `*.jl` directly and show any 7d or 30d added/deleted lines.

**(root files)** lists `.jl` files sitting directly in a package `src/` directory, not in a subfolder.

![30-day churn summary](charts/churn-summary.png)

![Weekly churn](charts/churn-weekly.png)

![Net churn heatmap](charts/churn-heatmap.png)

Interactive charts (hover for values): [summary](charts/churn-summary.html) · [weekly](charts/churn-weekly.html) · [heatmap](charts/churn-heatmap.html).

### DistSSHBase
| area | files | LOC | +7d | −7d | net7 | +30d | −30d | net30 | %≥30d old | last touch |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| ssh/ | 9 | 2325 | 217 | 152 | 65 | 217 | 152 | 65 | 91.9 | 2026-12-30 |
| hosts/ | 6 | 1072 | 18 | 44 | -26 | 18 | 44 | -26 | 98.5 | 2026-12-30 |
| (root files) | 7 | 445 | 22 | 29 | -7 | 22 | 29 | -7 | 95.5 | 2026-12-30 |
| messages/ | 4 | 387 | 7 | 26 | -19 | 8 | 27 | -19 | 98.4 | 2026-12-30 |
| procs/ | 3 | 275 | 1 | 1 | 0 | 1 | 1 | 0 | 99.7 | 2026-12-30 |

*(root files)*: cli.jl, component_id.jl, component_src.jl, env.jl, namespace.jl, record_writer.jl, tool_require.jl.

### DistSSHHeartbeat
| area | files | LOC | +7d | −7d | net7 | +30d | −30d | net30 | %≥30d old | last touch |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| (root files) | 5 | 206 | 2 | 0 | 2 | 2 | 0 | 2 | 99.1 | 2026-12-24 |

*(root files)*: config.jl, deliver.jl, monitor.jl, worker.jl, worker_source.jl.

### DistSSHRun
| area | files | LOC | +7d | −7d | net7 | +30d | −30d | net30 | %≥30d old | last touch |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| infra/ | 32 | 11498 | 2000 | 820 | 1180 | 2003 | 823 | 1180 | 84.1 | 2026-12-31 |
| core/drive/ | 13 | 4036 | 1087 | 461 | 626 | 1092 | 461 | 631 | 77.5 | 2026-12-31 |
| (root files) | 11 | 5985 | 764 | 309 | 455 | 764 | 310 | 454 | 90.9 | 2026-12-31 |
| core/setup/ | 9 | 3590 | 293 | 404 | -111 | 294 | 405 | -111 | 92.5 | 2026-12-31 |
| messages/ | 3 | 2441 | 73 | 274 | -201 | 73 | 274 | -201 | 97.5 | 2026-12-30 |
| argv/ | 8 | 2417 | 57 | 176 | -119 | 59 | 177 | -118 | 97.7 | 2026-12-30 |
| drive/ | 7 | 2099 | 65 | 130 | -65 | 66 | 131 | -65 | 97.6 | 2026-12-30 |
| cli/ | 15 | 1071 | 14 | 105 | -91 | 14 | 105 | -91 | 98.8 | 2026-12-30 |
| DistSSHRun.jl | 1 | 566 | 20 | 14 | 6 | 20 | 14 | 6 | 96.8 | 2026-12-31 |
| options/ | 9 | 1206 | 10 | 11 | -1 | 10 | 11 | -1 | 99.4 | 2026-12-30 |
| core/ | 1 | 168 | 2 | 6 | -4 | 2 | 6 | -4 | 98.9 | 2026-12-24 |

*(root files)*: DistSSHRun/drive.jl, DistSSHRun/execute.jl, DistSSHRun/execute_envelope.jl, DistSSHRun/go.jl, DistSSHRun/heartbeat_module.jl, DistSSHRun/hostinfo.jl, DistSSHRun/pool.jl, DistSSHRun/provenance.jl, DistSSHRun/setup.jl, DistSSHRun/ship_module.jl, DistSSHRun/up_module.jl.

### DistSSHShip
| area | files | LOC | +7d | −7d | net7 | +30d | −30d | net30 | %≥30d old | last touch |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| (root files) | 8 | 2116 | 37 | 64 | -27 | 154 | 110 | 44 | 94.2 | 2026-12-30 |
| DistSSHShip.jl | 1 | 56 | 1 | 0 | 1 | 1 | 1 | 0 | 98.4 | 2026-12-30 |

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
| DistSSHRun | `src/DistSSHRun/infra/component_src_files.jl` | 0 | 82 | 2026-12-30 |