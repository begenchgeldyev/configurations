---
name: task-finish
description: >
  Use when work in a herdr worktree is finished and it should be torn down: close the workspace,
  delete the checkout, delete the branch, archive the session. Says "закрой worktree", "закончили по задаче", "убери
  ветку и worktree", "закрыть тикет worktree", or asks to clean up after a merged or pushed branch.
---

# task-finish — close a finished worktree

Removal is destructive and has no undo, so it runs on evidence, not on the word "готово".

## What blocks it

| State | Result |
|---|---|
| Local changes — staged, unstaged or untracked | `refusing: local changes` + the `git status --porcelain` lines, exit 2 |
| Commits not in the base, and a fresh `git ls-remote` does not prove the local tip is the remote tip or its ancestor | `refusing: … exists neither in <base> nor on origin/<branch>`, exit 1 |
| Another agent in that workspace is `working` — every pane except the invoking one | `refusing: agent in <pane> is working`, exit 1 |
| The path is the repository's main checkout | refuse — never removed |

A `blocked` agent (waiting on a question) is reported as a note, not a refusal. A clean worktree is
closed without further questions when the branch is merged into the base, carries the same tree as
the base with a non-empty change of its own, or when a fresh
`git ls-remote` proves the local tip is the remote tip or its ancestor. The base is the target of
`origin/HEAD` (`origin/main`), or local `main` when there is no tracking ref. Cached
`origin/<branch>` refs prove nothing: an unpushed tail, a stale ref or a branch already deleted on
the server is refused. "Same tree" is content equality, not merge provenance, and a branch whose
net change is empty is refused.

When the worktree is the one you are running in, herdr removes the workspace, and that closes this
UI pane; the session ends there and the rest (branch deletion, then archiving the session that
asked, when `OPENCODE_SESSION_ID` is set) runs in a detached worker. The `closing:` and `ending:`
lines only launch it: they are not completion. The teardown is done when the log says `removed:`,
`deleted:` and, if a session was involved, `archived:`. The log lands in the repository's common
git dir, `<git-common-dir>/task-finish.log` (`git rev-parse --git-common-dir`), not in the
checkout that disappears. The worker is pinned to the invoking pane and workspace, so only that
pane is exempt from the working check; a working sibling still refuses. That is the intended
ending, not a failure.

The invoking OpenCode session is archived only when the closed worktree is the caller's own and
the worker carries the matching workspace and session id: it calls the server's
`PATCH /api/session/<id>` with `{"archived":true}`, which keeps the session's history. Another
worktree, `--dry-run`, a refusal or a failed removal never touch OpenCode; without
`OPENCODE_SESSION_ID` a manual run removes only the worktree and branch. If cleanup succeeds but
the archive request fails, the log's `error:` line reports the cleanup that stands, and this
command does not delete the session's history.

The branch's remote ref stays: an open merge request still needs it. Remote branch cleanup is
outside this skill's scope.

## Workflow

**Do not ask for confirmation.** The user saying the work is finished is the confirmation; the
script's own refusals are the only gate. No local changes and nothing to lose — run it, then
report. Asking "закрывать?" after the script already decided is noise, and from inside the
worktree it is impossible anyway: the pane ends with the run.

1. **Pick the target.** Default is the worktree you are in; otherwise name it:

   ```bash
   bash ~/.agents/skills/task-finish/scripts/finish-worktree.sh
   bash ~/.agents/skills/task-finish/scripts/finish-worktree.sh --key DEMO-123
   bash ~/.agents/skills/task-finish/scripts/finish-worktree.sh --branch feature/DEMO-123/example-change
   bash ~/.agents/skills/task-finish/scripts/finish-worktree.sh --path ~/.herdr/worktrees/example-repo/example-worktree
   ```

   `--repo` when the worktree is not under the current repository. `--dry-run` prints what would
   be removed and changes nothing.

2. **Act on the refusal, not around it.** Dirty files are the user's work: report them and stop.
   Only the user decides whether to commit, stash or discard. Never `--force`, never
   `rm -rf`, never a hand-made `git branch -D` to get past a refusal.

3. **Report** the script's lines: what was removed, which branch and SHA were deleted, where the
   session went if it was archived, and where the work still lives (base branch, or
   `origin/<branch>`). Closing your own worktree ends this session mid-run, so say in one line
   what is being closed and where the log lands before starting it — that line is the only report
   the user gets from inside, and it is a launch, not a result. Completion is the log's
   `removed:` / `deleted:` / `archived:` lines; read them before calling the task finished, and if
   the archive failed after cleanup, report that instead.

## Common mistakes

| Mistake | Why it is wrong |
|---|---|
| Closing the herdr workspace, then `herdr worktree remove --workspace` | After the close the workspace is gone and the remove fails with `workspace_not_found`; `worktree remove` already closes it |
| `git branch -D` while the worktree still has it checked out | Git refuses; remove the checkout first |
| Removing the branch with unpushed commits because "the MR is merged" | A push-source MR keeps the commits on `origin`; a squash merge keeps only the content. The script asks `origin` for the branch tip and checks ancestry instead of trusting a cached ref |
| Treating a squash merge as "commits not in base" by hand | The script accepts a branch with the base's tree only when the branch has a non-empty change of its own; it reports `same tree as <base>`, not merge provenance |
| Treating every pane in the workspace as self | Only the exact `HERDR_PANE_ID` is exempt; a working sibling still blocks |
| Deleting the remote branch of an open MR | The merge request loses its source; leave remote cleanup until after the merge |
| Reporting `closing:` / `ending:` as done | Those lines only start the detached worker; the result is in the log |
| Expecting an archive for another worktree, `--dry-run` or a refusal | Archival needs the caller's own matching workspace and `OPENCODE_SESSION_ID`; without a teardown OpenCode is not called |
| Reporting a failed archive as a failed teardown | The worktree and branch are already gone; the log's `error:` is the truth and the command did not delete session history |
