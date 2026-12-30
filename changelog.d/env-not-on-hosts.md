category: added

- `go` and `drive` take `--env NAME` (`forward_env = ["NAME"]` in `go!`, `drive!`, and `execute!`), which sends an environment variable with its value to the hosts. The value goes over the ssh connection and is not on a command line.
- `go` and `drive` stop before the script runs when the code reads an environment variable by a literal name, and it is set on the controller and not on a host. The code then used its default there and nothing showed it. A detached `execute!` stops when the run would not get such a variable.
- An unknown keyword of a detached `execute!` is a `MethodError` that names it, no longer an `ArgumentError`. An `execute_envelope` no longer drops `head_slots` and `head_workers` without a word: it does not take them.
