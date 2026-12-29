category: fixed

- `setup ship-tree` and `setup remote-root` print the reason for each host that failed. Before, they printed only how many hosts failed, also with `--verbose` and in the log.
- Errors while preparing or marking a shipped tree, resolving a path or Julia on a host, and probing a ship include the error text of the host and the exit code.
- The `ssh -o BatchMode=yes … echo ok` check is printed only when `ssh` itself failed (exit 255 or a timeout). Before, `setup` and `up` printed it after any failure on all hosts.
