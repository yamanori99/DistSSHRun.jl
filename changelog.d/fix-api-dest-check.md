category: fixed

- `sync!` and `ship_tree!` refuse a deploy root such as `~`, `/`, `/var`, or one with `..` before they pack the project or connect to a host, like `setup ship-tree` does.
