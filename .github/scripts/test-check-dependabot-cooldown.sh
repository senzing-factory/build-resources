#!/usr/bin/env bash
# test-check-dependabot-cooldown -- fixtures for check-dependabot-cooldown.
#
# usage: test-check-dependabot-cooldown
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
CHECK="$HERE/check-dependabot-cooldown.sh"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
PASS=0
FAIL=0

write() { mkdir -p "$(dirname "$WORK/$1")"; cat > "$WORK/$1"; }

expect() { # expect <want-rc> <name> <file...>
  local want="$1" name="$2"; shift 2
  local rc=0 out
  out=$(cd "$WORK" && "$CHECK" "$@" 2>&1) || rc=$?
  if [ "$rc" = "$want" ]; then
    PASS=$((PASS + 1)); echo "PASS $name"
  else
    FAIL=$((FAIL + 1)); echo "FAIL $name: wanted rc=$want got rc=$rc"; printf '%s\n' "${out//$'\n'/$'\n'     }" | sed '1s/^/     /'
  fi
}

notcontains() { # notcontains <name> <needle> <file...>
  local name="$1" needle="$2"; shift 2
  local out
  out=$( (cd "$WORK" && "$CHECK" "$@") 2>&1 || true)
  case "$out" in
    *"$needle"*) FAIL=$((FAIL + 1)); echo "FAIL $name: output contains '$needle'" ;;
    *) PASS=$((PASS + 1)); echo "PASS $name" ;;
  esac
}

contains() { # contains <name> <needle> <file...>
  local name="$1" needle="$2"; shift 2
  local out
  out=$( (cd "$WORK" && "$CHECK" "$@") 2>&1 || true)
  case "$out" in
    *"$needle"*) PASS=$((PASS + 1)); echo "PASS $name" ;;
    *) FAIL=$((FAIL + 1)); echo "FAIL $name: output lacks '$needle'"; printf '%s\n' "${out//$'\n'/$'\n'     }" | sed '1s/^/     /' ;;
  esac
}

write bad.yml <<'YML'
version: 2
updates:
  - package-ecosystem: "github-actions"
    directory: "/"
    cooldown:
      default-days: 21
      exclude-patterns:
        - "senzing-factory/*"
YML
expect 1 "wrong key under cooldown fails" bad.yml
contains "names the file" "bad.yml" bad.yml
contains "names the ecosystem" "github-actions" bad.yml
contains "says what to do instead" "the key is \`exclude:\`" bad.yml

write good.yml <<'YML'
version: 2
updates:
  - package-ecosystem: "github-actions"
    directory: "/"
    cooldown:
      default-days: 21
      exclude:
        - "senzing-factory/*"
    groups:
      senzing-factory:
        patterns:
          - "senzing-factory/*"
YML
expect 0 "correct key passes" good.yml

# exclude-patterns is LEGITIMATE under groups and must not be flagged
write groups.yml <<'YML'
version: 2
updates:
  - package-ecosystem: "github-actions"
    directory: "/"
    cooldown:
      default-days: 21
      exclude:
        - "senzing-factory/*"
    groups:
      senzing-factory:
        patterns:
          - "senzing-factory/*"
      github-actions:
        patterns:
          - "*"
        exclude-patterns:
          - "senzing-factory/*"
YML
expect 0 "exclude-patterns under groups is left alone" groups.yml

write nocooldown.yml <<'YML'
version: 2
updates:
  - package-ecosystem: "cargo"
    directory: "/"
    schedule:
      interval: "weekly"
YML
expect 0 "no cooldown at all passes" nocooldown.yml

# only the second entry is wrong: the check must still fail
write mixed.yml <<'YML'
version: 2
updates:
  - package-ecosystem: "github-actions"
    directory: "/"
    cooldown:
      default-days: 21
      exclude:
        - "senzing-factory/*"
  - package-ecosystem: "github-actions"
    directory: "/public"
    cooldown:
      default-days: 21
      exclude-patterns:
        - "senzing-factory/*"
YML
expect 1 "one bad entry among good ones fails" mixed.yml
contains "names the bad entry's directory" "/public" mixed.yml

write dirs.yml <<'YML'
version: 2
updates:
  - package-ecosystem: "github-actions"
    directories: ["/", "/a"]
    cooldown:
      default-days: 21
      exclude-patterns: ["x"]
YML
expect 1 "a directories list is flagged" dirs.yml
contains "a directories list renders readably" "entry for /, /a" dirs.yml
notcontains "no python list repr leaks" "['/'" dirs.yml

write empty.yml <<'YML'
version: 2
updates: []
YML
expect 0 "no updates entries passes" empty.yml

write broken.yml <<'YML'
version: 2
updates:
  - package-ecosystem: "github-actions"
   cooldown:
      exclude-patterns: [a]
YML
expect 1 "invalid YAML fails rather than passing" broken.yml
contains "invalid YAML says so once" "not valid YAML" broken.yml
notcontains "invalid YAML invents no findings" "under \`cooldown\`" broken.yml
notcontains "invalid YAML prints no rename advice" "WHAT TO DO INSTEAD" broken.yml

write notamapping.yml <<'YML'
version: 2
updates:
  - "github-actions"
YML
expect 0 "a non-mapping updates entry is skipped, not a traceback" notamapping.yml

write notadoc.yml <<'YML'
- a
- b
YML
expect 1 "a non-mapping document fails cleanly" notadoc.yml
notcontains "no traceback from a non-mapping document" "Traceback" notadoc.yml
notcontains "non-mapping document prints no rename advice" "WHAT TO DO INSTEAD" notadoc.yml
notcontains "no traceback leaks" "Traceback" notamapping.yml

expect 2 "a missing file is an error, not a pass" missing.yml

# with no argument and no config present, there is nothing to check
( cd "$WORK" && mkdir -p nothing )
rc=0; (cd "$WORK/nothing" && "$CHECK" >/dev/null 2>&1) || rc=$?
if [ "$rc" = 0 ]; then PASS=$((PASS + 1)); echo "PASS no config present is not a failure"
else FAIL=$((FAIL + 1)); echo "FAIL no config present: rc=$rc"; fi

# with no argument and a config present, it finds it
mkdir -p "$WORK/repo/.github"
cp "$WORK/bad.yml" "$WORK/repo/.github/dependabot.yml"
rc=0; (cd "$WORK/repo" && "$CHECK" >/dev/null 2>&1) || rc=$?
if [ "$rc" = 1 ]; then PASS=$((PASS + 1)); echo "PASS defaults to .github/dependabot.yml"
else FAIL=$((FAIL + 1)); echo "FAIL default path: wanted rc=1 got rc=$rc"; fi

echo
echo "test-check-dependabot-cooldown: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
