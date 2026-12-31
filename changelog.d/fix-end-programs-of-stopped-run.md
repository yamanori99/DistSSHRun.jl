category: fixed

- `drive` and `go`: a program that the script had started, such as with `run`, went on after the run was stopped with Ctrl-C or `cancel!`, after an item failed, or when the controller died. It could still write into the folder of the next run. It now ends with the run: it gets SIGTERM once the `catch` and `finally` of the script had their time, and SIGKILL 3 s later. A program in a session of its own (`detach`, `setsid`) stays. When the script ends by itself, what it leaves running is only named, as before.
