category: fixed

- What a driver script puts under `@everywhere` at its top level now reaches the workers of `drive`. The script is loaded before the workers join, so such a function was unknown there (`UndefVarError`).
