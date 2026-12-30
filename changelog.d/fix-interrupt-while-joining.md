category: fixed

- Ctrl-C while `drive` or `cluster` starts its workers ends the run at once, with exit code 130. It was taken for a worker or host that failed to start, so the start went on with the next host, and with `--best-effort` also the script.
