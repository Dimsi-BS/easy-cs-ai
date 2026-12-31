# Decision: one file per TODO entry

[← Back to docs](README.md)

**Status:** accepted (developer, 2026-12-31), **implemented** by the pull request that adds this page. The model is taken from [xiaut/regroup](https://github.com/xiaut/regroup/tree/main/TODO).

## Question

`TODO.md` is one file that almost every change edits. Concurrent branches conflict on it, and a long line cannot be handed to a new session by name.

## Decision

- **One file per entry**, `TODO/<name>.md`, flat; the area is a prefix of the name. The rules are in [TODO/README.md](../TODO/README.md). `TODO.md` is removed.
- **No index** of the entries: listing the folder is the index.
- **An entry is added in the current pull request.** The branch rules are unchanged.
- **Handing off** an entry is one sentence that names it, `Work on the TODO '<name>' (TODO/<name>.md)`, with no script.

## Alternatives

| | Why not |
| --- | --- |
| A sub-folder per area | a longer path to name, and areas move; a prefix sorts them as well |
| Keep `TODO.md` for the existing entries, files for the new ones | two places to read and to maintain |
| Push a new entry directly to `<version>`, as regroup does on `main` | visible at once, but an exception to "work on a branch" |
| A tmux script that opens one session per entry, as in regroup | it names one agent's command and needs `tmux`; [AGENTS.md](../AGENTS.md) is tool-neutral |

## Consequences

- Two branches that add or remove different entries no longer conflict.
- A new entry is visible to others only once its pull request is merged.
- An open branch that edits `TODO.md` gets a modify/delete conflict when it takes `<version>` in: move its change into the matching file of `TODO/`.
