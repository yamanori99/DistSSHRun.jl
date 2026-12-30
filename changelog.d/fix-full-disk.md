category: fixed

- When the disk of a host filled up during a run, `go` and `drive` brought back empty or cut results and ended with exit code 0, because Julia does not report the failed write to the script. Both now write a test file where the results go, before the script starts and after it ends. When that fails, the script does not start, or the run fails after the results are copied (`failed_step` is `"disk"` in `go` when nothing else failed). `drive --best-effort` names the place and ends with exit code 0. A disk that was full only for a while in between is not noticed.
- `go` and `drive` name results with 0 bytes at the end of their output, with the space that was left on each host. A large file that did not fit can be empty while the disk is not full.
