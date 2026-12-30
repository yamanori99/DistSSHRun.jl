category: fixed

- `drive` and `go` no longer wait without end for a worker or a slot that is gone while its ssh connection stays open. The test connection to each host, every 2 minutes, also looks for the processes of the run. One that was there before and is missing in two tests is given up: the run names it and ends as if the connection had closed. A slot that had finished its script counts as finished, and its results are copied. When a host cannot answer the question, the run says so and waits.
