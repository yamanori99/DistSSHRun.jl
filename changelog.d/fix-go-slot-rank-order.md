category: fixed

- `go` fixes the launch rank of every slot before any slot starts. With a fixed `DISTSSH_JOB_SEED`, a slot keeps the same `DISTSSH_WORKER_RANK` and `DISTSSH_WORKER_SEED` between runs, whichever slot starts first.
