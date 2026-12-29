category: fixed

- The help of `julia -m DistSSHRun`, the text after `demo install`, and several hints and docstrings showed `parent:2`, `hostinfo parent`, or `up host1`, which the commands refuse. They now show `--head-workers 2`, `--head-slots 2`, and `N*host`.
- The hints of `drive` and `setup` name the package that was started. They always said `DistSSHKit`, also when only DistSSHRun is installed.
