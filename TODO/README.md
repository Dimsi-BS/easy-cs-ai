# TODO: specified, not implemented

[← Back to project root](../README.md)

This folder holds the **gap between what is specified (or decided) and what is implemented**, **one file per entry**: `TODO/<name>.md`. We often specify more than we build right away; the specs in [docs](../docs/README.md) say what the product will be, these files say what it is not yet. Why one file per entry: [decision](../docs/decision-todo.md).

## What goes here

- An item is *specified, not implemented*, or *implemented, not verified* (written and unit-tested, never run in the real environment). Nothing here is a bug of what exists, except what was noticed out of scope and agreed with the developer ([AGENTS.md](../AGENTS.md#branches-and-pull-requests)).
- A spec that is only `proposed` can still change: the item is then a candidate, not a commitment.

## How to write an entry

- `<name>` is short and stable, in lowercase words joined by `-`. It starts with the area when there is one (`kvm-`, `cloudstack-`, `integration-`, `librechat-`, ...); `verify-` marks *implemented, not verified*.
- The file starts with a `# Title`, then says what, the spec that defines it, what exists today, and what blocks it or depends on it when that matters. It is **self-contained**: someone who was not there can start from it.
- **When you specify something you do not implement in the same change, add a file.** It goes in the branch and the pull request of the current change, never directly on `main` or `<version>`.
- **One file, one task.** Do not keep an index of the entries: a shared list is what made concurrent branches conflict.

## Listing the entries

```bash
ls TODO/            # all of them
ls TODO/kvm-*       # one area
grep -h '^# ' TODO/*.md
```

## Working on an entry

- Start a new session, or a new contribution, with this sentence, naming the entry by its file name: `Work on the TODO '<name>' (TODO/<name>.md)`.
- The pull request that implements an entry **deletes its file** in the same change (and updates the `Status` of the spec and the [roadmap](../docs/status.md#roadmap)). If only a part is done, rewrite the file to what is left, or split it.
- Whether an entry is a well-defined task, to implement without a new specification, follows [the specification rule](../AGENTS.md#specification-before-implementation).
