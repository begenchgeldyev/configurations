#!/usr/bin/env bash
set -euo pipefail

script=$(readlink -f "$(dirname "${BASH_SOURCE[0]}")/../scripts/finish-worktree.sh")
tmp=$(mktemp -d "${TMPDIR:-/tmp}/task-finish-test.XXXXXX")
trap 'rm -rf "$tmp"' EXIT

fail() { printf 'not ok: %s\n' "$*" >&2; exit 1; }
ok() { printf 'ok: %s\n' "$*"; }

bin="$tmp/bin"
mkdir -p "$bin"

cat >"$bin/herdr" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
case "$1 $2" in
  "worktree list")
    jq -n --arg branch "$HERDR_FAKE_BRANCH" --arg path "$HERDR_FAKE_PATH" --arg ws "$HERDR_FAKE_WS" \
      '{result: {worktrees: [{branch: $branch, path: $path, open_workspace_id: $ws}]}}'
    ;;
  "worktree remove")
    printf 'herdr remove %s\n' "$4" >>"$ORDER_LOG"
    if [ "${HERDR_FAKE_REMOVE_FAIL:-0}" = 1 ]; then
      printf 'herdr: workspace removal refused\n' >&2
      exit 1
    fi
    git -C "$HERDR_FAKE_REPO" worktree remove "$HERDR_FAKE_PATH"
    ;;
  "pane list")
    if [ "${HERDR_FAKE_PANE_LIST_FAIL:-0}" = 1 ]; then
      printf 'herdr: pane list failed\n' >&2
      exit 1
    fi
    if [ "${HERDR_FAKE_PANE_BAD:-0}" = 1 ]; then
      printf '{"result": {}}\n'
    elif [ -z "${HERDR_FAKE_PANES:-}" ]; then
      printf '{"result": {"panes": []}}\n'
    else
      printf '%s' "$HERDR_FAKE_PANES" | tr ',' '\n' | jq -R . | jq -s '{result: {panes: map({pane_id: .})}}'
    fi
    ;;
  "agent get")
    pane=${3:-}
    case ",${HERDR_FAKE_WORKING:-}," in
      *",$pane,"*) printf '{"result": {"agent": {"agent_status": "working"}}}\n'; exit 0 ;;
    esac
    case ",${HERDR_FAKE_BLOCKED:-}," in
      *",$pane,"*) printf '{"result": {"agent": {"agent_status": "blocked"}}}\n'; exit 0 ;;
    esac
    exit 1
    ;;
  *)
    printf 'unexpected herdr call: %s\n' "$*" >&2
    exit 1
    ;;
esac
EOF

cat >"$bin/opencode" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf 'opencode call: %s\n' "$*" >>"$ORDER_LOG"
[ "${1:-}" = api ] && [ "${2:-}" = patch ] || { printf 'unexpected opencode call\n' >&2; exit 1; }
[ "${3:-}" = "/api/session/$OPENCODE_FAKE_ID" ] || { printf 'wrong session: %s\n' "${3:-}" >&2; exit 1; }
[ "${4:-}" = -d ] || { printf 'missing body flag\n' >&2; exit 1; }
[ "${5:-}" = '{"archived":true}' ] || { printf 'wrong body: %s\n' "${5:-}" >&2; exit 1; }
if git -C "$HERDR_FAKE_REPO" rev-parse --verify --quiet "refs/heads/$HERDR_FAKE_BRANCH" >/dev/null; then
  printf 'archive before branch deletion\n' >>"$ORDER_LOG"
  exit 3
fi
printf 'archive-attempt\n' >>"$ORDER_LOG"
[ "${OPENCODE_FAKE_FAIL:-0}" = 1 ] && exit 1
printf 'archived\n' >>"$ORDER_LOG"
EOF
chmod +x "$bin/herdr" "$bin/opencode"

sid=ses_0123456789abcdefghijklmnop
branch=feature/TEST/foo
ws=wTEST
log_name=task-finish.log

new_repo() {
  local dir=$tmp/$1
  repo=$dir/repo
  wt=$dir/wt
  order=$dir/order.log
  mkdir -p "$dir"
  : >"$order"
  git init -q -b main "$repo"
  git -C "$repo" config user.email test@example.com
  git -C "$repo" config user.name test
  printf 'base\n' >"$repo/file"
  git -C "$repo" add file
  git -C "$repo" commit -qm base
  git -C "$repo" branch "$branch"
  git -C "$repo" worktree add -q "$wt" "$branch"
  printf 'work\n' >"$wt/file"
  git -C "$wt" commit -qam work
  git -C "$repo" merge -q --ff-only "$branch"
}

