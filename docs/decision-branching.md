# Decision: `main` is what is delivered, each version has its own branch

[← Back to docs](README.md)

**Status:** proposed (the model is approved by the developer, 2026-12-18; the wording is to be reviewed in this pull request). `main` is `0.1.0-rc4` and is the **last exception**: from `0.2.0` on, the rules below apply. Versions follow the [versioning rules](../AGENTS.md#versioning).

## Question

`main` receives every merged pull request, so it describes the work in progress and not what a user installs. How do we keep `main` coherent (code, documentation and packages that describe the same delivered version) while the next version is developed?

## Decision

- **`main`** holds only what is delivered. Nothing is developed on it. Each delivery is a **tag** `v<version>` on `main`.
- **`<version>`** (for example `0.2.0`, the name of the branch is the version without `v`) is the **integration branch** of the version in progress. Task branches start from `origin/<version>`, and their pull requests target `<version>` (one branch, one pull request, squash merge, as before).
- **Delivery.** `<version>` is merged into `main` with a **merge commit** (not a squash: a squash would make `main` and `<version>` diverge, and the next version would start from an inconsistent history), then `main` is tagged. The next branch `<next version>` is created from `main` after the delivery.
- **Before the delivery**, check that `main` is contained in `<version>`: `git merge-base --is-ancestor origin/main origin/<version>` must succeed. If a commit reached `main` between two deliveries (a pull request opened before this rule, an exception), merge `main` into `<version>` first with a merge commit, as for any other change of `<version>`; otherwise the delivery conflicts, or hides that commit.
- **`hotfix/<version>`** is created from the tag of a delivered version (`hotfix/0.1.0-rc4`) only when that version must be corrected before the next delivery. It is short-lived, its pull requests target it, the fix is tagged from it, and it is **merged back into the current `<version>`** so that the fix is not lost. The name says what the branch is for: a fix of a delivered version, not the preparation of a release.

## Consequences

- [AGENTS.md](../AGENTS.md) names the integration branch as the base of branches and the target of pull requests, and the checks after a merge compare with it.
- [TODO](../TODO/README.md), the `Status` of the specs and the [roadmap](status.md#roadmap) live in `<version>` and reach `main` at the delivery: `main` is never ahead of what was delivered.
- The README read on `main` describes the delivered version, not the one being prepared.
- A merged `<version>` is deleted after the delivery, like any merged branch.

## Alternatives

| | Why not |
| --- | --- |
| `main` as trunk with tags and `hotfix/*` only | `main` still shows work in progress, which is what this decision removes |
| A permanent `develop` branch | one long-lived branch for all versions: a delivery is a promotion of a moving target, and a version cannot be left aside while the next one starts |
| `release/<version>` for the work in progress | the name suggests a branch where a release is prepared, and is confused with the fix of a delivered one (hence `hotfix/`) |
