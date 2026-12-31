category: added

- `setup delete`, `setup prune`, and `setup cleanup` take `--dry-run` (`setup!(...; dry_run = true)`). They make the same checks on every host and list what would be removed or stopped, and do nothing.
