#!/usr/bin/env bash
# cspell:ignore gsub slurpfile argjson endswith  -- jq names
# Turn the Claude review's findings into review threads, and hold the merge
# until every thread is answered.
#
#   review_threads.sh open   <pr> <head-sha>     open a thread per finding
#   review_threads.sh check  <pr>                fail while anything is unanswered
#   review_threads.sh list   <pr>                print what blocks the merge
#   review_threads.sh answer <pr> <thread> <text> reply, resolve, re-run the gate
#
# Two more read files instead of GitHub, for the fixture suite:
#   review_threads.sh parse <comments.json> <head-sha>
#   review_threads.sh plan  <comments.json> <head-sha> <threads.json>
#   review_threads.sh audit <threads.json>
#
# Needs `gh` (signed in) and `jq`. Runs on Linux and on a Mac's own bash.
#   GITHUB_REPOSITORY  owner/name; the current checkout's repository if unset
#   ISSUE_PROJECTS     Jira project keys a WONTFIX may cite, comma separated;
#                      any key if empty
#
# WHY A CHECK AND NOT ONLY GITHUB'S OWN RULE. "Require conversation resolution"
# holds the merge button. Auto-merge and the merge queue have let a pull
# request through with a thread open, so the required check looks as well.

# The GraphQL documents below are literal: $owner and friends are GraphQL's.
# shellcheck disable=SC2016
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
GATE_JOB="review-threads"

die() {
  echo "::error::$*" >&2
  exit 1
}

usage() {
  sed -n '6,9p' "$0" | sed 's/^# *//' >&2
  exit 2
}

rules() { # rules <jq args...>    threads.jq is prepended to the program
  local program=$1
  shift
  jq -r "$(cat "$HERE/threads.jq") $program" "$@"
}

projects() { # the ISSUE_PROJECTS list as a JSON array, refusing regex syntax
  case "${ISSUE_PROJECTS:-}" in
    *[!A-Z0-9,\ ]*) die "ISSUE_PROJECTS must be Jira project keys separated by commas" ;;
  esac
  jq -cn --arg p "${ISSUE_PROJECTS:-}" '$p | split(",") | map(gsub(" "; "")) | map(select(. != ""))'
}

number() {
  case "$1" in
    '' | *[!0-9]*) usage ;;
  esac
}

repository() {
  REPO=${GITHUB_REPOSITORY:-$(gh repo view --json nameWithOwner --jq .nameWithOwner)}
}

parse() { # parse <comments.json> <head>
  rules 'parse($head)' --arg head "$2" "$1"
}

plan() { # plan <review.json> <threads.json>
  rules 'plan($threads[0]; $projects)' --slurpfile threads "$2" --argjson projects "$(projects)" "$1"
}

audit() { # audit <threads.json>
  rules 'audit($projects)' --argjson projects "$(projects)" "$1"
}

fetch_comments() { # fetch_comments <pr>
  gh api "repos/$REPO/issues/$1/comments?per_page=100" --paginate --slurp | jq 'add // []'
}

fetch_threads() { # fetch_threads <pr>
  # 100 replies per thread is GitHub's page limit. A longer thread would hide
  # its newest answer, which reads as unanswered: the safe direction.
  gh api graphql --paginate --slurp \
    -F owner="${REPO%%/*}" -F name="${REPO#*/}" -F pr="$1" \
    -f query='query($owner: String!, $name: String!, $pr: Int!, $endCursor: String) {
      repository(owner: $owner, name: $name) { pullRequest(number: $pr) {
        reviewThreads(first: 100, after: $endCursor) {
          pageInfo { hasNextPage endCursor }
          nodes { id isResolved path line originalLine subjectType
            comments(first: 100) { nodes { author { login } body } } } } } } }' |
    jq '[.[].data.repository.pullRequest.reviewThreads.nodes[]]'
}

# post_thread <pr> <json fields>. 0 posted, 1 GitHub cannot attach a thread
# there (HTTP 422), 2 anything else.
post_thread() {
  local err
  if err=$(jq -c . <<<"$2" | gh api --method POST "repos/$REPO/pulls/$1/comments" --input - 2>&1 >/dev/null); then
    return 0
  fi
  case "$err" in
    *"HTTP 422"*) return 1 ;;
  esac
  echo "$err" >&2
  return 2
}

# try_thread: post_thread, with one more go at a transient failure.
try_thread() {
  local rc=0
  post_thread "$@" || rc=$?
  if [ "$rc" -eq 2 ]; then
    sleep 5
    rc=0
    post_thread "$@" || rc=$?
  fi
  return "$rc"
}

