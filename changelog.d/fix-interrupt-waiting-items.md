category: fixed

- `drive`: after Ctrl-C or `cancel!`, the `catch` or `finally` of an item on a worker did not always run when the item was waiting, for example in `run` or `sleep`, and the worker could end at once. `drive` now asks the workers to interrupt their items, and sends SIGINT only to those that do not answer because they compute. Julia 1.13 and 1.14.
