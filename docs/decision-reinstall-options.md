# Decision: installing again and the options it does not repeat

[← Back to docs](README.md)

**Status:** accepted (option **C**, approved by the developer, 2026-12-05), **implemented** for `ollama`, `vllm`, `nginx`, `libre-chat` and `llmfit` (`options_reset_begin` / `options_reset_end` in `install_scripts/lib/common.sh`, tests in each `*.bats`). The `warnings` entry of `--json` (`option_reset`, in the result document of the CLI, [spec](spec-capabilities.md#result-of-the-changing-commands)) and the warnings shown by `easy-cs-ai install … --dry-run` are implemented too. The `lifecycle.sh` scenario change (step 4: LibreChat moved off its default ports, then the registration closed with `--keep-options`) is written, **not run on a VM**. See [TODO](../TODO.md#maintenance-by-hand-gaps).

## Question

A component installed with `--port 4000` and installed again with `--allow-registration false` alone **listens on its default port again**: `install` resolves each option from what it is given (flag, environment) and otherwise from the default, never from the state ([`resolve_options`](../install_scripts/proxy/nginx.sh) and its equivalents). [maintenance](maintenance.md#change-the-options-of-a-component) documents it as a rule, and `ollama.bats`, `libre-chat.bats` and `nginx.bats` test it. The **other actions** of the same components (`add-upstream`, `status`, `uninstall`…) do the opposite: `adopt_recorded_params` makes them use the options recorded at install. Is the reset the wanted behaviour for `install`?

What is **kept** by an install again, whatever the answer: the models, the endpoints, the sites and the **secrets** (API key, database password).

## What the reset costs

- **A silent change on a running stack.** Closing the registration (`install chat-interface libre-chat --allow-registration false`) while forgetting `--port 4000` moves the web interface to its default port: the proxy site and the users' bookmarks stop working, with exit 0 and no message. An administrator has to remember, or read from `status`, every option of a component to change one: it is the [most frequent task](maintenance.md#change-the-options-of-a-component) of the page.
- A package that adds an option later does not add the problem (a new option has a default), but one that **changes a default** changes every component installed again without it, which [the update](spec-update.md) otherwise takes care to avoid.

## What the reset buys

- **`install` and `apply` are declarations.** `apply` passes the options of the file and nothing else, so `apply` of a file converges to **what the file says**; the generated scripts are the same. If an install adopted the recorded options, a file that omits `--port` would converge to *whatever port the stack had*: the same file would give different results on two VMs with different histories, and the file would no longer describe the stack. That contradicts goal 3 of [rc4](rc4.md#goal) (trust it, a script run twice changes nothing, reproducible) and the [idempotence of the contract](spec-script-contract.md#idempotence) (the same command, the same result).
- **A way back to a default.** With adoption, returning to a default needs a value for it (`--port default`) or a reset flag, or the option is stuck at its recorded value.
- It is **already implemented and tested**, and the page documents it.

## Options

| | Behaviour of `install` again | Silent change | Reproducible (`apply`, scripts) | Cost |
| --- | --- | --- | --- | --- |
| **A. Keep the reset** | unchanged | **yes**: the trap stays | yes | none |
| **B. Adopt the recorded options** | every option not given keeps its recorded value | no | **no**: the result depends on the history | a way to reset an option; `apply` becomes history-dependent; every component changes |
| **C. Keep the reset, make it visible, offer an opt-in to keep** | unchanged by default; a `WARN` names each option that returns to its default; `--keep-options` adopts the recorded values for the options not given | no (the change is announced; the trap needs the flag to be avoided) | yes (`apply` and the scripts never use the flag) | one warning and one flag per component, in the common code |

## Recommendation: **C**

Keep the default of A, because the file must be what describes a stack, and that is the property that makes a re-run, an update and a replaced VM safe. Close its trap with the two cheap, local pieces of C.

1. **Announce what resets.** When `install` runs on a component that is installed and an option **not given** has a recorded value different from the value it is about to take, it prints one `WARN` per option **before** changing anything, and the exit code does not change:

   ```text
   [WARN] libre-chat: port was 4000 and goes back to its default 3080 (not repeated on this command line)
   [WARN] libre-chat: use --keep-options to keep the recorded options, or repeat --port 4000
   ```

   `--dry-run` prints the same lines as part of the plan, so a person sees it before running. A secret option is never named with a value; the warning concerns the **non-secret** options of the component only (the secrets are kept already). With `--json`, a `warnings` entry (`option_reset`, with the option, the old and the new value).
2. **`--keep-options`** (an option of `install`, accepted by every component, **not** of `apply`, whose file is the declaration): an option not given takes its **recorded** value instead of its default; an option given wins; the environment channel counts as given. An option recorded and **not in the component any more** (a package that dropped it) is ignored with a `WARN`. With nothing recorded (a first install) it changes nothing. The task of the page becomes `install chat-interface libre-chat --keep-options --allow-registration false`.

**Why not B.** The cost of B falls on the property the project is built on (a declaration converges to the file), to remove a hazard that a visible warning and an opt-in already remove. B can still be reached later from C by making the flag the default, with an announcement; the reverse is a breaking change of the opposite kind.

## What would change if C is accepted

- `resolve_options` of each component (`ollama.sh`, `libre-chat.sh`, `nginx.sh`, `vllm.sh`, `llmfit`): the comparison with `.params` of the state for the warning, and `--keep-options` using the same `adopt_recorded_params` that the other actions already have (**no new mechanism**: the function exists in each component).
- The `describe` of each component (the option `keep-options`), [spec: script contract](spec-script-contract.md#parameters) (a common option of `install`), [spec: CLI](spec-cli.md#install) (forwarded as it is).
- Tests, in each of `ollama.bats`, `libre-chat.bats`, `nginx.bats` (and `vllm.bats`): the warning for an option that returns to its default, none when it is repeated or unchanged, none on a first install, `--dry-run` and `--json`, `--keep-options` keeps the recorded values, an option given wins, an environment value counts as given, the secrets and the models are kept in both, `apply` does not accept the flag. Scenario: `lifecycle.sh` step 4 (LibreChat) changes the registration with `--keep-options` and checks the port.
- [maintenance](maintenance.md): the two "Installing again" sentences change from a rule to what the flag does; [TODO](../TODO.md#maintenance-by-hand-gaps) loses the line.

## Open questions

- **Accept C, or choose A or B?** The recommendation is C; if the developer prefers A (no change, the page keeps its rule and the warning only), the warning of point 1 is still worth keeping alone.
- **Should `--keep-options` also be the default when there is no TTY or no file?** Recommended no: one behaviour, whatever the caller.
- **Where is the recorded value read from?** The `params` of the state, as `adopt_recorded_params` does. A component installed by an older package whose state lacks a param gets its default for it, with the warning.
