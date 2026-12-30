category: breaking

- `cancel!` on a directory and `kit_pid_file_running` throw when they cannot tell whether the process in `kit.pid` is this run, and nothing is stopped. That is the case when the file holds only a process number, or when the start time of the process cannot be read. Before, `cancel!` stopped whatever process had that number.
