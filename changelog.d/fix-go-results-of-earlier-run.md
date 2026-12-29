category: fixed

- `go` returned files of an earlier run as new results when `--output-dir` had a folder name that was used before. Each `go` now writes into its own `launch-<id>` folder on the host, and only that folder comes back.
