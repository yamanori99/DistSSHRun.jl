category: fixed

- `go` and `go!`: Ctrl-C stops the script on every slot, also on other hosts. Before, the local command ended and the script on the other host ran on to its end. The CLI now exits 130, and starts no more slots.
- `go` and `go!`: a slot ends by itself when the controller is killed or its SSH connection ends. A host that gives no answer after that is named, with the `setup cleanup` command to run later.
