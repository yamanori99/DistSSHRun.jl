category: fixed

- On Julia 1.15-DEV, Ctrl-C or `cancel!` during a `drive` cut the connections to all workers at once. An item could not save its state in `catch` or `finally`, although `interrupt_grace` gives it the time. The connections stay now until the workers are stopped, as on Julia 1.13 and 1.14.
