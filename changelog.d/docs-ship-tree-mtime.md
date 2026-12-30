category: changed

- Original mtimes are not kept by `setup ship-tree`. Pull-back `touch`es extracted files. Ship does not `touch`; files keep the extract-time mtime. Collect, slot pull-back, and `push_cache!` use Tar.
