category: fixed

- While a `drive` runs, each of its results folders on a host belongs to it (`.distssh.lock`). A second run that would write to the same folder stops before its script starts. Before, each run could collect the results of the other one.
- `setup prune` does not delete the results of a running `drive` on a host, also when they are not collected yet.
