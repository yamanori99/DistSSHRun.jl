category: added

- `go` and `drive` warn when a process that the script started is still running at its end, and name it. A file that it still writes can be collected cut off. The run does not wait for it and does not fail.
