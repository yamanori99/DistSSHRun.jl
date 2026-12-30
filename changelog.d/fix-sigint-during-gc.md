category: fixed

- `drive`: on Linux, Ctrl-C or `cancel!` could stop the run for good when it arrived during a garbage collection of Julia. The run did not end and did not print anything. On macOS, SIGTERM did not end a run that had caught a Ctrl-C before. The handler of Ctrl-C is now code that does not enter Julia.
