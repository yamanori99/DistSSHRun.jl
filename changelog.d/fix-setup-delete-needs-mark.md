category: fixed

- `setup delete` refuses a directory that setup did not make, one that holds another deploy root, and one that a run still uses. Before, a matching `--confirm-path` removed all three.
