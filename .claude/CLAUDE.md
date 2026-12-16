# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Repository Purpose

This is a **shared build resources repository** for the Senzing organization. It provides:

- Reusable GitHub Actions workflow templates (`.github/workflows/`)
- Claude Code prompts for PR reviews and changelog updates (`claude/`)
- AWS ECR deployment scripts (`aws/`)
- Linter configurations (`.github/linters/`)

This repository is consumed by other Senzing repositories via GitHub Actions workflow references (e.g., `uses: senzing-factory/build-resources/.github/workflows/linter.yaml@v3`).

## Linting

The repository uses [super-linter](https://github.com/super-linter/super-linter) for all linting via the reusable workflow at `.github/workflows/linter.yaml`. Linting runs automatically on push to non-main branches and on PRs to main.

To lint locally, use the super-linter Docker container:

```bash
docker run --rm \
  -e DEFAULT_BRANCH=main \
  -e VALIDATE_ALL_CODEBASE=true \
  -v "$(pwd)":/tmp/lint \
  ghcr.io/super-linter/super-linter:latest
```

## Key Workflows

- **`linter.yaml`**: Reusable workflow wrapping super-linter v8.7.0
- **`claude-pull-request-review.yaml`**: Automated Claude Code PR reviews using the prompt at `claude/pr-prompt-v2.md` and the helper programs in `claude/`. The fixture suites that cover them are listed in `lint-repo.yaml`; no count is restated here, because a restated count goes stale the next time a suite is added:
  - `filter_diff.py` assembles the review set. Every fact in the manifest comes from Git plumbing over the merge base to the PR head; `pulls/{n}/files` is used only as a second witness to the file list, and a disagreement aborts the run. Binary-ness is read from the blob with `git cat-file`, never from `.gitattributes`, which the PR under review owns
  - `pr_discussion.py` renders the PR's description and comment thread as untrusted context: a run-random fence, a `|` prefix, pipe then space, on every author line, covert channels removed and the removals declared
  - `patch_block.py` renders every changed file's patch INTO the prompt,
    behind the same run-random fence and `|` prefix, pipe then space, as the
    discussion, but with nothing sanitised -- stripping a character from a
    patch would alter the code under review, and the preamble says so. Over
    `max_prompt_bytes` whole patches are dropped largest-first, and every
    dropped row, plus any whose patch file would not open, is named in the
    prompt and on the pull request rather than silently withheld. It also
    writes the ledger of what reached the prompt, which `verify` checks
    against the file the CLI was actually handed
  - `review_coverage.py` reports supply and fetch as two numbers that are
    never added up: which manifest rows had their patch SUPPLIED into the
    prompt, read off `patch_block.py`'s ledger and needing no transcript,
    and which of the rows left to FETCH the reviewer actually opened, from
    the run's own `stream-json` transcript rather than from anything the
    model says about itself. Supply is bookkeeping about our own work and
    the model cannot game it; a read count is evidence about the model and
    it can. A third number, `searches=`, counts the `Grep` calls the same
    transcript records -- neither `Glob` nor `review-git`, because the
    prompt forbids the first's tree-wide form and mandates the second, so
    either would clear the gate without a search. It is what separates
    `read=0/0 searches=0`, a reviewer that made no tool call at all, from
    `read=0/0 searches=4`, one that searched the tree and had nothing left
    to fetch -- states that rendered identically
  - `review_output.py` turns the model's schema-validated findings into the
    comment body, rejecting filler -- padding whose citation does not resolve
    at the base ref, blindness dressed as a finding, a finding whose own text
    says there is nothing to flag, two pieces of prose disagreeing with each
    other where nothing can act on the difference, an anchor that does not
    resolve -- and counting each rejection. The body carries the reviewed
    commit and the review's UTC time under its headline, from the same value
    as the state marker's `head=`, because a comment's own timestamp says
    when it was posted and never which commit it read.
    Duplicate findings are DROPPED, never merged --
    same path, same line, same message once case and punctuation are set
    aside, highest severity surviving; `collapse()` records what merging cost
    and why it is gone. `--restored` names the paths the workflow reverted to
    the merge base, whose line numbers cannot be checked against the checkout
    and so are disclosed rather than downgraded
  - `review_text.py` recovers the review from that transcript: the `structured_output` of the last `result` event, which the CLI has already validated against `claude/review-schema.json`. There is no text fallback -- under the schema the findings exist only as the tool call's argument
  - `review-git` is the reviewer's only route to Git history: `log`, `show` and `diff`, with the options that write a file or run a program named by the repository's own config refused and every path argument held inside the checkout. A wrapper rather than a `Bash(git log:*)` prefix, which bounds the start of the command string and nothing after it
  - `notes`, in that same validated object, is what the reviewer checked and
    found sound. ~~A `review-note` wrapper carried it to a file.~~ CORRECTED:
    it is a REQUIRED property of the structured output, so a review with no
    evidence is a response the CLI hands back rather than a weak one the
    comment explains. It reaches the job log on every run, and on a clean
    verdict it is published in the comment as the evidence behind the tick --
    a clean verdict with nothing behind it cannot be told from a review that
    never ran
  - `prerequisites`, a third required array in that object, is what the
    change depends on and the review cannot check -- an organization secret
    a new job reads. It renders on EVERY verdict, not on the clean one
    alone, and an empty array renders NOTHING: a sentence invented out of
    the model's silence would be an assertion the program is not entitled
    to make, so `REVIEW_PREREQUISITES` is how none is told from a dropped
    field. A `limits` array was BUILT AND WITHDRAWN BEFORE RELEASE, for
    what the reviewer read and could not settle: across six measured
    reviews prerequisites appeared in four and a limit in one, and that one
    restated coverage `review_coverage.py` measures better
  - `review_io.py` holds the file conventions the others share
- The review **posts a new comment on every run and leaves every earlier one
  standing**, so each review sits at its own time and thread position and
  remains the permanent record of the commit it reviewed, which its body
  names in the anchor line. The MOST RECENT previous review is still located
  -- by the token's runtime-resolved identity (GraphQL `viewer.databaseId`,
  since `GET /user` 403s for an installation token) plus the marker in the
  body -- but only so `previous_stats()` can compare this run against it; it
  is never written to. ~~An earlier version of this line said only "the
  previous review", and the lookup it described took the LOWEST comment
  ID~~: correct while one comment was edited in place, and under append-only
  it pinned every run on a pull request to the first review ever posted
  there. Newest ID now, and only a comment whose marker carries a review
  lane (`lane=[ABC]`) -- a skip, error or cancellation notice is not a
  baseline, because lane=T carries no `findings=` at all and lane=E carries
  `findings=0`, which deaden the comparison in opposite directions.
  ~~Superseded: the review used to be ONE comment edited
  in place with `PATCH`~~, which kept GitHub's `userContentEdits` revision
  history but made every review render at the original comment's creation
  time and position, so a review written minutes ago displayed as weeks old
  above every later comment. ~~A delete-and-repost design was then tried~~
  and rejected in turn, because it fixed the timestamp by destroying the
  record of earlier reviews. The cost of appending is one comment per push
  on a long-running pull request
