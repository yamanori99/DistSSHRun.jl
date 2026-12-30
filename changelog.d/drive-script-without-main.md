category: fixed

- `drive` stops with an error before it starts the workers when the script
  defines no `main()`, or has `main`, `init_output_dir!`, or `prepare_workers!`
  with other arguments than `drive` calls them with. Before, it skipped the
  function without a word and ended with exit 0, also when nothing was computed.
