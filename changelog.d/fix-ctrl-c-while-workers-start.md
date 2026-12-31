category: fixed

- On Julia 1.15-DEV, Ctrl-C while the workers of a `drive` start ends it at once. Before, it could wait up to 60 seconds for a worker that had already ended.
