category: fixed

- A `drive` that is rejected for its bind configuration ends its progress line and closes its log. Before, both stayed open in the Julia session, so a following `setup!` wrote no `kit.progress` or log of its own.
