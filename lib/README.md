# lib

Internal packages of the DistSSH family. They are not registered. DistSSHRun
includes their source, so `pkg> add DistSSHRun` is all you need.

| Package | What it does |
| --- | --- |
| `DistSSHBase` | Host names, SSH, paths, and help output shared by the others |
| `DistSSHShip` | Chooses the project files, packs them, and sends a verified copy to a host |
| `DistSSHUp` | Runs juliaup on the hosts (`up add`, `up default`, `up update`, `up status`) |
| `DistSSHHeartbeat` | Lets `drive` workers exit when the controller stops answering (opt-in) |

The other three depend on `DistSSHBase`, and on nothing else here.

To run the tests of one package, from the root of the repository:

```bash
julia --project=lib/DistSSHShip -e 'using Pkg; Pkg.test()'
```
