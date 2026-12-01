#!/usr/bin/env bash
# Fixture tests for check-internal-dispatches.sh.
#
# The exit status is the case that matters: a check that printed the right
# complaint and exited 0 would be invisible in CI, which is the failure mode
# the pins it catches already had.
#
# Usage:  ./test-check-internal-dispatches.sh     # exits non-zero on failure

set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
SCRIPT="$HERE/check-internal-dispatches.sh"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
FAILED=0

check() { # check <label> <expected> <actual>
  if [ "$2" = "$3" ]; then
    echo "  ok    $1"
  else
    echo "  FAIL  $1: expected '$2', got '$3'" >&2
    FAILED=1
  fi
}

wf() { # wf <file> <uses line>
  printf 'jobs:\n  j:\n    uses: %s\n' "$2" > "$WORK/$1"
}

status_of() { "$SCRIPT" "$WORK/$1" >/dev/null 2>&1; printf '%s\n' "$?"; }
# Deliberate: stdout discarded FIRST, so only the complaint is captured.
stderr_of() { { "$SCRIPT" "$WORK/$1" >/dev/null; } 2>&1; }

echo "check-internal-dispatches.sh"

wf float.yaml 'senzing-factory/build-resources/.github/workflows/linter.yaml@v4'
check "the floating major passes" '0' "$(status_of float.yaml)"

wf sha.yaml 'senzing-factory/build-resources/.github/workflows/linter.yaml@0707e20ef8c2a57a5ff0904d8f6ff810b0650682 # 4.10.5'
check "a commit pin fails" '1' "$(status_of sha.yaml)"
check "and the file and ref are named" '1' \
  "$(stderr_of sha.yaml | grep -c 'sha.yaml: dispatches .* at @0707e20e')"
check "and the message says what to do instead" '1' \
  "$(stderr_of sha.yaml | grep -c 'change the pin to @v4')"
check "and names the temporary case rather than forbidding it" '1' \
  "$(stderr_of sha.yaml | grep -c 'unpin before you merge')"

wf tag.yaml 'senzing-factory/build-resources/.github/workflows/linter.yaml@4.10.5'
check "a release pin fails too -- it is still an older copy" \
  '1' "$(status_of tag.yaml)"

# A composite action's path has no `.github/workflows/` segment, so a check
# keyed on that segment would miss every one of them.
wf composite.yaml 'senzing-factory/build-resources/slack-failure-notification@0707e20ef8c2a57a5ff0904d8f6ff810b0650682'
check "a pinned composite action fails" '1' "$(status_of composite.yaml)"

# Third-party actions are hash-pinned on purpose.
wf third-party.yaml 'actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1'
check "a third-party hash pin is left alone" '0' "$(status_of third-party.yaml)"

wf other-org.yaml 'senzing-garage/something/.github/workflows/x.yaml@abc1234'
check "another repository's workflow is not ours to rule on" \
  '0' "$(status_of other-org.yaml)"

# THE BRANCH CI ACTUALLY TAKES. Every fixture above passes an explicit path,
# so the no-argument default glob -- the one the lint workflow uses -- was
# untested, and a glob that matched nothing exited 0.
mkdir -p "$WORK/tree/.github/workflows"
printf 'jobs:\n  j:\n    uses: %s\n' \
  'senzing-factory/build-resources/.github/workflows/linter.yaml@0707e20ef8c2a57a5ff0904d8f6ff810b0650682' \
  > "$WORK/tree/.github/workflows/pinned.yaml"
RC=0; ( cd "$WORK/tree" && "$SCRIPT" >/dev/null 2>&1 ) || RC=$?
check "the no-argument default finds a pin" '1' "$RC"
mkdir -p "$WORK/empty"
RC=0; ( cd "$WORK/empty" && "$SCRIPT" >/dev/null 2>&1 ) || RC=$?
check "and examining nothing is a failure, not a pass" '1' "$RC"

# A step written `- uses:` is this repository's other spelling, and four of
# the pins this lint was written for were composites written the long way.
printf 'jobs:\n  j:\n    steps:\n      - uses: %s\n' \
  'senzing-factory/build-resources/slack-failure-notification@0707e20ef8c2a57a5ff0904d8f6ff810b0650682' \
  > "$WORK/dash.yaml"
check "a pin on a - uses: step is caught" '1' "$(status_of dash.yaml)"

wf prefix.yaml 'senzing-factory/build-resources/.github/workflows/linter.yaml@v4.10.5'
check "a tag that merely starts with the major is not the major" \
  '1' "$(status_of prefix.yaml)"

# YAML lets the value be quoted either way, and a CRLF checkout leaves a \r
# on the ref. A quote the grep did not match let a real pin through; a quote
# left on the ref made a correct @v4 read as a pin. Both were live defects.
printf "jobs:\n  j:\n    uses: '%s'\n" \
  'senzing-factory/build-resources/.github/workflows/linter.yaml@0707e20ef8c2a57a5ff0904d8f6ff810b0650682' \
  > "$WORK/single.yaml"
check "a single-quoted pin cannot evade the check" '1' "$(status_of single.yaml)"

printf 'jobs:\n  j:\n    uses: "%s"\n' \
  'senzing-factory/build-resources/.github/workflows/linter.yaml@v4' \
  > "$WORK/double.yaml"
check "a double-quoted major is not reported as a pin" '0' "$(status_of double.yaml)"

printf 'jobs:\r\n  j:\r\n    uses: %s\r\n' \
  'senzing-factory/build-resources/.github/workflows/linter.yaml@v4' \
  > "$WORK/crlf.yaml"
check "a CRLF line ending does not make the major look pinned" \
  '0' "$(status_of crlf.yaml)"

if [ "$FAILED" -eq 0 ]; then
  echo "internal dispatch lint tests passed"
else
  echo "internal dispatch lint tests FAILED" >&2
fi
exit "$FAILED"
