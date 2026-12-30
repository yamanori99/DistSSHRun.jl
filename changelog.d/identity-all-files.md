category: fixed

- The check that a worker or a slot has loaded the same DistSSHRun as the controller now covers every source file. It read a list that lacked 23 files of DistSSHRun, 8 of DistSSHBase, and the bundled ship, up, and heartbeat code. Two development versions with the same version number that differed only there ran together, and nothing showed it.
