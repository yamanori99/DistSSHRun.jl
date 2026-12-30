category: changed

- `StrictHostKeyChecking` in the ssh config of a host is kept. Before, the
  default `accept-new` of this package won over it. Hosts for which the config
  says nothing are connected as before. With `ask`, a host with an unknown key is
  refused, because no question can be shown.