- **`lint-repo.yaml`**: This repo's own linting configuration

## Claude Code Commands

The `/senzing` slash command (defined in `.claude/commands/senzing.md`) provides two subcommands:

- `changelog-update`: Updates CHANGELOG.md following keepachangelog.com and semver.org standards
- `code-review`: Performs code review against the Senzing checklist

The prompts for these commands live in `senzing-factory/claude` at tag `v1`,
which is what `.claude/commands/senzing.md` fetches. They are NOT in this
repository's `claude/` directory -- that holds the automated PR-review prompts
(`claude/pr-prompt.md`, still read by the released `v4` workflow, and
`claude/pr-prompt-v2.md`, read by the current one) and their helper, which are
a different thing.

## Code Review Standards

When reviewing code in Senzing repositories, evaluate against:

- Code style guide at `https://raw.githubusercontent.com/senzing-garage/knowledge-base/refs/heads/main/WHATIS/code-style.md`
- Markdown should follow CommonMark specification and be formatted with prettier
- Flag any `.lic` files or strings starting with `AQAAAD` as critical security issues
- CHANGELOG.md: demand one only where the repository's own history shows that
  comparable changes updated it. Measured 2026-10-06 across 4,932 fleet reviews,
  the blanket rule produced a CHANGELOG complaint in 62.3% of reviews and a
  BLOCKING demand in 38.4% -- including in 17 repositories that have no
  CHANGELOG file at all, where 36.8% of reviews carried a false blocker. This
  repository's own CHANGELOG.md is still the unedited template, so the rule
  contradicted itself here too. `claude/pr-prompt-v2.md` encodes the
  history-based test; this line used to contradict it.

## AWS Scripts

`aws/docker-build.sh` builds and pushes multi-platform Docker images to ECR (and optionally DockerHub). Requires:

- `PLATFORMS` environment variable for target architectures
- `PUSH_TO_DOCKERHUB=true` to also push to DockerHub
