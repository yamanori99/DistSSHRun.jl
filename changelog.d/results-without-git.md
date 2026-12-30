category: changed

- Collecting (`go`, `drive`, `--collect-missing`, `--collect-overwrite`,
  `collect!`) leaves git repositories on the host: every `.git`, and a file
  `HEAD` that git would take for the head of a repository. A warning names them,
  and the other results are copied. Before, only a `.git` at the top of the
  results folder was left out, without a word, and not by `go` and
  `--collect-overwrite`.
- Results are not written into a git repository on this machine, also not through
  a symlink.
