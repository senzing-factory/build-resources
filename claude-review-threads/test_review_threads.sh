#!/usr/bin/env bash
# cspell:ignore argjson  -- jq names
# Tests for the rules in threads.jq, through review_threads.sh.
#
# fixtures/comments.json holds two real review comments from this repository's
# own pull requests. The contract section goes further: it runs the reviewer's
# real claude/review_output.py and reads back what that printed, so a change to
# the comment format fails here, in the pull request that makes it, and not in
# every repository that gates on the threads.
#
# Usage: ./test_review_threads.sh      # from anywhere; non-zero on failure
# Backticks in the finding texts are literal.
# shellcheck disable=SC2016
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
GATE="$HERE/review_threads.sh"
RENDER="$HERE/../claude/review_output.py"
REAL="$HERE/fixtures/comments.json"
WORK=$(mktemp -d) # a few small files; left for the system to clear
FAILED=0
unset ISSUE_PROJECTS GITHUB_REPOSITORY

check() { # check <label> <expected> <actual>
  if [ "$2" = "$3" ]; then
    echo "  ok    $1"
  else
    echo "  FAIL  $1: expected '$2', got '$3'" >&2
    FAILED=1
  fi
}

HEAD=dac2c2e30c7cef4803f666d83989526cbed4c86d
OTHER=0000000000000000000000000000000000000000

echo "== a real review"
"$GATE" parse "$REAL" "$HEAD" >"$WORK/real.json"
check "is read as reviewed" reviewed "$(jq -r .state "$WORK/real.json")"
check "has its one finding" "BLOCKER .github/workflows/build-failure-slack-notification.yaml 63" \
  "$(jq -r '.findings[] | "\(.severity) \(.path) \(.line)"' "$WORK/real.json")"
check "a commit nobody reviewed is missing, not clean" missing "$("$GATE" parse "$REAL" "$OTHER" | jq -r .state)"

echo "== comments that must not pass as a review"
comment() { # comment <login> <body>    prints a one-comment list
  jq -n --arg login "$1" --arg body "$2" '[{id: 1, html_url: "u", user: {login: $login}, body: $body}]'
}
state() { "$GATE" parse /dev/stdin "$HEAD" | jq -r .state; }
mark() { echo "<!-- claude-review v6 lane=$1 findings=$2 blockers=0 findings_withheld=0 head=$HEAD -->"; }
BOT='github-actions[bot]'
check "someone else's comment" missing "$(comment mallory "$(mark B 0)" | state)"
check "a marker quoted above the last line" missing "$(comment "$BOT" "$(mark B 0)"$'\nmore text' | state)"
check "a run that errored" failed "$(comment "$BOT" "$(mark X 0)" | state)"
check "a cancelled run" failed "$(comment "$BOT" "<!-- claude-review v6 lane=T blockers=0 head=$HEAD -->" | state)"
check "an unknown lane" failed "$(comment "$BOT" "$(mark Q 0)" | state)"
check "a finding count that does not add up" failed "$(comment "$BOT" "$(mark B 2)" | state)"
check "an empty diff" nothing-to-review "$(comment "$BOT" "$(mark E 0)" | state)"
check "a skipped bot" skipped-bot "$(comment "$BOT" "$(mark S 1)" | state)"
check "the newest review of a commit decides" failed "$(
  jq -n --arg a "$(mark B 0)" --arg b "$(mark X 0)" \
    '[{id: 9, body: $b}, {id: 3, body: $a}] | map(. + {html_url: "u", user: {login: "github-actions[bot]"}})' | state
)"

echo "== comments the released v4 reviewer wrote"
# The workflow calls the reviewer at @v4, which can be older than this checkout.
check "every anchor and the overflow are read" "reviewed a b.sh:7|a b.sh:0|:0|a b.sh:9|a b.sh:12|:0" "$(
  "$GATE" parse "$HERE/fixtures/v4-comments.json" "$HEAD" | jq -r '"\(.state) " + ([.findings[] | "\(.path):\(.line)"] | join("|"))'
)"

