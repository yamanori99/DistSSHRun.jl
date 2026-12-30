category: fixed

- `push_cache!` replaces a file in the cache of a host whose bytes do not match its name. Before, only the size was compared, so a damaged file of the right size stayed, also when it was sent again. The host now reads its cache files once per push to compare them.
