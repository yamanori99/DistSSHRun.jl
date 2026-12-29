category: fixed

- When a `drive` was cut off or killed, its workers went on, and one could write its result into the next `drive`, which reported it as its own. A worker now ends with its ssh connection, and the next `drive` in the project ends what is left before it starts.
- Ctrl-C on a `drive`, or the start of one, killed the workers of another project's `drive` with the same `DISTSSH_JOB_ID`. Each `drive` now ends only its own workers.