new_repo_origin() {
  local dir=$tmp/$1
  repo=$dir/repo
  wt=$dir/wt
  order=$dir/order.log
  mkdir -p "$dir"
  : >"$order"
  git init -q --bare "$dir/origin.git" >/dev/null 2>&1
  git init -q -b main "$repo"
  git -C "$repo" config user.email test@example.com
  git -C "$repo" config user.name test
  printf 'base\n' >"$repo/file"
  git -C "$repo" add file
  git -C "$repo" commit -qm base
  git -C "$repo" remote add origin "$dir/origin.git"
  git -C "$repo" push -q origin main
  git -C "$repo" fetch -q origin
  git -C "$repo" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main
  git -C "$repo" branch "$branch"
  git -C "$repo" worktree add -q "$wt" "$branch"
  printf 'work\n' >"$wt/file"
  git -C "$wt" commit -qam work
}

new_repo_reverted() {
  local dir=$tmp/$1
  repo=$dir/repo
  wt=$dir/wt
  order=$dir/order.log
  mkdir -p "$dir"
  : >"$order"
  git init -q -b main "$repo"
  git -C "$repo" config user.email test@example.com
  git -C "$repo" config user.name test
  printf 'base\n' >"$repo/file"
  git -C "$repo" add file
  git -C "$repo" commit -qm base
  git -C "$repo" branch "$branch"
  git -C "$repo" worktree add -q "$wt" "$branch"
  printf 'temp\n' >"$wt/temp"
  git -C "$wt" add temp
  git -C "$wt" commit -qm add
  git -C "$wt" rm -q temp
  git -C "$wt" commit -qm revert
}

run() {
  env -u OPENCODE_SESSION_ID -u HERDR_PANE_ID -u HERDR_WORKSPACE_ID \
    -u TASK_FINISH_OWN_WS -u TASK_FINISH_OWN_PANE -u TASK_FINISH_ARCHIVE_SESSION \
    PATH="$bin:$PATH" HERDR_ENV=1 \
    HERDR_FAKE_REPO="$repo" HERDR_FAKE_PATH="$wt" HERDR_FAKE_BRANCH="$branch" HERDR_FAKE_WS="$ws" \
    ORDER_LOG="$order" OPENCODE_FAKE_ID="$sid" "$@"
}

wait_log() {
  local file=$1 pattern=$2 i
  for i in $(seq 1 100); do
    [ -f "$file" ] && grep -qE "$pattern" "$file" && return 0
    sleep 0.1
  done
  return 1
}

branch_exists() { git -C "$repo" show-ref --verify --quiet "refs/heads/$branch"; }

new_repo self
if out=$( ( cd "$wt" && run HERDR_WORKSPACE_ID="$ws" OPENCODE_SESSION_ID="$sid" \
    HERDR_PANE_ID=paneSelf HERDR_FAKE_PANES=paneSelf HERDR_FAKE_WORKING=paneSelf bash "$script" ) 2>&1 ); then
  :
else
  fail "self run exited nonzero: $out"
fi
log=$repo/.git/$log_name
wait_log "$log" '^(archived:|error:)' || fail "self run never finished: $(cat "$log" 2>/dev/null)"
grep -q "^archived: session $sid" "$log" || fail "log misses archive line: $(cat "$log")"
grep -q '^removed: ' "$log" || fail "log misses removal line"
[ ! -e "$wt" ] || fail "worktree survived"
if branch_exists; then fail "branch survived"; fi
awk '/herdr remove/{r=NR} /opencode call/{o=NR} END{exit !(r && o && r<o)}' "$order" ||
  fail "archive did not follow workspace removal: $(cat "$order")"
grep -q '^archive-attempt' "$order" || fail "session archive was not attempted"
grep -q '^archived' "$order" || fail "branch still present when archive ran"
case $out in
  *"removed:"*|*"archived:"*) fail "foreground claimed completion: $out" ;;
esac
case $out in
  *"log:"*"$log"*) : ;;
  *) fail "foreground did not point at the log: $out" ;;
esac
case $out in
  *"session $sid is archived after removal"*) : ;;
  *) fail "foreground did not announce the pending archive: $out" ;;
