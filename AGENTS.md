# Instructions for AI agents

These instructions are for every AI agent and every contributor, whatever the tool. Keep them tool-neutral: plain `git` and shell commands, no tool-specific paths or features.

## Context

- **Read [README.md](README.md) first**, then [docs/README.md](docs/README.md) for the specs and decisions.
- **[TODO.md](TODO.md) lists the gap between what is specified and what is implemented.** Specs often describe more than the code does: before assuming a feature exists because a spec describes it, check the `Status` of the spec and [TODO.md](TODO.md).
- **Keep [TODO.md](TODO.md) up to date in the same change**: add a line when you specify something you do not implement, remove it when you implement it (and update the spec's `Status` and the [roadmap](docs/status.md#roadmap)).

## Specification before implementation

Unless the task is a well-defined TODO, do not start implementing right away: settle the specification with the developer (a `docs/spec-*.md`, or a `docs/decision-*.md` for a design choice) and wait for an explicit approval before writing code.

## Branches and pull requests

- Start from up-to-date remote refs: run `git fetch --all --prune`, never from a stale local branch.
- On Windows, if WSL is available, prefer to clone the repository inside the WSL file system (for example under `~`, not under `/mnt/c`), check out the working branch there and work from that clone: it is faster. The WSL home directory (`~`) may contain its own `AGENTS.md`: if it does, read it and follow it.
- The base branch is not always `main` (a version may have its own branch). Before creating the branch, ask the developer which branch to start from, or at least look at the remote branches and state your choice: the pull request targets that same branch.
- One branch and one pull request per task. Work on a branch, never directly on `main`.
- Open the pull request on the first push, as a draft while the work is not ready. The developer decides when it is merged.
- Once the pull request exists, the name of the working session (the agent or contributor session tied to the branch) must start with the pull request number, for example `#57 Short description`. Rename the session right after opening the pull request.
- Do not stack unrelated changes on a branch: a fix that does not need the current context gets its own branch and pull request, or a line in [TODO.md](TODO.md).
- When you notice something relevant that is outside the current pull request (a defect, a gap, a missing check), you can propose to the developer to record it as a line in [TODO.md](TODO.md); if they agree, add the line yourself in the current change, and do not fix it there.
- A branch checked out in a worktree must live outside the tracked files: use `.worktrees/<name>` (ignored by `.gitignore`).

## After a merge

Merges are squash merges, so a merged branch is not an ancestor of `main` and `git branch --merged` or `git cherry` cannot tell whether it is merged. Before deleting a branch:

1. `git fetch --all --prune`
2. `git diff origin/main <branch>` must be empty. If not, keep the branch and report what is missing.
3. Only then remove the worktree (`git worktree remove .worktrees/<name>`) and delete the remote branch (`git push origin --delete <branch>`).

Once a pull request is merged, also update the main checkout (the repository's primary working directory, where `main` is checked out) so that it does not stay behind `origin/main`. This keeps AGENTS.md up to date in the place where agents and contributors actually read it: a stale checkout would serve outdated rules. From that directory, run `git fetch --all --prune` then `git merge --ff-only origin/main`. If the fast-forward fails or the checkout has uncommitted changes, do not force it: report it to the developer.

## Reporting

When you apply a rule above, cite it in a few words (for example "worktree under `.worktrees/`") instead of explaining it again.
