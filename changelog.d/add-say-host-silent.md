category: added

- `go` and `drive` say when a host stops answering while a script runs, and when it answers again. They test each host with a new ssh connection every 2 minutes. Before, a run with a dead network looked like one that computes until ssh gave up (10 minutes, `DISTSSH_WAIT_PEER_SILENT`).