esac
ok "self teardown removes worktree and branch, then archives the session"

new_repo manual
if out=$( ( cd "$wt" && run HERDR_WORKSPACE_ID="$ws" bash "$script" ) 2>&1 ); then
  :
else
  fail "manual self run exited nonzero: $out"
fi
log=$repo/.git/$log_name
wait_log "$log" '^deleted: branch' || fail "manual run never finished: $(cat "$log" 2>/dev/null)"
grep -q '^removed: ' "$log" || fail "manual run misses removal"
grep -q '^archived' "$log" && fail "manual run archived a session"
grep -q 'opencode' "$order" && fail "manual run called opencode: $(cat "$order")"
[ ! -e "$wt" ] || fail "manual worktree survived"
if branch_exists; then fail "manual branch survived"; fi
case $out in
  *"archived:"*) fail "manual run claimed an archive: $out" ;;
esac
ok "without OPENCODE_SESSION_ID only the worktree and branch are removed"

new_repo dryrun
if out=$( ( cd "$wt" && run HERDR_WORKSPACE_ID="$ws" OPENCODE_SESSION_ID="$sid" bash "$script" --dry-run ) 2>&1 ); then
  :
else
  fail "dry run exited nonzero: $out"
fi
case $out in
  *"would remove: $wt"*) : ;;
  *) fail "dry run did not describe the removal: $out" ;;
esac
[ -d "$wt" ] || fail "dry run removed the worktree"
branch_exists || fail "dry run deleted the branch"
[ -s "$order" ] && fail "dry run touched a service: $(cat "$order")"
[ -e "$repo/.git/$log_name" ] && fail "dry run launched a detached worker"
ok "dry run changes nothing"

new_repo dirty
printf 'scratch\n' >"$wt/scratch"
if out=$( ( cd "$wt" && run HERDR_WORKSPACE_ID="$ws" OPENCODE_SESSION_ID="$sid" bash "$script" ) 2>&1 ); then
  fail "dirty worktree was closed"
else
  rc=$?
fi
[ "$rc" = 2 ] || fail "dirty worktree exited $rc, expected 2"
case $out in
  *"refusing: local changes"*) : ;;
  *) fail "dirty refusal was not reported: $out" ;;
esac
[ -d "$wt" ] || fail "dirty worktree was removed"
[ -s "$order" ] && fail "dirty refusal touched a service: $(cat "$order")"
ok "local changes block the teardown and the archive"

new_repo external
if out=$( ( cd "$repo" && run HERDR_WORKSPACE_ID=wSELF OPENCODE_SESSION_ID="$sid" \
    TASK_FINISH_OWN_WS=wOTHER TASK_FINISH_ARCHIVE_SESSION="$sid" bash "$script" --path "$wt" ) 2>&1 ); then
  :
else
  fail "external run exited nonzero: $out"
fi
case $out in
  *"removed: $wt"*) : ;;
  *) fail "external teardown did not report removal: $out" ;;
esac
case $out in
  *"deleted: branch $branch"*) : ;;
  *) fail "external teardown did not report branch deletion: $out" ;;
esac
[ ! -e "$wt" ] || fail "external worktree survived"
if branch_exists; then fail "external branch survived"; fi
grep -q 'herdr remove' "$order" || fail "external removal did not go through herdr"
grep -q 'opencode' "$order" && fail "external target archived the invoking session: $(cat "$order")"
ok "another worktree is torn down without touching the invoking session"

new_repo blocked
if out=$( ( cd "$repo" && run HERDR_WORKSPACE_ID=wSELF OPENCODE_SESSION_ID="$sid" \
    HERDR_FAKE_REMOVE_FAIL=1 bash "$script" --path "$wt" ) 2>&1 ); then
  fail "refused workspace removal was reported as success"
else
  rc=$?
fi
[ "$rc" = 1 ] || fail "blocked removal exited $rc, expected 1"
case $out in
  *"herdr worktree remove failed"*) : ;;
  *) fail "blocked removal was not reported: $out" ;;
esac
[ -d "$wt" ] || fail "blocked removal deleted the checkout"
branch_exists || fail "blocked removal deleted the branch"
grep -q 'opencode' "$order" && fail "blocked removal archived the session: $(cat "$order")"
[ -e "$repo/.git/$log_name" ] && fail "blocked removal launched a detached worker"
ok "a refused workspace removal leaves checkout, branch and session alone"

