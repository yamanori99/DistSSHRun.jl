category: changed

- Ctrl-C in `drive`: how SIGINT is kept off the helper threads of libuv is simpler, and it holds for any `UV_THREADPOOL_SIZE`.
