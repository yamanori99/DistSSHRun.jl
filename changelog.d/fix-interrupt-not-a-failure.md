category: fixed

- Ctrl-C while the package waits for a host or a worker ends the command. Before, it was taken for a failure of that host in some places: `drive` could end with exit code 1 and a reason such as `precompile failed` or `environment mismatch` in place of 130, and `setup`, `collect!` and `hostinfo` called from Julia went on with the next host.
