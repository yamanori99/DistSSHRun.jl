category: fixed

- A remote `go` slot no longer reports the exit code of an earlier run. Before, when ssh dropped (255) before the new run wrote `go.exitcode`, a `0` left in the same remote slot made the failed run a success. The file is now removed before the launch, and it holds a second line that names the launch; without the matching line the ssh status counts, and it is never a success.