# open_thread <pr> <head> <comment id> <comment url> <finding json>
# The finding's line, else its file, else the first file the pull request
# changes: a finding about an untouched file still needs somewhere to be answered.
open_thread() {
  local pr=$1 head=$2 finding=$5 body fields rc first
  body=$(jq -r --arg id "$3" --arg url "$4" '
    (if .path == "" then "" elif .line > 0 then "`\(.path):\(.line)`: " else "`\(.path)`: " end) as $where
    | (if .severity == "BLOCKER" then "❌ **BLOCKER**" else "⚠️ **RISK**" end)
    + " " + $where + .message
    + "\n\nReply with one of these, then resolve the thread. It holds the merge until then.\n"
    + "- `FIXED <sha>`\n- `FALSE-POSITIVE: <why>`\n- `WONTFIX: <why>, tracked in <issue>`\n\n"
    + "[The review this came from](\($url))\n\n"
    + "<!-- claude-review-thread comment=\($id) n=\(.n) line=\(.line) severity=\(.severity) path=\(.path | @base64) -->"
  ' <<<"$finding")
  fields=$(jq -c --arg body "$body" --arg head "$head" \
    '{body: $body, commit_id: $head, path, line, side: "RIGHT"}' <<<"$finding")

  if [ "$(jq -r '.path != "" and .line > 0' <<<"$finding")" = true ]; then
    rc=0
    try_thread "$pr" "$fields" || rc=$?
    [ "$rc" -eq 1 ] || return "$rc"
  fi
  fields=$(jq -c 'del(.line, .side) + {subject_type: "file"}' <<<"$fields")
  if [ "$(jq -r '.path != ""' <<<"$finding")" = true ]; then
    rc=0
    try_thread "$pr" "$fields" || rc=$?
    [ "$rc" -eq 1 ] || return "$rc"
  fi
  first=$(gh api "repos/$REPO/pulls/$pr/files?per_page=1" --jq '.[0].filename // ""')
  [ -n "$first" ] || return 1
  try_thread "$pr" "$(jq -c --arg path "$first" '.path = $path' <<<"$fields")"
}

open_all() { # open_all <pr> <head>
  local pr=$1 head=$2 work state row skip where failed=0
  work=$(mktemp -d) # a few small files; left for the system to clear
  fetch_comments "$pr" >"$work/comments.json"
  parse "$work/comments.json" "$head" >"$work/review.json"
  state=$(jq -r .state "$work/review.json")
  case "$state" in
    reviewed) ;;
    nothing-to-review | skipped-bot)
      echo "review of $head: $state; no findings to open"
      return 0
      ;;
    *) die "no usable review of $head: $(jq -r .why "$work/review.json"). Re-run all jobs of this workflow to review it again." ;;
  esac

  fetch_threads "$pr" >"$work/threads.json"
  plan "$work/review.json" "$work/threads.json" | jq -c '.[]' >"$work/plan.jsonl"
  while IFS= read -r row; do
    skip=$(jq -r .skip <<<"$row")
    where=$(jq -r '.finding | "\(.severity) \(.path):\(.line)"' <<<"$row")
    if [ -n "$skip" ]; then
      echo "::notice::no new thread for $where: $skip"
    elif open_thread "$pr" "$head" "$(jq -r .id "$work/review.json")" \
      "$(jq -r .url "$work/review.json")" "$(jq -c .finding <<<"$row")"; then
      echo "opened a thread for $where"
    else
      echo "::error::could not open a thread for $where" >&2
      failed=1
    fi
  done <"$work/plan.jsonl"
  [ "$failed" -eq 0 ] || die "a finding has no thread, so nobody could answer it. Re-run this job."
}

blocking() { # blocking <pr>
  local threads
  threads=$(fetch_threads "$1") || die "could not read the review threads"
  audit /dev/stdin <<<"$threads"
}

check() { # check <pr>
  local left
  left=$(blocking "$1")
  if [ -n "$left" ]; then
    echo "$left"
    die "$(wc -l <<<"$left" | tr -d ' ') review thread(s) still need an answer. Answer and resolve them, then re-run this job."
  fi
  echo "every review thread is answered"
}

# The gate went red because of the threads, and GitHub starts nothing when one
# is resolved. Re-run that one job; the review itself is not repeated.
rerun_gate() { # rerun_gate <pr>
  local head job
  head=$(gh api "repos/$REPO/pulls/$1" --jq .head.sha)
  job=$(gh api "repos/$REPO/commits/$head/check-runs?per_page=100" --paginate --slurp |
    jq -r --arg name "$GATE_JOB" '[.[].check_runs[]
      | select(.app.slug == "github-actions" and (.name == $name or (.name | endswith(" / " + $name))))]
      | sort_by(.id) | last | select(.conclusion == "failure") | .id')
  if [ -z "$job" ]; then
    echo "no failed $GATE_JOB check to re-run"
  elif gh api --method POST "repos/$REPO/actions/jobs/$job/rerun" >/dev/null; then
    echo "re-running the $GATE_JOB check"
  else
    echo "could not re-run the $GATE_JOB check; press 'Re-run' on it" >&2
  fi
}

answer() { # answer <pr> <thread> <text>
  local why owner
  why=$(jq -Rs . <<<"$3" | rules 'answer_problem($projects)' --argjson projects "$(projects)")
  [ -z "$why" ] || die "$why"
  owner=$(gh api graphql -f thread="$2" -f query='query($thread: ID!) { node(id: $thread) {
      ... on PullRequestReviewThread { pullRequest { number repository { nameWithOwner } } } } }' \
    --jq '.data.node.pullRequest | "\(.repository.nameWithOwner)#\(.number)"')
  [ "$owner" = "$REPO#$1" ] || die "that thread is on $owner, not $REPO#$1"
  gh api graphql -f thread="$2" -f body="$3" -f query='mutation($thread: ID!, $body: String!) {
    addPullRequestReviewThreadReply(input: {pullRequestReviewThreadId: $thread, body: $body}) { comment { id } } }' >/dev/null
  gh api graphql -f thread="$2" -f query='mutation($thread: ID!) {
    resolveReviewThread(input: {threadId: $thread}) { thread { isResolved } } }' >/dev/null ||
    die "the reply is posted but the thread is not resolved; resolve it on the pull request"
  echo "answered and resolved"
  [ -n "$(blocking "$1")" ] || rerun_gate "$1"
}

command=${1:-}
[ "$#" -gt 0 ] && shift
case "$command:$#" in
  parse:2) parse "$1" "$2" ;;
  plan:3) parse "$1" "$2" | plan /dev/stdin "$3" ;;
  audit:1) audit "$1" ;;
  open:2 | check:1 | list:1 | answer:3)
    number "$1"
    repository
    case "$command" in
      open) open_all "$@" ;;
      list) blocking "$@" ;;
      *) "$command" "$@" ;;
    esac
    ;;
  *) usage ;;
esac
