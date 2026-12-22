category: fixed

- Tagged `pkill` matches exactly one job id. Before, the id was an unescaped regular expression with no end, so `drive`, `terminate!`, and `setup cleanup` for job `exp1` also killed the processes of `exp10` and `exp1-b`, `exp.b` matched `expAb`, and `a+b` did not match its own workers. An invalid id now throws `ArgumentError` instead of reaching `pkill`.
