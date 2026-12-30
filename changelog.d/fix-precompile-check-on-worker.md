category: fixed

- Workers on another host precompile the project before the script starts, as workers here do. The check that the project directory is writable looked at that path on the controller, so for other hosts it warned `project directory is not writable` and skipped the step.