new_repo archivefail
if out=$( ( cd "$wt" && run HERDR_WORKSPACE_ID="$ws" OPENCODE_SESSION_ID="$sid" OPENCODE_FAKE_FAIL=1 bash "$script" ) 2>&1 ); then
  :
else
  fail "archive-failure run did not even launch: $out"
fi
log=$repo/.git/$log_name
wait_log "$log" '^error:' || fail "failed archive was not logged: $(cat "$log" 2>/dev/null)"
grep -q "archiving session $sid failed" "$log" || fail "log does not name the failed archive: $(cat "$log")"
grep -q '^removed: ' "$log" || fail "log lost the removal line: $(cat "$log")"
grep -q "^deleted: branch $branch" "$log" || fail "log lost the branch-deletion line: $(cat "$log")"
grep -q '^archived:' "$log" && fail "failed archive was reported as successful"
[ ! -e "$wt" ] || fail "worktree survived the failed archive"
if branch_exists; then fail "branch survived the failed archive"; fi
grep -q '^archive-attempt' "$order" || fail "archive was not attempted"
grep -q '^archived' "$order" && fail "fake archive reported success after failing"
case $out in
  *"archived:"*|*"error:"*) fail "foreground reported a detached outcome: $out" ;;
esac
ok "failed archive is reported in the log after cleanup, history untouched"

new_repo_origin pushed
git -C "$repo" push -q origin "$branch"
if out=$( ( cd "$repo" && run HERDR_WORKSPACE_ID=wSELF bash "$script" --path "$wt" ) 2>&1 ); then
  :
else
  fail "exact pushed branch refused: $out"
fi
case $out in
  *"deleted: branch $branch"*"pushed to origin/$branch"*) : ;;
  *) fail "exact pushed branch was not accepted as pushed: $out" ;;
esac
case $out in
  *"kept:    origin/$branch"*) : ;;
  *) fail "pushed remote was not reported: $out" ;;
esac
[ ! -e "$wt" ] || fail "pushed worktree survived"
if branch_exists; then fail "pushed branch survived"; fi
ok "an exactly pushed branch is accepted from a fresh remote tip"

new_repo_origin pushextra
git -C "$repo" push -q origin "$branch"
printf 'tail\n' >>"$wt/file"
git -C "$wt" commit -qam tail
if out=$( ( cd "$repo" && run HERDR_WORKSPACE_ID=wSELF bash "$script" --path "$wt" ) 2>&1 ); then
  fail "unpushed tail was closed: $out"
else
  rc=$?
fi
[ "$rc" = 1 ] || fail "unpushed tail exited $rc, expected 1"
case $out in
  *"refusing: $branch has commits that exist neither in origin/main nor on origin/$branch"*) : ;;
  *) fail "unpushed tail was not refused by name: $out" ;;
esac
[ -d "$wt" ] || fail "unpushed tail deleted the worktree"
branch_exists || fail "unpushed tail deleted the branch"
[ -s "$order" ] && fail "unpushed tail touched a service: $(cat "$order")"
ok "a pushed branch with an extra local commit is refused"

new_repo_origin stale
tip=$(git -C "$repo" rev-parse "$branch")
git -C "$repo" push -q origin "$branch"
git -C "$repo" push -q origin --delete "$branch"
git -C "$repo" update-ref "refs/remotes/origin/$branch" "$tip"
if out=$( ( cd "$repo" && run HERDR_WORKSPACE_ID=wSELF bash "$script" --path "$wt" ) 2>&1 ); then
  fail "branch deleted on origin was closed from a stale ref: $out"
else
  rc=$?
fi
[ "$rc" = 1 ] || fail "stale remote ref exited $rc, expected 1"
case $out in
  *"refusing: $branch has commits that exist neither"*) : ;;
  *) fail "stale remote ref was not refused: $out" ;;
esac
[ -d "$wt" ] || fail "stale remote ref deleted the worktree"
branch_exists || fail "stale remote ref deleted the branch"
ok "a cached remote ref for a deleted branch is refused"

new_repo_origin sametree
base=$(git -C "$repo" rev-parse refs/remotes/origin/main)
squash=$(git -C "$repo" commit-tree "$branch^{tree}" -p "$base" -m squash)
git -C "$repo" push -q origin "$squash:refs/heads/main"
git -C "$repo" fetch -q origin
local_main=$(git -C "$repo" rev-parse main)
remote_main=$(git -C "$repo" rev-parse refs/remotes/origin/main)
if out=$( ( cd "$repo" && run HERDR_WORKSPACE_ID=wSELF bash "$script" --path "$wt" ) 2>&1 ); then
  :
