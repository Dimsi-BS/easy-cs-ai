# Decision: `main` is what is delivered, each release candidate has its own branch

[← Back to docs](README.md)

**Status:** proposed (the model is approved by the developer, 2026-12-18; the wording is to be reviewed in this pull request). `main` is `rc4` and is the **last exception**: from `rc5` on, the rules below apply.

## Question

`main` receives every merged pull request, so it describes the work in progress and not what a user installs. How do we keep `main` coherent (code, documentation and packages that describe the same delivered version) while the next version is developed?

## Decision

- **`main`** holds only what is delivered. Nothing is developed on it. Each delivery is a **tag** `v<version>` on `main`.
- **`rc<N>`** (for example `rc5`) is the **integration branch** of the version in progress. Task branches start from `origin/rc<N>`, and their pull requests target `rc<N>` (one branch, one pull request, squash merge, as before).
- **Delivery.** `rc<N>` is merged into `main` with a **merge commit** (not a squash: a squash would make `main` and `rc<N>` diverge, and the next version would start from an inconsistent history), then `main` is tagged. The next branch `rc<N+1>` is created from `main` after the delivery.
- **`hotfix/<version>`** is created from the tag of a delivered version (`hotfix/1.0.0-rc4`) only when that version must be corrected before the next delivery. It is short-lived, its pull requests target it, the fix is tagged from it, and it is **merged back into the current `rc<N>`** so that the fix is not lost. The name says what the branch is for: a fix of a delivered version, not the preparation of a release.

## Consequences

- [AGENTS.md](../AGENTS.md) names the integration branch as the base of branches and the target of pull requests, and the checks after a merge compare with it.
- [TODO.md](../TODO.md), the `Status` of the specs and the [roadmap](status.md#roadmap) live in `rc<N>` and reach `main` at the delivery: `main` is never ahead of what was delivered.
- The README read on `main` describes the delivered version, not the one being prepared.
- A merged `rc<N>` is deleted after the delivery, like any merged branch.

## Alternatives

| | Why not |
| --- | --- |
| `main` as trunk with tags and `hotfix/*` only | `main` still shows work in progress, which is what this decision removes |
| A permanent `develop` branch | one long-lived branch for all versions: a delivery is a promotion of a moving target, and a version cannot be left aside while the next one starts |
| `release/<version>` for the work in progress | the name suggests a branch where a release is prepared, and is confused with the fix of a delivered one (hence `hotfix/`) |
