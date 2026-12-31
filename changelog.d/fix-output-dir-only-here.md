category: fixed

- `drive` with an `--output-dir` that a host cannot have (such as `/var/folders/...` of macOS on a Linux host) ended with exit code 1 after the script had run. No worker can have written there, so nothing is collected from that host, and `drive` says so.