else
  fail "same-tree merge with stale local main was refused: $out"
fi
case $out in
  *"deleted: branch $branch"*"same tree as origin/main"*) : ;;
  *) fail "same-tree merge was not reported against origin/main: $out" ;;
esac
[ ! -e "$wt" ] || fail "same-tree worktree survived"
if branch_exists; then fail "same-tree branch survived"; fi
[ "$(git -C "$repo" rev-parse main)" = "$local_main" ] || fail "local main was updated"
[ "$(git -C "$repo" rev-parse refs/remotes/origin/main)" = "$remote_main" ] || fail "origin/main was rewritten"
ok "same-tree content is accepted against origin/HEAD with local main stale"

new_repo_reverted netzero
if out=$( ( cd "$repo" && run HERDR_WORKSPACE_ID=wSELF bash "$script" --path "$wt" ) 2>&1 ); then
  fail "net-zero local commits were closed: $out"
else
  rc=$?
fi
[ "$rc" = 1 ] || fail "net-zero branch exited $rc, expected 1"
case $out in
  *"refusing: $branch has commits that exist neither"*) : ;;
  *) fail "net-zero branch was not refused: $out" ;;
esac
[ -d "$wt" ] || fail "net-zero branch deleted the worktree"
branch_exists || fail "net-zero branch deleted the branch"
[ -s "$order" ] && fail "net-zero branch touched a service: $(cat "$order")"
ok "a branch whose net change is empty is not treated as merged"

new_repo sibling
if out=$( ( cd "$wt" && run HERDR_WORKSPACE_ID="$ws" OPENCODE_SESSION_ID="$sid" \
    HERDR_PANE_ID=paneSelf HERDR_FAKE_PANES=paneSelf,paneSib HERDR_FAKE_WORKING=paneSib \
    bash "$script" ) 2>&1 ); then
  fail "self target with a working sibling was closed"
else
  rc=$?
fi
[ "$rc" = 1 ] || fail "working sibling exited $rc, expected 1"
case $out in
  *"refusing: agent in paneSib is working"*) : ;;
  *) fail "working sibling was not refused: $out" ;;
esac
[ -d "$wt" ] || fail "working sibling removed the worktree"
branch_exists || fail "working sibling removed the branch"
[ -s "$order" ] && fail "working sibling touched a service: $(cat "$order")"
[ -e "$repo/.git/$log_name" ] && fail "working sibling launched a detached worker"
ok "only the invoking pane is exempt from the working check"

new_repo badpanes
if out=$( ( cd "$repo" && run HERDR_WORKSPACE_ID=wSELF HERDR_FAKE_PANES=paneX \
    HERDR_FAKE_PANE_BAD=1 bash "$script" --path "$wt" ) 2>&1 ); then
  fail "incompatible pane JSON was accepted"
else
  rc=$?
fi
[ "$rc" = 1 ] || fail "incompatible pane JSON exited $rc, expected 1"
case $out in
  *"unexpected herdr pane list output"*) : ;;
  *) fail "incompatible pane JSON was not refused: $out" ;;
esac
[ -d "$wt" ] || fail "incompatible pane JSON removed the worktree"
branch_exists || fail "incompatible pane JSON removed the branch"
[ -s "$order" ] && fail "incompatible pane JSON touched a service: $(cat "$order")"
ok "incompatible pane enumeration fails closed"

new_repo panefail
if out=$( ( cd "$repo" && run HERDR_WORKSPACE_ID=wSELF HERDR_FAKE_PANE_LIST_FAIL=1 \
    bash "$script" --path "$wt" ) 2>&1 ); then
  fail "pane enumeration failure was accepted"
else
  rc=$?
fi
[ "$rc" = 1 ] || fail "pane enumeration failure exited $rc, expected 1"
case $out in
  *"herdr pane list failed"*) : ;;
  *) fail "pane enumeration failure was not refused: $out" ;;
esac
[ -d "$wt" ] || fail "pane enumeration failure removed the worktree"
branch_exists || fail "pane enumeration failure removed the branch"
ok "pane enumeration failure fails closed"

printf 'all checks passed\n'
