# Spec: options of the command line

[← Back to docs](README.md)

**Status:** accepted, implemented and unit-tested; refusals run on a VM on 2026-12-30 (`lifecycle.sh` step 2b). It replaces the "Global options" rule of [spec: CLI](spec-cli.md#command-line).

## Why

This spec is about the handling of options in general. One case, given here as an example, triggered the wider question.

**The example:** before this spec, `sudo easy-cs-ai uninstall --all --dry-run` changed the machine. The option reached the component scripts, which only printed their plan, but the CLI did not see it and went on removing the upstreams from the proxy (nginx was then reloaded, or enabled and started). `--dry-run` was only safe before the command (`easy-cs-ai --dry-run uninstall --all`).

**The wider problem:** nothing said where an option goes, and some options were accepted and ignored. The rule below covers all of them, not only `--dry-run` on `uninstall`.

## General rule

> **A wrong option makes the command fail.** An option or an argument that does not exist, is misplaced or has no effect on the command is reported, and nothing is run.

This is a **general principle** of the project, not a fix for `--dry-run` or for a list of commands. It applies to **every command and every script, existing and future**: a new command or option follows it without having to say so. Ignoring a wrong option, or running the rest of the command anyway, is always a defect. The tables below only say what is right for each command; a case they do not mention is refused.

How it fails:

- Exit code 2 (usage), one `ERROR` line naming the word, and where it goes when it only is misplaced (`--dry-run goes after the command: easy-cs-ai uninstall --all --dry-run`).
- The **whole** command line is checked **before anything changes**, including before the first component of `--all` or `--defaults`.
- It holds for the CLI, the component scripts and the programs of the VM generator.

## Position

**Options go after the command.** "The command" is all its command words: `uninstall`, `service stop`, `config validate`, `run-phase link`, `component <type> <name> <action>`. After them, options and arguments are in any order, as today.

- `--dry-run`, `--json` and `--verbose` are refused before the command.
- `--help` and `--version` are accepted before the command only, and alone.
- `exec` is the exception: everything after `<name>` belongs to the tool, so the options of easy-cs-ai go between `exec` and `<type>` (`easy-cs-ai exec --dry-run engine ollama ps`).

This breaks `easy-cs-ai --dry-run <command>` and `easy-cs-ai --json <command>`. There is no transition period (`0.y.z`, see [versioning](../AGENTS.md#versioning)).

## General options

`--verbose` is accepted by every command.

| Command | `--dry-run` | `--json` |
| --- | --- | --- |
| `install`, `uninstall`, `add`, `remove`, `apply`, `script`, `deliver`, `run-phase`, `relink` | yes | yes |
| `integration <name> plan`, `apply`, `status`, `destroy` ([spec](spec-integration-commands.md)) | yes | yes |
| `service start`, `stop`, `enable`, `disable` | yes | yes |
| `component … <action>` that changes the component | yes | yes |
| `component … <action>` that only reads | no | yes |
| `status`, `service status`, `catalog`, `host`, `guide`, `config validate`, `config schema` | no | yes |
| `config new`, `config edit` | yes | no |
| `exec` | yes | no |
| `component`, `component <type>`, `integration` (the list), `help`, `version` | no | no |

## Options of each command

Only what is listed is accepted, plus the general options above.

| Command | Options |
| --- | --- |
| `install <type> <name>` | `--default`, `--keep-options`, `--lock-timeout`, and the `install` options the component declares in `describe` |
| `install [<type>] --defaults` | the same, **only if every component of the run accepts the option** |
| `uninstall <type> <name>`, `uninstall [<type>] --all` | `--purge`, `--force`, `--lock-timeout` |
| `add <model>` | `--engine`, `--chat-interface`, `--no-chat-interface`, `--defaults`, `--force` |
| `remove <model>`, `remove --all` | `--engine` |
| `apply <file>` | `--vm`, `--prune`, `--upgrade` |
| `service …` | as [spec: service commands](spec-service-commands.md), already enforced |
| `script <file>` | `--output-in`, `--output-as`, `--package-url`, `--package-version`, `--package-format`, `--package-sha256`, `--package-file`, `--upgrade` |
| `deliver <file>` | `--hosts`, `--generation`, `--phase`, `--only`, `--timeout-s`, `--yes` (`-y`), `--upgrade`, `--package-url`, `--package-version`, `--package-format`, `--package-sha256`, `--package-file` |
| `integration <name> <verb> <file>` | `--target`, `--yes`, `--create-only`, `--timeout-s`, and the options the integration adds, as [its spec](spec-integration-commands.md#commands) says |
| `config validate` | `--target`, `--vm` |
| `run-phase`, `relink` | as [spec: CLI](spec-cli.md#run-phase) and [spec: maintenance commands](spec-maintenance-commands.md) |
| `component … <action>` | the options of that action: `action_options` of `describe`, or the usage of the action in the [script contract](spec-script-contract.md) |

- An option of an action is refused on another action: `install … --purge` and `status --port 1` are errors.
- `uninstall … --purge` stays valid on a component that keeps no data (`llmfit`): it asks to delete all data, and there is none.
- A missing value is a usage error, as today.
- **An option is given once.** A repetition is refused, even with the same value, unless the option is made to be repeated: `--component` of `provisioning llmfit plan` (declared `repeatable` in `describe`), `--host` of `relink` and `run-phase link` (one per engine VM), `--endpoint` of `relink` (one per endpoint) and `--only` of `deliver` (one per VM).

## Tests

- One refusal test per command and per script action: unknown option, option of another action, option before the command, unexpected argument. Each checks exit 2 and that the state and the files are unchanged.
- `uninstall --all --dry-run` on an installed stack changes nothing (state, proxy configuration, no reload).
- The existing tests, the [guide](../install_scripts/guide.txt), the help tree, the generated scripts and the documentation move `--dry-run` and `--json` after the command.

## Help

`--help` after a command (`easy-cs-ai install --help`) is refused like any other misplaced option, except `component <type> <name> --help`. A help per command would be a new feature.
