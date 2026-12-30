# CLI commands

[← Back to docs](README.md)

Overview of the commands exposed by the `easy-cs-ai` CLI (see [packaging](decision-packaging.md)). `easy-cs-ai --help`, and `easy-cs-ai` with nothing else, show all of them at once as a tree, see [the tree of commands](spec-cli.md#the-tree-of-commands).
- `status`: lists what is currently installed and running
- `install <component-type> <component-name>`:
  - component-type:
    - engine
    - chat-interface
- `exec <component-type> <component-name> <command> …`: runs the component's own program with the context of the installation, so that it talks to the instance easy-cs-ai installed (e.g. `exec engine ollama ps` runs `OLLAMA_HOST=<address:port of the install> ollama ps`; `exec chat-interface libre-chat logs -f` runs `docker compose -f <the compose file of the install> logs -f`). The tool's command and arguments are passed untouched; it is the only way to reach the program, see the [CLI spec](spec-cli.md#native-tool-commands)
- `component <component-type> <component-name> <action> …`: mirrors the component's commands (e.g. `component engine ollama list-models`). `component <component-type>` lists the components of a type and `component` alone lists every type. A component type is never a command of the root, which holds only the general commands (`status`, `install`, `add`…), see [the decision](decision-component-command.md)
- `add <model-name> [--engine <engine-name>] [--chat-interface <interface-name>]`: uses llmfit to check if the model can be installed, adds the model to the inference engine, wraps it with HTTPS and API Key if not included in the inference engine and links it to the chat interface. Defaults to the currently installed inference engine and the currently installed chat web interface.
- `config new`: the interactive session of the [generator](../vm_script/README.md) that creates a [configuration file](spec-config.md). `config edit <file>` opens an existing one to add or change VMs and offers to fix its errors ([spec: several VMs](spec-multi-vm.md#editing)). Both write the configuration only, no script. (`config validate` and `config schema` check a configuration without any session, see [spec: capabilities](spec-capabilities.md).)
- `script <file> [parameters…]`: generates the layer 3 VM post-install script from a configuration (one per VM when it names several, see [spec: several VMs](spec-multi-vm.md)), which downloads the package from a pinned source, embeds the configuration and runs `apply`. It never prompts. This is what the former `generate` did, which is split in these two commands (see [spec: CLI](spec-cli.md#the-former-generate)).
- `run-phase <install|link> <bundle> …`: **for the generated scripts, not for daily use** (implemented; the scripts that call it are not written yet): runs one phase of the scripts of a VM as a sequence of the other commands (`apply`, then the link file for `install`; the link of the models to a chat interface for `link`), so that the user-data script stays minimal, see [spec: CLI](spec-cli.md#run-phase).
- `relink <link-file>… [--host <engine-vm>=<host>]`: **for a person, on a web VM, as root** (implemented): repoints the endpoints of the chat interface that already exist to the new address, key or certificate of an engine VM, from its link file, with no bundle and no generation; `component proxy nginx export-link --refresh` makes that file true after a change by hand. See [maintenance](maintenance.md#link-again-after-a-change-of-the-engine-vm) and [spec: maintenance commands](spec-maintenance-commands.md#4-easy-cs-ai-relink).
- `apply <file|-> [--vm <name>] [--prune]` (`--vm` selects one VM of a file that has several): interprets a [configuration file](spec-config.md) (the VMs with their components and options, the models) and makes the machine match it: installs what is listed in dependency order, then adds the models. Converges and is safe to re-run. Nothing is removed unless `--prune` is given

- `uninstall <component-type> <component-name>`: uninstalls a component. `uninstall --all` or `uninstall <component-type> --all` uninstalls everything that is installed (of a type, or all), which wipes a test environment in one command
- `remove <model-name> [--engine <engine-name>]`: the reverse of `add`, unlinks the model from the chat interface and the proxy, then removes it from the inference engine. `remove --all` removes every model (of the given engine, or of all)
- `install --defaults` or `install <component-type> --defaults`: installs the default choices (rank 1 of each type, see [integration order](decision-integration-order.md)). With the whole stack, it also adds the default model of each engine it installs (see [default model](spec-cli.md#default-model)). The CLI never takes a default choice without this explicit option

- `catalog`, `host`, `config schema`, `config validate <file|->`, `guide`: read-only commands that make the CLI self-describing for programs and AI agents (see [spec: capabilities](spec-capabilities.md) and [renderings](spec-rendering.md)). **`--json` is accepted everywhere data is output** (a command that only returns data prints JSON by default, and takes the flag as a no-op; one with a human rendering prints it without the flag): with it, stdout is exactly one JSON document

The detailed behaviour (dispatch, dependencies, `add` steps and rollback, exit codes) is in [spec: CLI](spec-cli.md).

See also: [package](../package/README.md), the layer these commands belong to.
