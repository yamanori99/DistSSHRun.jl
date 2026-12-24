category: fixed

- A detached run started without `job_id` gets an `auto-…` job id of its own, so `cancel!` also stops a worker that outlives the driver. Its `progress:` log lines carry `job=<id>`.
