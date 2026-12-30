category: changed

- On a host, the folder of a ship (`ships/ID`), a new destination of
  `DistSSHShip.ship`, and a new cache of `push_cache!` are open to your account
  only (mode `700`), whatever the mode of the deploy root is. Folders that exist
  keep their mode: ship again, or run `chmod 700` on them.
