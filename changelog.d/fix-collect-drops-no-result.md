category: fixed

- `drive` lost a result without a word when two hosts wrote `Result.txt` and `result.txt` and this machine's disk takes them for one file. Now the second one stays on its host and `drive` fails with both names. `go` and `drive --collect-missing` refuse such names from one host.
- `drive` also collects results that kept an old file time (`cp -p`, `mv`, an unpacked archive). They were left out without a word.
- `go` prints why the results of a slot could not be copied.
