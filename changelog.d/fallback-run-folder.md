category: changed

- When neither the folder of the script nor the project can be written to, a run
  uses a new folder `distssh-run-…` in the temporary folder, open to this user
  only. Before, it was a folder below `distssh-runs`.
