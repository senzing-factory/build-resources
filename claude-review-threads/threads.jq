# cspell:ignore gsub tostring startswith  -- jq names
# The decisions behind review_threads.sh. Pure functions over JSON, so the
# fixture suite can run every one of them without a network.

def first_line: split("\n")[0];

# ---- reading the reviewer's comment ---------------------------------------

# The state marker is the comment's LAST non-empty line. Read nowhere else:
# a finding's text can quote a marker, and only the program that writes the
# comment controls its last line.
def marker:
  (.body // "" | gsub("\r"; "") | split("\n") | map(select(test("\\S"))) | last // "")
  | capture("^<!-- claude-review v[0-9]+ (?<fields>.*) -->$")?
  | [.fields | split(" ")[] | capture("^(?<key>[a-z_]+)=(?<value>.*)$")]
  | from_entries;

# `path:line`, `path`, or `-` for a repository-wide finding.
def location:
  if . == "-" then {path: "", line: 0}
  else (capture("^(?<path>.+):(?<line>[1-9][0-9]*)$") // {path: ., line: "0"})
    | .line |= tonumber
  end;

def finding_line:
  capture("^- \\S+ \\*\\*(?<severity>BLOCKER|RISK)\\*\\* `(?<at>[^`]+)` — (?<message>.*)$")?;

# Findings are one contiguous block of bullets. Stopping at the first line
# that is not one keeps a look-alike in a later section from being counted.
def findings:
  (.body | gsub("\r"; "") | split("\n")) as $lines
  | ([range(0; $lines | length) | select($lines[.] | [finding_line] | length > 0)] | first) as $start
  | if $start == null then []
    else
      reduce $lines[$start:][] as $line ({done: false, out: []};
        if .done then .
        else ([$line | finding_line] | first) as $f
          | if $f == null then .done = true else .out += [$f] end
        end)
      | .out
    end
  | map(. + (.at | location) | del(.at));

# Findings the reviewer made but had no room to print. The headline is the
# only place that separates these from filler it rejected on purpose.
def withheld_for_space:
  ([.body | split("\n")[] | capture("^\\*\\*[0-9]+ findings?.*[^0-9](?<n>[0-9]+) withheld for space\\.")?.n] | first // "0")
  | tonumber;

# parse: every issue comment -> what the newest review of $head says.
#   state: reviewed | nothing-to-review | skipped-bot | failed | missing
def parse($head):
  [ .[] | select(.user.login == "github-actions[bot]")
    | . as $c | (marker // empty) as $m
    | select($m.head == $head) | {comment: $c, marker: $m} ]
  | sort_by(.comment.id) | last
  | if . == null then {state: "missing", id: 0, findings: [], why: "no review of this commit was posted"}
    else
      .marker as $m | .comment as $c
      | ($c | findings) as $found
      | {id: $c.id, url: $c.html_url, findings: []}
      + if $m.lane == "E" then {state: "nothing-to-review"}
        elif $m.lane == "S" then {state: "skipped-bot"}
        elif ($m.lane == "B" or $m.lane == "C") | not then
          {state: "failed", why: "the reviewer reported that it could not run or did not finish"}
        elif $c.body | contains("**The reviewer produced no structured output.**") then
          {state: "failed", why: "the reviewer produced no readable output"}
        elif ($found | length | tostring) != ($m.findings // "") then
          {state: "failed", why: "read \($found | length) finding(s) from a comment that declares \($m.findings // "none")"}
        else
          ($c | withheld_for_space) as $more
          | {state: "reviewed", findings: (
              $found
              + if $more > 0 then [{severity: "RISK", path: "", line: 0, overflow: true,
                  message: "\($more) more finding(s) did not fit in the review comment. Fix or answer the ones listed, then push or re-run the review to see the rest."}]
                else [] end
              | to_entries | map(.value + {n: .key}))}
        end
    end;

# ---- threads ---------------------------------------------------------------

# Threads this gate opened carry their origin in a hidden last line. Trusted
# only in a comment the Actions bot wrote.
def origin:
  .comments.nodes[0] as $c
  | if $c.author.login == "github-actions"
    then ($c.body // "" | split("\n") | last
      | capture("^<!-- claude-review-thread comment=(?<comment>[0-9]+) n=(?<n>[0-9]+) line=(?<line>[0-9]+) severity=(?<severity>BLOCKER|RISK) path=(?<path>[A-Za-z0-9+/=]*) -->$")?
      | {comment: (.comment | tonumber), n: (.n | tonumber), line: (.line | tonumber), severity, path: (.path | @base64d)})
    else empty end;

def is_answer: test("^\\s*(FIXED|FALSE-POSITIVE|WONTFIX)\\b");

# The last reply shaped like an answer; a later "thanks" does not undo it.
def answer:
  .comments.nodes[1:] | map(.body // "" | select(is_answer)) | last // "";

# Why an answer is not acceptable, or "". $projects is a list of Jira project
# keys; empty accepts any key-shaped word.
def answer_problem($projects):
  sub("^\\s+"; "") as $text
  | (if ($projects | length) > 0 then "(" + ($projects | join("|")) + ")" else "[A-Z][A-Z0-9]+" end) as $project
  | if $text | test("^FIXED [0-9a-f]{7,40}($|[\\s:,])") then ""
    elif $text | startswith("FIXED") then "FIXED needs the commit that fixed it: 'FIXED <sha>'"
    elif $text | test("^FALSE-POSITIVE:\\s*\\S") then ""
    elif $text | startswith("FALSE-POSITIVE") then "FALSE-POSITIVE needs a reason: 'FALSE-POSITIVE: <why>'"
    elif $text | test("^WONTFIX:\\s*\\S") then
      if $text | test("\\b" + $project + "-[1-9][0-9]*\\b|https://github\\.com/[^/\\s]+/[^/\\s]+/issues/[1-9]") then ""
      else "WONTFIX leaves the finding unfixed, so it must name the issue that tracks it (a Jira key or a GitHub issue link)" end
    elif $text | startswith("WONTFIX") then "WONTFIX needs a reason: 'WONTFIX: <why>, tracked in <issue>'"
    else "the reply must start with 'FIXED <sha>', 'FALSE-POSITIVE: <why>' or 'WONTFIX: <why>, tracked in <issue>'"
    end;

# The same point as an earlier thread. At a line, the place decides, because the
# reviewer rewords a point on every push. Everything about a whole file or the
# whole repository shares one "place", so there the text has to match as well.
# A blocker is never taken for an earlier risk, and "N more did not fit" stands
# for different findings each time. GitHub moves `line` as the file changes; a
# thread with no line on the diff is compared by where it was raised.
def same_point($f; $o):
  $o.path == $f.path
  and ($f.overflow | not)
  and ($f.severity == "RISK" or $o.severity == "BLOCKER")
  and (if $f.line == 0
    then $o.line == 0 and (.comments.nodes[0].body | contains($f.message))
    else (if .subjectType == "FILE" then $o.line else .line end) == $f.line end);

# plan: which findings need a new thread.
#   - this very finding already has one (a re-run): never again
#   - an open thread, or one answered FALSE-POSITIVE / WONTFIX, makes the
#     same point: somebody is on it or has settled it
#   - a FIXED thread does not count: it is still being reported
def plan($threads; $projects):
  .id as $id
  | .findings | map(. as $f
    | first(
        $threads[] | . as $t | origin as $o
        | if $o.comment == $id and $o.n == $f.n then "already raised by this review"
          elif same_point($f; $o) | not then empty
          elif $t.isResolved | not then "an open thread is already at this place"
          elif ($t | answer | test("^\\s*(FALSE-POSITIVE|WONTFIX)") and answer_problem($projects) == "") then "answered at this place earlier"
          else empty end
      ) // "" | {finding: $f, skip: .});

def describe: "\(.path):\(.line // .originalLine // 0) \(.comments.nodes[0].body // "" | first_line)";

# audit: one line per thing that blocks the merge.
def audit($projects):
  .[] | . as $t
  | if .isResolved | not then "OPEN \(.id) \(describe)"
    else ([origin] | first // empty)
      | ($t | answer | answer_problem($projects)) as $why
      | select($why != "") | "BAD-ANSWER \($t.id) \($t | describe): \($why)"
    end;
