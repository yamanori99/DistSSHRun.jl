category: changed

- `setup ship-tree` and `ship_send_list` match `.gitignore` with the `git` on the
  controller instead of GitIgnore.jl, and that dependency is gone. The file set
  is the same. A controller without `git` on `PATH` gets an error that names it.
