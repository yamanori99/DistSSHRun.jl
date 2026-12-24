category: fixed

- `DISTSSH_SSH_OPTS` cannot turn off `BatchMode` or ask for a TTY in any spelling. Before, only `-o KEY=VALUE` was checked, and only when an even number of tokens came before it, so `-v -o BatchMode=no`, `-oBatchMode=no`, `-o 'BatchMode no'`, and `-t` were accepted and SSH could wait at a prompt. They now throw `ArgumentError`. A default is also left out when the user sets it as `-oKEY=VALUE` or `-o 'KEY VALUE'`.
