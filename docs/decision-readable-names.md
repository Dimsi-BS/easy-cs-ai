# Decision: rename `librechat` to `libre-chat`

[← Back to docs](README.md)

**Status:** accepted and implemented, unit-tested; run on VMs on 2026-12-30, the upgrade of an installation made by `v0.1.0-rc4` included (`rename.sh`; an exit code differs, [TODO.md](../TODO.md#command-line))

## Context

[Readable names](spec-cli.md#the-tree-of-commands) require the words of a component name to be separated by hyphens. `librechat` runs two words together.

## Decision

Every name **of ours** becomes `libre-chat`:

| Today | After |
|---|---|
| component `librechat`, script `chat-interface/librechat.sh` | `libre-chat`, `chat-interface/libre-chat.sh` |
| `templates/librechat/` | `templates/libre-chat/` |
| `EASY_CS_AI_LIBRECHAT_*` | `EASY_CS_AI_LIBRE_CHAT_*` |
| unit and Compose project `easy-cs-ai-librechat` (so the volumes `…_pgdata`, `…_ferretdb-state`) | `easy-cs-ai-libre-chat` |
| `components/librechat.json` (state), `librechat/` (configuration directory), `secrets/librechat*.env`, the site added to nginx | the same with `libre-chat` |
| `component chat-interface librechat` in `ranks.conf`, the configurations, `catalog`, `guide`, the generated scripts, the link files | `libre-chat` |
| `tests/unit/librechat.bats`, `tests/integration/lib/librechat-chat.sh`, `search/librechat.md`, `decision-librechat-install.md`, `spec-librechat-mail-options.md` | `libre-chat` in the file name |

**Unchanged**, because they are not ours:

- the product name in sentences and messages: **LibreChat**;
- the image `ghcr.io/danny-avila/librechat`, the file `librechat.yaml` and its path `/app/librechat.yaml` in the container, the variables LibreChat reads;
- what records the past: the published releases and their notes.

## Installations made before the rename

**No migration, no alias** (as for [the explicit native commands](decision-explicit-native-commands.md): the project is a pre-release). `librechat` is an unknown component name (exit 2, the message lists the valid ones), and a configuration or a link file that uses it is refused.

A VM installed with `v0.1.0-rc4` or older must not silently get a second, empty LibreChat: `libre-chat.sh install` stops with **exit 4** when `components/librechat.json` or the pending record of `librechat` exists, before changing anything. The message says to uninstall with the **old** package (`uninstall chat-interface librechat`), then to upgrade. The accounts and conversations are **not** carried over.

## Tests

- bats: the renamed suite; `libre-chat.sh install` with an old state is exit 4 and changes nothing; the old name is exit 2.
- On VMs (2026-12-30): `lifecycle.sh` and `multi-vm.sh` on a fresh install. Their update steps start from a package of the same tree, so `rename.sh` installs `v0.1.0-rc4` and upgrades it: `libre-chat install` exits 4 and leaves the old installation as it was, without a second LibreChat. The generated script upgrades the package and runs the components before it (proxy, engine) before it stops there. `install --defaults` exits 0 and leaves the chat interface alone, since one is installed. After the way out, the volumes `easy-cs-ai-librechat_*` and the secrets `librechat*.env` that the old `uninstall` kept (no `--purge`) stay, and `uninstall --all --purge` of the new package does not remove them.

## Other names

By the same rule: `anything-llm` and `lobe-chat` when they are integrated. `llmfit`, `vllm` and `ollama` are program names read as one word: unchanged.
