category: fixed

- `setup prune` does not delete the results of a `go` slot that has finished while the run has not collected them yet. A run that another machine started and that never collected is named, with the machine to prune from.
- Two processes that take over the lock of an ended run at the same time cannot both get it.
