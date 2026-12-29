category: fixed

- `go` and `drive` now compare this project with the ship that the run really uses. Before, when the deploy record was missing on the hosts, an old local record could choose an old ship, and the old code ran with exit code 0.
- `go` now checks the shipped files on each host before it starts a slot, as `drive` does. Before, it ran code that had been changed there.
- `go` with head slots and remote slots fails at the end when this project changed during the run, because its slots may have used different code. The results are kept.
- `drive --output-dir` inside the project no longer refuses because of its own results, and `go` no longer warns "setup may be stale" about them.
- `setup ship-tree` now says when it cannot write `.distssh/last-ship.toml`.
