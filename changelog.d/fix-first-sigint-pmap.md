category: fixed

- One Ctrl-C now stops a `drive` that is inside `pmap` on Julia 1.13. `pmap` waited for the running items first, so `drive` went on until they ended or Ctrl-C was pressed again. When `main` has not ended 2 s after Ctrl-C, the workers are interrupted too, and removed 3 s later if `main` still waits for them.
- Ctrl-C while Julia is compiling no longer hangs `drive`. The signal handlers are compiled before they are installed.
