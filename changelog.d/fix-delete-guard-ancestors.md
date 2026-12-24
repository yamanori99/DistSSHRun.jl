category: fixed

- `setup delete` refuses a remote path that holds the remote home or a Julia depot. Before, it refused only the home and `~/.julia` themselves, so a confirmed parent directory such as `/mnt/data` for the home `/mnt/data/alice` was deleted with everything in it. The depots are `~/.julia` and the directories in the remote shell's `JULIA_DEPOT_PATH`.
