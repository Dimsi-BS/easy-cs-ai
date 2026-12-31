# `script --output-in`, never run through the library

Connecting the shared library of the integrations (`vm_script/lib/integration.sh`, [spec](../docs/spec-integration-commands.md)): written and unit-tested against a fake integration and a fake `easy-cs-ai deliver`/`script` (`tests/unit/integration.bats`); `kvm` and `cloudstack` build on it. Checked against the real `script` and `deliver --dry-run` (no VM), not against real phases. The command `easy-cs-ai integration` calls `integration_main` (the dispatcher is done; `kvm` is shipped, never run on a real hypervisor).

**`script --output-in`** (merged, #76): the library writes the generation through `_int_generate`, which calls `easy-cs-ai script <config> --json --output-in <parent>` and reads `.directory` of its result (`EASY_CS_AI_SCRIPT_OUTPUT_OPT` can name another option); the `directory` key was checked by reading `generator.sh`, the library was never run against the real command.
