category: fixed

- SSH `drive` starts again for a project with a path dependency outside its directory. The check before launch looked for the shipped files in the wrong directory, on the controller and on the worker, and reported a content digest mismatch.
