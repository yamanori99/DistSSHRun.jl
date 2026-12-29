category: fixed

- `go` without `--ship-id` now stops before it starts a remote slot when the shipped code on the hosts is not the code of this project, as `drive` does. Before, when two projects were sent to the same `--deploy-root`, or a project changed after it was sent, `go` printed a warning, ran the code on the hosts and reported success.
