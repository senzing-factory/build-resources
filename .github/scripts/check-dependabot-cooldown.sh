#!/usr/bin/env bash
# check-dependabot-cooldown -- reject `exclude-patterns` under `cooldown` in
# .github/dependabot.yml, where it is the wrong key and is silently ignored.
#
# Dependabot has two different exclusion keys and they are not interchangeable:
#
#   cooldown.exclude          package patterns that SKIP the cooldown delay
#   groups.<name>.exclude-patterns   packages kept OUT of a group
#
# `exclude-patterns` under `cooldown` is not a slower cooldown. It VOIDS THE
# WHOLE BLOCK: Dependabot applies no cooldown to anything, first-party or
# third-party, and raises no error. A repository with this typo has no
# release-age protection at all, and one that also runs
# `dependabot-approve-and-merge.yaml` auto-merges third-party action bumps on
# their publication day.
#
# Takes file paths, or defaults to .github/dependabot.yml (or .yaml).
#
# usage: check-dependabot-cooldown [FILE...]

# BACKGROUND
#
# Enforces `base.dependabot.no-exclude-patterns-in-cooldown` from the reviewed
# baseline spec; this is its CI half.
#
# Measured in this repository, which carried the wrong key from 2026-02-12 to
# 2026-06-25: `actions/checkout` v7.0.0 and `super-linter` 8.7.0 each got a
# pull request the DAY they were published, against a configured 21 days.
# After the key was corrected the next two bumps took 18 and 20 days.

set -euo pipefail

usage() {
  awk 'NR>1 && /^#/ {sub(/^# ?/, ""); print; next} NR>1 {exit}' "$0"
  exit "${1:-2}"
}

case "${1:-}" in -h|--help) usage 0 ;; esac

FILES=()
[ "$#" -gt 0 ] && FILES=("$@")
if [ "${#FILES[@]}" -eq 0 ]; then
  for f in .github/dependabot.yml .github/dependabot.yaml; do
    [ -f "$f" ] && FILES+=("$f")
  done
fi

if [ "${#FILES[@]}" -eq 0 ]; then
  echo "check-dependabot-cooldown: no dependabot config here; nothing to check."
  exit 0
fi

FAILED=0
FOUND_KEY=0
for f in "${FILES[@]}"; do
  # a path that does not exist is a usage error, not the defect this checks
  [ -f "$f" ] || { echo "[ERROR] $f: no such file" >&2; exit 2; }
  OUT=$(python3 - "$f" <<'PY'
import sys, yaml
path = sys.argv[1]
try:
    doc = yaml.safe_load(open(path)) or {}
except yaml.YAMLError as e:
    # ONE line: the loop that reads this is tab-delimited, and PyYAML's
    # message is multi-line -- every continuation became a phantom finding.
    print("UNPARSEABLE\t{}".format(str(e).splitlines()[0]))
    sys.exit(0)
if not isinstance(doc, dict):
    print("UNPARSEABLE\tthe document is not a mapping")
    sys.exit(0)
for u in doc.get("updates") or []:
    if not isinstance(u, dict):
        continue
    cooldown = u.get("cooldown")
    if isinstance(cooldown, dict) and "exclude-patterns" in cooldown:
        where = u.get("directory") or u.get("directories") or "?"
        if isinstance(where, list):
            where = ", ".join(str(w) for w in where)
        print("BAD\t{}\t{}".format(u.get("package-ecosystem", "?"), where))
PY
)
  [ -n "$OUT" ] || { echo "ok: $f"; continue; }
  FAILED=1
  while IFS=$'\t' read -r kind a b; do
    if [ "$kind" = "UNPARSEABLE" ]; then
      echo "::error file=$f::not valid YAML: $a"
      continue
    fi
    echo "::error file=$f::\`exclude-patterns\` under \`cooldown\` in the $a entry for $b"
    FOUND_KEY=1
  done <<< "$OUT"
done

# the remedy explains the wrong KEY; an unparseable file has no key to rename
if [ "$FOUND_KEY" -ne 0 ]; then
  cat >&2 <<'MSG'

WHAT TO DO INSTEAD. Under `cooldown:` the key is `exclude:`. Rename it:

    cooldown:
      default-days: 21
      exclude:
        - "senzing-factory/*"

`exclude-patterns:` is the GROUPS key and stays where it is if you also group
those packages:

    groups:
      senzing-factory:
        patterns:
          - "senzing-factory/*"

Until it is renamed the cooldown is not merely narrower, it is ABSENT: nothing
waits, including third-party actions. If you did not mean to exempt anything,
delete the `exclude-patterns` lines and keep `default-days`.
MSG
fi

[ "$FAILED" -eq 0 ] || exit 1
