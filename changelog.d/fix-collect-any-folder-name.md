category: fixed

- `drive` and `--collect-missing` copy the results when the deploy folder or
  the results folder has letters outside ASCII in its path, such as `~/結果`. Before, `drive` said
  `✓ (2 files)` with exit 0 and copied nothing.
- A collect step fails and names the files when a file listed on the host did
  not arrive. Before, the count was that of the listed files.
- Folders, hosts, and values with letters outside ASCII no longer stop `setup`,
  `up`, or `demo` with a `StringIndexError`.