echo "== contract with the reviewer's own renderer"
# A one-commit repository: the renderer checks each anchor against the tree.
REPO="$WORK/repo"
git init -q "$REPO"
printf 'line\n%.0s' {1..50} >"$REPO/a b.sh"
git -C "$REPO" add -A
git -C "$REPO" -c user.name=t -c user.email=t@example.com -c commit.gpgsign=false commit -qm base
printf 'path\tstatus\tchanges\tpatch\na b.sh\tmodified\t1\t-\n' >"$WORK/manifest.tsv"
: >"$WORK/sections.tsv"
render() { # render <findings json>    prints the comment list the renderer yields
  jq -n --argjson f "$1" '{findings: $f, notes: ["looked at the script"], prerequisites: []}' >"$WORK/review.txt"
  (cd "$REPO" && env -u GITHUB_REPOSITORY python3 "$RENDER" --findings "$WORK/review.txt" \
    --manifest "$WORK/manifest.tsv" --base HEAD --out "$WORK/body.md" --sections "$WORK/sections.tsv" \
    --metrics "$WORK/metrics" --head "$HEAD" --lane B --coverage-read 0 --coverage-total 0 \
    --search-calls 1 --supply-supplied 1 --supply-total 1 --truncated 0 --summary "1 file, +1/-0.") >"$WORK/render.log" 2>&1 ||
    { cat "$WORK/render.log" >&2; exit 1; }
  comment "$BOT" "$(cat "$WORK/body.md")"
}
finding() { # finding <severity> <path> <line> <message>
  jq -n --arg s "$1" --arg p "$2" --argjson l "$3" --arg m "$4" '{severity: $s, path: $p, line: $l, message: $m}'
}
render '[]' | "$GATE" parse /dev/stdin "$HEAD" >"$WORK/clean.json"
check "a clean review has no findings" "reviewed 0" "$(jq -r '"\(.state) \(.findings | length)"' "$WORK/clean.json")"

THREE=$(jq -s . \
  <(finding BLOCKER "a b.sh" 7 'the loop never ends when `n` is 0 — guard it.') \
  <(finding RISK "a b.sh" 0 "the script is not executable; set the bit.") \
  <(finding RISK "" 0 "the release needs a changelog entry; add one."))
render "$THREE" | "$GATE" parse /dev/stdin "$HEAD" >"$WORK/three.json"
check "each kind of anchor survives the round trip" "a b.sh:7|a b.sh:0|:0" \
  "$(jq -r '[.findings[] | "\(.path):\(.line)"] | join("|")' "$WORK/three.json")"
check "so does the text, backticks and dash included" 'the loop never ends when `n` is 0 — guard it.' \
  "$(jq -r '.findings[0].message' "$WORK/three.json")"

SEVEN=$(for n in 1 2 3 4 5 6 7; do finding RISK "a b.sh" "$((n * 3))" "branch $n returns before the file handle is closed; close it."; done | jq -s .)
render "$SEVEN" | "$GATE" parse /dev/stdin "$HEAD" >"$WORK/seven.json"
check "findings that did not fit still get a thread" "6 2 more" \
  "$(jq -r '"\(.findings | length) \(.findings[-1].message[0:6])"' "$WORK/seven.json")"

render '"not a list"' | "$GATE" parse /dev/stdin "$HEAD" >"$WORK/unread.json"
check "output the reviewer could not read is a failure" "failed: the reviewer produced no readable output" \
  "$(jq -r '"\(.state): \(.why)"' "$WORK/unread.json")"

echo "== which findings need a new thread"
# threads <resolved> <line or null> <raised at line> <comment id> <answer or ''> [login]
threads() {
  jq -n --argjson resolved "$1" --argjson line "$2" --arg at "$3" --arg id "$4" --arg answer "$5" --arg login "${6:-github-actions}" '
    [{id: "T1", isResolved: $resolved, path: "p", line: $line, originalLine: 63, subjectType: "LINE",
      comments: {nodes: ([{author: {login: $login}, body:
        "finding\n<!-- claude-review-thread comment=\($id) n=0 line=\($at) severity=BLOCKER path=\(".github/workflows/build-failure-slack-notification.yaml" | @base64) -->"}]
        + if $answer == "" then [] else [{author: {login: "dev"}, body: $answer}] end)}}]'
}
planned() { # planned <threads json>    "open" or the reason not to
  echo "$1" >"$WORK/threads.json"
  "$GATE" plan "$REAL" "$HEAD" "$WORK/threads.json" | jq -r '.[0].skip | if . == "" then "open" else . end'
}
check "no thread yet" open "$(planned '[]')"
check "a re-run does not raise it twice" "already raised by this review" "$(planned "$(threads true 63 63 7708675193 'FIXED abc1234')")"
check "reworded while the first is open" "an open thread is already at this place" "$(planned "$(threads false 63 60 5 '')")"
check "settled as a false positive" "answered at this place earlier" "$(planned "$(threads true 63 60 5 'FALSE-POSITIVE: line 9 guards it')")"
check "settled as tracked elsewhere" "answered at this place earlier" "$(planned "$(threads true 63 60 5 'WONTFIX: later, OPS-12')")"
check "called fixed, but still reported" open "$(planned "$(threads true 63 63 5 'FIXED abc1234')")"
check "resolved with no real answer" open "$(planned "$(threads true 63 63 5 'WONTFIX: later')")"
check "a different line" open "$(planned "$(threads false 70 63 5 '')")"
check "a thread whose code has changed since" open "$(planned "$(threads false null 63 5 '')")"
check "a forged origin does not hide a finding" open "$(planned "$(threads false 63 63 5 '' mallory)")"

