category: fixed

- `drive` no longer replaces a file that was changed or made by hand. When a result of an earlier run in `DISTSSH_COLLECT_DIRS` was changed, `drive` stops before the script starts. A new result whose place is taken goes to `.distssh/not-copied/`, and `drive` fails with the names. In the first run after this update, files already there count as made by hand.
- When two hosts, or a host and this machine, wrote different results under one name, one of them was lost and `drive` ended with exit code 0. Now both are kept and `drive` fails with the name.
