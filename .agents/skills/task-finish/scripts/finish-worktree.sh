#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<'EOF'
usage: finish-worktree.sh [selector] [options]

  --key KEY      issue key whose worktree to close, e.g. DEMO-123
  --branch B     exact branch to close
  --path P       exact worktree path to close
  --repo PATH    repository (default: git root of $PWD)
  --dry-run      print what would be removed, change nothing

With no selector, the linked worktree of $PWD is closed. Called from inside the worktree it
closes, it ends that pane: the removal continues in a detached process and logs to
<git-common-dir>/task-finish.log. That detached run also archives the invoking OpenCode
session (OPENCODE_SESSION_ID) once the worktree and branch are gone; without OPENCODE_SESSION_ID
only the worktree and branch are removed.
EOF
}

die() { printf 'error: %s\n' "$*" >&2; exit 1; }

KEY="" BRANCH="" PATH_ARG="" REPO="" DRY=0

while [ $# -gt 0 ]; do
  case $1 in
    --key) KEY="${2:?--key needs a value}"; shift 2 ;;
    --branch) BRANCH="${2:?--branch needs a value}"; shift 2 ;;
    --path) PATH_ARG="${2:?--path needs a value}"; shift 2 ;;
    --repo) REPO="${2:?--repo needs a value}"; shift 2 ;;
    --dry-run) DRY=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) die "unknown argument: $1" ;;
  esac
done

[ "${HERDR_ENV:-}" = 1 ] || die "not running inside a herdr pane (HERDR_ENV != 1)"

if [ -z "$REPO" ]; then
  REPO=$(git rev-parse --show-toplevel 2>/dev/null) || die "not a git repository; pass --repo"
fi
common_dir=$(git -C "$REPO" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) ||
  die "not a git repository: $REPO"
REPO=$(dirname "$common_dir")
REPO=$(git -C "$REPO" rev-parse --show-toplevel) || die "not a git repository: $REPO"

if [ -z "$KEY$BRANCH$PATH_ARG" ]; then
  PATH_ARG=$(git rev-parse --show-toplevel 2>/dev/null) || die "not in a git worktree; pass --key, --branch or --path"
fi

worktrees=$(herdr worktree list --cwd "$REPO" 2>&1) ||
  die "herdr worktree list failed :: $worktrees"