echo "== a new finding is never hidden behind an old answer"
# at <path> <line> <severity> <message>   how the plan treats that finding when
# one RISK was already settled at the same path and line
at() {
  local settled where="${1:--}"
  [ "$2" -eq 0 ] || where="$1:$2"
  settled=$(jq -n --arg path "$1" --argjson line "$2" '
    [{id: "T1", isResolved: true, path: "p", line: (if $line > 0 then $line else null end), subjectType: (if $line > 0 then "LINE" else "FILE" end),
      comments: {nodes: [{author: {login: "github-actions"}, body:
        "⚠️ **RISK** the changelog has no entry; add one.\n<!-- claude-review-thread comment=5 n=0 line=\($line) severity=RISK path=\($path | @base64) -->"},
        {author: {login: "dev"}, body: "FALSE-POSITIVE: not needed here"}]}}]')
  echo "$settled" >"$WORK/settled.json"
  comment "$BOT" "- X **$3** \`$where\` — $4"$'\n\n'"$(mark B 1)" |
    "$GATE" plan /dev/stdin "$HEAD" "$WORK/settled.json" | jq -r '.[0].skip | if . == "" then "open" else . end'
}
SAME="the changelog has no entry; add one."
check "repository-wide, same text" "answered at this place earlier" "$(at "" 0 RISK "$SAME")"
check "repository-wide, another point" open "$(at "" 0 RISK "the licence file is gone; restore it.")"
check "whole file, another point" open "$(at a.sh 0 RISK "the script is not executable; set the bit.")"
check "same line, reworded" "answered at this place earlier" "$(at a.sh 7 RISK "add a changelog entry.")"
check "same line, but now a blocker" open "$(at a.sh 7 BLOCKER "this deletes the wrong files.")"
more() { # more <answer>    a full comment, when the last one also overflowed
  jq -n --arg answer "$1" '[{id: "T1", isResolved: true, path: "p", line: null, subjectType: "FILE", comments: {nodes: [
    {author: {login: "github-actions"}, body: "2 more finding(s) did not fit in the review comment. Fix or answer the ones listed, then push or re-run the review to see the rest.\n<!-- claude-review-thread comment=5 n=5 line=0 severity=RISK path= -->"},
    {author: {login: "dev"}, body: $answer}]}}]' >"$WORK/more.json"
  render "$SEVEN" | "$GATE" plan /dev/stdin "$HEAD" "$WORK/more.json" | jq -r '.[-1].skip | if . == "" then "open" else . end'
}
check "findings that did not fit, every time" open "$(more 'FALSE-POSITIVE: none of them matter')"

echo "== what holds the merge"
blocks() { "$GATE" audit /dev/stdin <<<"$1" | cut -d' ' -f1; }
check "an open thread" OPEN "$(blocks "$(threads false 63 63 5 '')")"
check "an answer without resolving" OPEN "$(blocks "$(threads false 63 63 5 'FIXED abc1234')")"
check "a person's open thread" OPEN "$(blocks "$(threads false 63 63 5 '' reviewer)")"
check "a person's resolved thread needs no set phrase" "" "$(blocks "$(threads true 63 63 5 'ok' reviewer)")"
check "resolving without a reply" BAD-ANSWER "$(blocks "$(threads true 63 63 5 '')")"
for good in "FIXED abc1234" "FIXED abc1234: and a test" "FALSE-POSITIVE: guarded at a.sh:9" \
  "WONTFIX: rare, OPS-12" "WONTFIX: https://github.com/o/r/issues/3"; do
  check "accepts '$good'" "" "$(blocks "$(threads true 63 63 5 "$good")")"
done
for bad in "ok" "FIXED" "FIXED later" "FIXED abc1234later" "FALSE-POSITIVE:  " "WONTFIX: rare" "WONTFIX:" "fixed abc1234"; do
  check "refuses '$bad'" BAD-ANSWER "$(blocks "$(threads true 63 63 5 "$bad")")"
done
check "a later 'thanks' does not undo an answer" "" "$(blocks "$(threads true 63 63 5 'FIXED abc1234' |
  jq '.[0].comments.nodes += [{author: {login: "x"}, body: "thanks"}]')")"
check "a project list refuses other keys" BAD-ANSWER "$(ISSUE_PROJECTS="WEB, OPS" blocks "$(threads true 63 63 5 'WONTFIX: see UTF-8')")"
check "a project list accepts its own" "" "$(ISSUE_PROJECTS="WEB, OPS" blocks "$(threads true 63 63 5 'WONTFIX: see OPS-8')")"

exit "$FAILED"
