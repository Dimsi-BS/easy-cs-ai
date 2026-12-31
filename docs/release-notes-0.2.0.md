# Release notes: 0.2.0

[← Back to docs](README.md)

## New

- `easy-cs-ai service start|stop|enable|disable|status`: the units of the components ([spec](spec-service-commands.md)).
- `easy-cs-ai status` has a `URL` column, and `status --json` a `urls` list ([spec](spec-status-url.md)).
- `package/install-from-source.sh` builds the `.deb` from a checkout and installs it ([decision](decision-build-from-source.md)).

## Changed, incompatible

- The chat interface component `librechat` is now named `libre-chat` ([decision](decision-readable-names.md)). A configuration or a link file that says `librechat` is refused.
- An unknown, misplaced or useless option is refused before anything changes; options go after the command ([spec](spec-cli-options.md)).

## Fixed

- LibreChat names the conversations instead of leaving them as "New Chat".

## Upgrade from v0.1.0-rc4 or older

There is no migration of the chat interface: **its accounts and conversations are not carried over.** With the old package still installed:

```bash
sudo easy-cs-ai uninstall chat-interface librechat
```

Then install the 0.2.0 package and install the chat interface again, under its new name `libre-chat`. In your configuration files, replace `librechat` with `libre-chat`.

If the new package is already installed, `status` shows `librechat` as not running (exit 6) and `uninstall --all` is refused (exit 2), and `install chat-interface libre-chat` stops with exit 4: install the previous package again, then follow the steps above.

## Not run in the real environment

Ubuntu 24.04 on CPU only has been run. A GPU, Let's Encrypt itself, the `.rpm` on a VM and Debian have not. See the [status](status.md) and [TODO](../TODO/README.md).
