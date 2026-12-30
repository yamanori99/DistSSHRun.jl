category: fixed

- A run started with `execute!(...; detached = true)` goes on when the process group of its caller gets a signal, such as Ctrl-C in the terminal or the stop of a service. Before, it was in the same group and ended too.
