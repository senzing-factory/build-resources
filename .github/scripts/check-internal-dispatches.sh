#!/usr/bin/env bash
# Fail when a workflow here dispatches another workflow or composite action in
# this repository at anything but the floating major tag.
#
# A pin here is invisible: the workflow runs, the check is green, and the
# caller executes an older copy of our own code. The error text says what to
# do instead, including the case where a pin is correct and temporary.
#
# usage: check-internal-dispatches.sh [FILE...]    (default: every workflow)

set -euo pipefail

MAJOR="v4"
SELF="senzing-factory/build-resources"
FAILED=0

FILES=()
[ "$#" -gt 0 ] && FILES=("$@")
[ "${#FILES[@]}" -gt 0 ] || FILES=(.github/workflows/*.yaml .github/workflows/*.yml)

EXAMINED=0

for file in "${FILES[@]}"; do
  [ -f "$file" ] || continue
  EXAMINED=$((EXAMINED + 1))
  while IFS= read -r line; do
    # YAML lets the value be bare, 'single' or "double" quoted, and a CRLF
    # checkout leaves a \r on the end. Strip all four before comparing: a
    # quote left on the ref made @v4 read as a pin, and a quote the grep did
    # not match let a real pin through -- on a check whose whole value is
    # catching what is otherwise invisible.
    ref=${line##*@}
    ref=${ref%% *}
    ref=${ref//[\"\'$'\r']/}
    [ "$ref" = "$MAJOR" ] && continue
    target=${line##*uses:}
    target=${target%%@*}
    target=${target//[\"\'$'\r']/}
    printf '%s: dispatches %s at @%s\n' "$file" "${target# }" "$ref" >&2
    FAILED=1
  done < <(grep -nE "^[[:space:]]*(-[[:space:]]+)?uses:[[:space:]]*[\"']?$SELF/" "$file" | sed 's/^[0-9]*://')
done

if [ "$EXAMINED" -eq 0 ]; then
  echo "check-internal-dispatches: no workflow files examined -- wrong directory?" >&2
  exit 1
fi

if [ "$FAILED" -ne 0 ]; then
  cat >&2 <<EOF

Our own reusables are consumed at the floating major tag, so a fix reaches
every consumer without a pull request to each of them. A pinned dispatch
inside this repository silently runs an older copy of our own code.

What to do instead:

  - change the pin to @$MAJOR and let the tag carry it

  - if you pinned it to TEST an unreleased change, that is correct and
    temporary: keep it on the branch, read the artefact it produces, and
    unpin before you merge. This check stays red meanwhile; that is expected

  - if the floating tag genuinely cannot carry it -- a breaking change that
    is not yet in a major -- the pin belongs in a new major, not here

EOF
fi
exit "$FAILED"
