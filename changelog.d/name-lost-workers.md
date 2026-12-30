category: added

- When a worker goes during a `drive`, the terminal and the log name the worker, its host, and the time. Before, the terminal had only `Worker 4 terminated.` and the log had nothing. `DriveHostStatus` and `kit.hosts.status` have two new fields: `workers`, how many workers of the host are in the run, and `lost`, how many are not any more.
