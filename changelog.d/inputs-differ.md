category: added

- `go` and `drive` compare the inputs of `.distssh/inputs.toml` before the script starts, and stop when the copies differ between the hosts, when one changed after `setup ship-tree`, or when one is missing. Before, the parts of one run could compute from different data, and nothing showed it. `per_host = true` marks an input that differs on purpose. An input with `hash = false` is not compared, and each run says so.
- `setup ship-tree` of a project with declared inputs no longer needs `DISTSSH_RUN_DIR`. Without it, the command always failed.
