## Source churn

Lines are non-blank `*.jl` under `src/` and `lib/*/src/`, grouped by package and area.
Columns use git history through `7539696` as of 2027-01-02 (JST).
Areas list only directories that hold at least one `*.jl` directly and show any 7d or 30d added/deleted lines.

**(root files)** lists `.jl` files sitting directly in a package `src/` directory, not in a subfolder.

![30-day churn summary](charts/churn-summary.png)

![Weekly churn](charts/churn-weekly.png)

![Net churn heatmap](charts/churn-heatmap.png)

Interactive charts (hover for values): [summary](charts/churn-summary.html) · [weekly](charts/churn-weekly.html) · [heatmap](charts/churn-heatmap.html).

### DistSSHBase
| area | files | LOC | +7d | −7d | net7 | +30d | −30d | net30 | %≥30d old | last touch |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| ssh/ | 9 | 2325 | 144 | 26 | 118 | 217 | 152 | 65 | 91.9 | 2026-12-30 |
| hosts/ | 6 | 1072 | 17 | 10 | 7 | 18 | 44 | -26 | 98.5 | 2026-12-30 |
| (root files) | 7 | 445 | 21 | 29 | -8 | 22 | 29 | -7 | 95.5 | 2026-12-30 |
| messages/ | 4 | 387 | 5 | 5 | 0 | 8 | 27 | -19 | 98.4 | 2026-12-30 |
| procs/ | 3 | 275 | 1 | 1 | 0 | 1 | 1 | 0 | 99.7 | 2026-12-30 |

*(root files)*: cli.jl, component_id.jl, component_src.jl, env.jl, namespace.jl, record_writer.jl, tool_require.jl.

### DistSSHHeartbeat
| area | files | LOC | +7d | −7d | net7 | +30d | −30d | net30 | %≥30d old | last touch |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| (root files) | 5 | 206 | 0 | 0 | 0 | 2 | 0 | 2 | 99.1 | 2026-12-24 |

*(root files)*: config.jl, deliver.jl, monitor.jl, worker.jl, worker_source.jl.

### DistSSHRun
| area | files | LOC | +7d | −7d | net7 | +30d | −30d | net30 | %≥30d old | last touch |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| infra/ | 33 | 11766 | 2361 | 399 | 1962 | 2456 | 991 | 1465 | 82.2 | 2027-01-01 |
| core/drive/ | 14 | 4245 | 1179 | 381 | 798 | 1338 | 485 | 853 | 73.6 | 2027-01-01 |
| (root files) | 11 | 6020 | 711 | 269 | 442 | 803 | 313 | 490 | 90.4 | 2026-12-31 |
| core/setup/ | 9 | 3619 | 264 | 35 | 229 | 327 | 408 | -81 | 91.7 | 2026-12-31 |
| messages/ | 3 | 2441 | 32 | 6 | 26 | 73 | 274 | -201 | 97.5 | 2026-12-30 |
| argv/ | 8 | 2417 | 31 | 11 | 20 | 59 | 177 | -118 | 97.7 | 2026-12-30 |
| drive/ | 7 | 2099 | 55 | 40 | 15 | 67 | 132 | -65 | 97.5 | 2026-12-31 |
| cli/ | 15 | 1071 | 6 | 4 | 2 | 14 | 105 | -91 | 98.8 | 2026-12-30 |
| DistSSHRun.jl | 1 | 568 | 15 | 7 | 8 | 22 | 14 | 8 | 96.5 | 2026-12-31 |
| options/ | 9 | 1206 | 10 | 11 | -1 | 12 | 13 | -1 | 99.4 | 2027-01-01 |
| core/ | 1 | 168 | 0 | 0 | 0 | 2 | 6 | -4 | 98.9 | 2026-12-24 |

*(root files)*: DistSSHRun/drive.jl, DistSSHRun/execute.jl, DistSSHRun/execute_envelope.jl, DistSSHRun/go.jl, DistSSHRun/heartbeat_module.jl, DistSSHRun/hostinfo.jl, DistSSHRun/pool.jl, DistSSHRun/provenance.jl, DistSSHRun/setup.jl, DistSSHRun/ship_module.jl, DistSSHRun/up_module.jl.

### DistSSHShip
| area | files | LOC | +7d | −7d | net7 | +30d | −30d | net30 | %≥30d old | last touch |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| (root files) | 8 | 2117 | 44 | 21 | 23 | 161 | 115 | 46 | 94.1 | 2027-01-01 |
| DistSSHShip.jl | 1 | 56 | 1 | 0 | 1 | 1 | 1 | 0 | 98.4 | 2026-12-30 |

*(root files)*: contain.jl, deps.jl, pack.jl, project.jl, record.jl, select.jl, ship.jl, tree_manifest.jl.

### DistSSHUp
| area | files | LOC | +7d | −7d | net7 | +30d | −30d | net30 | %≥30d old | last touch |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| (root files) | 6 | 603 | 0 | 0 | 0 | 1 | 0 | 1 | 99.8 | 2026-12-24 |

*(root files)*: body.jl, hosts.jl, local.jl, remote.jl, status.jl, version.jl.


### Removed paths
Paths with churn in the window but no file at HEAD.
| package | path | +30d | −30d | last touch |
| --- | --- | ---: | ---: | --- |
| DistSSHRun | `src/DistSSHRun/core/setup/git.jl` | 1 | 718 | 2026-12-24 |
| DistSSHRun | `src/DistSSHRun/infra/component_src_files.jl` | 0 | 82 | 2026-12-30 |