pick() {
  printf '%s' "$worktrees" | jq -r --arg a "$1" --arg b "$2" --arg p "$3" '
    .result.worktrees[]
    | select(
        ($a != "" and (.branch | test("^[^/]+/" + $a + "/|^" + $a + "$")))
        or ($b != "" and .branch == $b)
        or ($p != "" and .path == $p)
      )
    | [.branch, .path, (.open_workspace_id // "-")] | @tsv'
}

matches=$(pick "$KEY" "$BRANCH" "$PATH_ARG")
count=$(printf '%s' "$matches" | grep -c . || true)
[ "$count" -gt 0 ] || die "no worktree matched (key=$KEY branch=$BRANCH path=$PATH_ARG) in $REPO"
[ "$count" -eq 1 ] || die "several worktrees matched; pass --branch or --path:
$matches"

IFS=$'\t' read -r branch path ws <<<"$matches"

[ "$path" != "$REPO" ] || die "refusing: $path is the main checkout"

self=0
[ -n "${HERDR_WORKSPACE_ID:-}" ] && [ "$ws" = "$HERDR_WORKSPACE_ID" ] && self=1

changes=$(git -C "$path" status --porcelain)
if [ -n "$changes" ]; then
  printf 'refusing: local changes in %s\n%s\n' "$path" "$changes" >&2
  exit 2
fi

if ref=$(git -C "$REPO" symbolic-ref --quiet refs/remotes/origin/HEAD 2>/dev/null) &&
  git -C "$REPO" rev-parse --verify --quiet "$ref^{commit}" >/dev/null; then
  base_ref=$ref
else
  base_ref=refs/heads/main
fi
case $base_ref in
  refs/remotes/*) base=${base_ref#refs/remotes/} ;;
  *) base=${base_ref#refs/heads/} ;;
esac
remote=""
if git -C "$REPO" merge-base --is-ancestor "$branch" "$base_ref" 2>/dev/null; then
  branch_safety="merged into $base"
elif mb=$(git -C "$REPO" merge-base "$base_ref" "$branch" 2>/dev/null) &&
  ! git -C "$REPO" diff --quiet "$mb" "$branch" 2>/dev/null &&
  git -C "$REPO" diff --quiet "$base_ref" "$branch" 2>/dev/null; then
  branch_safety="same tree as $base"
else
  branch_tip=$(git -C "$REPO" rev-parse --verify "$branch^{commit}")
  remote_tip=$(git -C "$REPO" ls-remote --exit-code origin "refs/heads/$branch" 2>/dev/null | awk 'NR == 1 {print $1}') ||
    remote_tip=""
  if [ -n "$remote_tip" ] &&
    { [ "$remote_tip" = "$branch_tip" ] ||
      { git -C "$REPO" cat-file -e "$remote_tip^{commit}" 2>/dev/null &&
        git -C "$REPO" merge-base --is-ancestor "$branch" "$remote_tip" 2>/dev/null; }; }; then
    branch_safety="pushed to origin/$branch"
    remote="origin/$branch"
  else
    die "refusing: $branch has commits that exist neither in $base nor on origin/$branch"
  fi
fi
if [ -z "$remote" ] && git -C "$REPO" rev-parse --verify --quiet "refs/remotes/origin/$branch" >/dev/null; then
  remote="origin/$branch"
fi

if [ "$ws" != "-" ]; then
  panes=$(herdr pane list --workspace "$ws" 2>&1) ||
    die "herdr pane list failed :: $panes"
  printf '%s' "$panes" | jq -e '.result.panes | type == "array" and all(.[]; (.pane_id | type) == "string")' >/dev/null 2>&1 ||
    die "unexpected herdr pane list output :: $panes"
  own_pane="${TASK_FINISH_OWN_PANE:-${HERDR_PANE_ID:-}}"
  while IFS= read -r pane; do
    [ -n "$pane" ] || continue
    if info=$(herdr agent get "$pane" 2>/dev/null); then
      status=$(printf '%s' "$info" | jq -er '.result.agent.agent_status | select(type == "string")') ||
        die "unexpected herdr agent output for $pane :: $info"
      [ "$status" = working ] && [ "$pane" != "$own_pane" ] &&
        die "refusing: agent in $pane is working"
      [ "$status" = blocked ] && [ "$pane" != "$own_pane" ] &&
        agent_note="agent in $pane was waiting for input"
    fi
  done < <(printf '%s' "$panes" | jq -r '.result.panes[].pane_id')
fi

sha=$(git -C "$REPO" rev-parse --short "$branch")

if [ "$DRY" = 1 ]; then
  printf 'would remove: %s\n' "$path"
  printf 'would close:  workspace %s\n' "$ws"
  printf 'would delete: branch %s (%s, %s)\n' "$branch" "$sha" "$branch_safety"
  [ "$self" = 1 ] && printf 'would end:    this pane (%s); the script finishes detached\n' "$ws"
  exit 0
fi

if [ "$self" = 1 ]; then
  log="$(git -C "$REPO" rev-parse --path-format=absolute --git-common-dir)/task-finish.log"
  printf 'closing: %s\n' "$path"
  printf 'ending:  this pane (%s); removal continues detached\n' "$ws"
  [ -n "${OPENCODE_SESSION_ID:-}" ] && printf 'ending:  session %s is archived after removal\n' "$OPENCODE_SESSION_ID"
  printf 'log:     %s\n' "$log"
  ( cd "$REPO" && exec setsid env -u HERDR_WORKSPACE_ID -u HERDR_PANE_ID TASK_FINISH_OWN_WS="$ws" \
      TASK_FINISH_OWN_PANE="${HERDR_PANE_ID:-}" \
      TASK_FINISH_ARCHIVE_SESSION="${OPENCODE_SESSION_ID:-}" \
      bash "$(readlink -f "$0")" --repo "$REPO" --path "$path" ) >"$log" 2>&1 </dev/null &
  exit 0
fi

if [ "$ws" != "-" ]; then
  out=$(herdr worktree remove --workspace "$ws" 2>&1) ||
    die "herdr worktree remove failed :: $out"
  removed_via="herdr workspace $ws"
else
  git -C "$REPO" worktree remove "$path" ||
    die "git worktree remove failed for $path"
  removed_via="git"
fi

git -C "$REPO" branch -D "$branch" >/dev/null ||
  die "checkout removed, but deleting $branch failed"

printf 'removed: %s (%s)\n' "$path" "$removed_via"
printf 'deleted: branch %s (%s, %s)\n' "$branch" "$sha" "$branch_safety"

archive_session=""
if [ "$ws" != "-" ] && [ -n "${TASK_FINISH_OWN_WS:-}" ] && [ "$TASK_FINISH_OWN_WS" = "$ws" ]; then
  archive_session="${TASK_FINISH_ARCHIVE_SESSION:-}"
fi
if [ -n "$archive_session" ]; then
  out=$(opencode api patch "/api/session/$archive_session" -d '{"archived":true}' 2>&1) ||
    die "removal of $path and branch $branch stands, but archiving session $archive_session failed; its history was not deleted by this command :: $out"
  printf 'archived: session %s\n' "$archive_session"
fi

[ -n "${agent_note:-}" ] && printf 'note:    %s\n' "$agent_note"
[ -n "$remote" ] && printf 'kept:    %s stays\n' "$remote"
exit 0
