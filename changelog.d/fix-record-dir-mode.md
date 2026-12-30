category: fixed

- The directory of the deploy and ship records on a host keeps the `umask` of the host. Before, it was opened for everyone (`chmod 755`), also under `umask 077`. Group and others still never get write permission.
