category: fixed

- `go` no longer shows the line `DISTSSH-REPORT/…` in the output of a slot, and `julia.stdout.log` holds only the output of the script. The line is an internal check of the loaded packages.
- `go` with a script that does not exist exits 1, as `drive` does and as the CLI conventions say. It exited 2.
