category: fixed

- The tests no longer run the real `juliaup` of the machine. Before, `test/unit/DistSSHRun/setup_api.jl` ran `juliaup add` and `juliaup update`, which could replace the Julia that was running the tests.
