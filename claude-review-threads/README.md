# Claude review with threads

The Claude pull request review, plus a gate. Every finding becomes a review
thread, and a check stays red until each thread is answered and resolved.

It wraps `claude-pull-request-review.yaml` and does not change it. A repository
gets the gate only by calling the workflow below.

## Turn it on

Add `.github/workflows/claude-pr-review.yaml`, replacing the plain review if the
repository already has it:

```yaml
name: Claude PR Review

on:
  pull_request:
    types: [opened, synchronize, reopened, ready_for_review]
  merge_group:

permissions: {}

jobs:
  review:
    uses: senzing-factory/build-resources/.github/workflows/claude-pull-request-review-threads.yaml@v4
    permissions:
      contents: read
      pull-requests: write
    secrets:
      CLAUDE_CODE_OAUTH_TOKEN: ${{ secrets.CLAUDE_CODE_OAUTH_TOKEN }}
```

Once that is merged and has passed on a pull request, make the check
`review / review-threads` required. Turning on "Require conversation resolution
before merging" as well is useful, but not enough alone: auto-merge and the
merge queue can let a pull request through with a thread open.

## Answer a thread

| Reply                                | When                                    |
| ------------------------------------ | --------------------------------------- |
| `FIXED <sha>`                        | A commit fixes it                       |
| `FALSE-POSITIVE: <why>`              | The finding is wrong                    |
| `WONTFIX: <why>, tracked in <issue>` | It is real, and an issue will handle it |

Resolve the thread after replying. To reply, resolve and re-run the check in one
step, from a checkout of the repository under review:

```bash
review_threads.sh list 123
review_threads.sh answer 123 <thread-id> "FIXED 1a2b3c4"
```

GitHub starts nothing when a thread is resolved on the web page, so there you
also press "Re-run" on the `review-threads` job. That does not repeat the review.

A thread a person opened must be resolved too, but needs no set phrase.

## What to expect

- Drafts are not reviewed. Marking one ready starts the review.
- A finding about a file the pull request does not change gets its thread on the
  first file that it does.
- Each push is reviewed in full. A finding at the same line as an open thread, or
  one answered `FALSE-POSITIVE` or `WONTFIX`, gets no second thread. One answered
  `FIXED` does, because it is still being reported. The job log lists every
  finding skipped this way, since a new problem on that same line would be too.
- If the review fails or posts nothing, the check is red. Re-run all jobs.
- Pull requests from forks have no Claude token, so the check is red there.
- A thread opened after the check has passed does not turn it red until the next
  run.
