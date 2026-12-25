category: fixed

- One Ctrl-C now also stops a `drive` inside `pmap` when the items are short. The items that ran ended normally, and `pmap` in Julia then waited for a next item that never came, so `drive` stayed until a second Ctrl-C, without workers.
