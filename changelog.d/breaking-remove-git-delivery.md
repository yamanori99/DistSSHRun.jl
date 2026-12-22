category: breaking

- `setup git-clone`, `setup git-sync`, and `setup git-pull`, the modes
  `:git_clone`, `:git_sync`, and `:git_pull` of `setup!` and `sync!`, and
  `--repo` / `repo=` are removed. Send code with `setup ship-tree` or
  `setup!(session, :ship_tree)`, then `instantiate`. `sync!(session)` now
  ships the tree. Runs still accept a git checkout that you keep at the
  deploy root yourself, and `--require-git` still checks it.
