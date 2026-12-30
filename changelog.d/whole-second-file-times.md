category: fixed

- `drive` copies a result that a script writes right after it starts, also from a disk whose file times have whole seconds only (HFS+, exFAT, some network disks). Before, a result from the first second could be missed there without a message. When file times on a host do not move forward at all, `drive` says so.
