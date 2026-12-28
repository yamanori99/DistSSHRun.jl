category: fixed

- `setup ship-tree`, `go`, `setup prune`, and `setup delete` work on a host whose login shell sets `noclobber` (`set -o noclobber` or `set -C` in a startup file that `ssh host command` reads). Before, they stopped there with an error. The setting is off only for the commands DistSSHRun sends; the host's files are not changed.
