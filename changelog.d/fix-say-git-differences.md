category: fixed

- `setup ship-tree` names the files that git ignores and the ship carries all the same, with the place of the rule: a global excludes file, `.git/info/exclude`, a `.gitignore` above the project, or a rule that fits only when upper and lower case do not count. It does so before anything is sent. What a ship carries does not change.
- `setup ship-tree` names a named pipe, a socket, or a device that it cannot send.
- `setup instantiate` accepts a `Manifest.toml` that `.gitignore` names. The ship carries it, but `instantiate` said that it was not sent. The help and the documentation now say that a ship carries `Project.toml`, `Manifest.toml`, and `LocalPreferences.toml` in any case.
