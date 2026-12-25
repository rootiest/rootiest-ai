#!/usr/bin/env bash
#
# Copyright (c) 2026 Christopher Robert Laprade (Rootiest)
# Licensed under the MIT License.
#

set -euo pipefail

show_help() {
  cat <<'EOF'
NAME
    gitea-ci-watch - Block execution until Gitea Actions/commit checks complete

SYNOPSIS
    gitea-ci-watch [OPTIONS] <owner/repo> <commit-sha> [timeout_seconds]

DESCRIPTION
    Polls Gitea (via 'gt api', the Gitea CLI) and blocks until every check on the commit has
    finished. Designed for automated CI pipelines and agent workflows: run it
    once, in the background, and act on the exit code instead of sleep-polling.

    Two sources are combined. Gitea posts an Actions job's commit status only
    once a runner picks the job up, so queued workflows are invisible to the
    combined status; the Actions runs API lists them from the moment they are
    triggered. The commit is done only when every Actions run for it has
    completed AND the combined status (which also covers external CI) is no
    longer pending. The first failure in either source fails fast.

    The combined status reports the latest state of each check, so earlier
    'pending' entries for re-run jobs do not affect the result. Skipped jobs
    count as passing.

    Only the newest run of each workflow and event is judged. When CI cancels
    a run because a newer one for the same commit replaced it (a concurrency
    group with cancel-in-progress, e.g. a label added right after a PR opens),
    the cancelled run is ignored and the watch follows its replacement. A
    newest run that was cancelled still fails the watch.

    A request that fails for a reason that can pass (the forge is unreachable or
    restarting, a 5xx, a rate limit, an answer that is not the expected JSON) is
    repeated until requests have failed for GITEA_CI_WATCH_RETRY seconds in a row.
    Rejected credentials, a missing repository or commit, and any other request
    error end the watch at once.

ARGUMENTS
    <owner/repo>        Target repository path (e.g. rootiest/ship-it)
    <commit-sha>        Commit SHA to observe
    [timeout_seconds]   Maximum wait duration in seconds (default: 1200)

OPTIONS
    -h, --help          Display this help documentation and exit

ENVIRONMENT VARIABLES
    GITEA_CI_WATCH_GRACE  Seconds to wait for any check to register before
                          concluding the commit has no CI (default: 60).
                          Time in which the API did not answer is not counted.
    GITEA_CI_WATCH_RETRY  Seconds of failing requests in a row to tolerate
                          (default: 60)
    GITEA_CLI_HTTP_TIMEOUT  gt's longest wait for an answer to one request
                          (default here: 20s)

AUTHENTICATION
    Uses gt's login (gt auth login) for the instance gt selects: GITEA_INSTANCE_URL,
    then the clone's remote, then gt's default instance. GITEA_TOKEN works too, with
    GITEA_INSTANCE_URL naming its instance.

RETURNS
    0                   All checks passed (success, warning, or skipped)
    1                   One or more checks failed or were cancelled; failing
                        checks are printed
    2                   Usage or dependency error, or an API error that is final
                        or lasted longer than GITEA_CI_WATCH_RETRY
    3                   No checks registered within the grace period
    124                 Timeout reached with checks still pending

EXAMPLES
    gitea-ci-watch rootiest/rootiest-ai a1b2c3d4e5f6
    gitea-ci-watch rootiest/rootiest-ai "$(git rev-parse HEAD)" 300
EOF
}

# Parse help flag before positional parameters
if [[ "${1:-}" =~ ^(-h|--help)$ ]]; then
  show_help
  exit 0
fi

# Validate positional inputs
if [ "$#" -lt 2 ]; then
  echo "Error: Missing required arguments." >&2
  echo "Run 'gitea-ci-watch --help' for usage." >&2
  exit 2
fi

# Ensure required runtime dependencies exist in PATH
for bin in jq gt; do
  if ! command -v "$bin" >/dev/null 2>&1; then
    echo "Error: Required binary '$bin' is not installed or not in PATH." >&2
    exit 2
  fi
done

REPO="$1"
SHA="$2"
TIMEOUT="${3:-1200}"
GRACE="${GITEA_CI_WATCH_GRACE:-60}"
RETRY="${GITEA_CI_WATCH_RETRY:-60}"
INTERVAL=5
# gt waits 2 minutes for an answer by default: longer than RETRY, so a single request that
# hangs would use up all the time for retries.
export GITEA_CLI_HTTP_TIMEOUT="${GITEA_CLI_HTTP_TIMEOUT:-20s}"

echo "Waiting for CI completion on ${REPO}@${SHA:0:7}..." >&2

# Succeeds when repeating a failed 'gt api' request cannot help: gt's exit code says the
# login is missing or rejected (4) or the usage is wrong (2), or its error names a 4xx
# answer. gt words 403 and 404 its own way, and 429 (a rate limit) without a code. The
# error can follow the answer's body on the same line.
is_final() {
  local rc="$1" error="$2"
  ((rc == 2 || rc == 4)) ||
    grep -qE 'Error: (permission denied|not found|Gitea API returned HTTP 4)' <<<"$error"
}

# Fetch a Gitea API path as JSON into BODY. 'gt api' fails on an HTTP error; the
# caller-supplied jq probe (which must succeed on a valid body) also catches an unexpected
# answer. Returns 1 on an error worth retrying, with the message in LAST_ERROR; exits 2 on
# a final one.
BODY=
LAST_ERROR=
fetch() {
  local path="$1" probe="$2" rc=0
  BODY=$(gt api "$path" </dev/null 2>&1) || rc=$?
  if ((rc == 0)) && jq -e "$probe" <<<"$BODY" >/dev/null 2>&1; then
    return 0
  fi
  LAST_ERROR="Request ${path} failed for ${REPO}@${SHA:0:7}: ${BODY}"
  if ((rc != 0)) && is_final "$rc" "$BODY"; then
    echo "ERROR: ${LAST_ERROR}" >&2
    exit 2
  fi
  return 1
}

FAILING_SINCE= # when the current series of failed requests began; empty when none
SILENT=0       # seconds spent in earlier such series

while ((SECONDS < TIMEOUT)); do
  STARTED=$SECONDS
  if fetch "/repos/${REPO}/commits/${SHA}/status" '.state | strings' && STATUS=$BODY &&
    fetch "/repos/${REPO}/actions/runs?head_sha=${SHA}&limit=50" '.workflow_runs | arrays'; then
    RUNS=$BODY
  else
    if [[ -z "$FAILING_SINCE" ]]; then
      FAILING_SINCE=$STARTED
      echo "WARNING: ${LAST_ERROR}" >&2
      echo "Retrying for up to ${RETRY}s..." >&2
    fi
    if ((SECONDS - FAILING_SINCE >= RETRY)); then
      echo "ERROR: No usable answer for $((SECONDS - FAILING_SINCE))s. ${LAST_ERROR}" >&2
      exit 2
    fi
    sleep "$INTERVAL"
    continue
  fi
  if [[ -n "$FAILING_SINCE" ]]; then
    SILENT=$((SILENT + SECONDS - FAILING_SINCE))
    FAILING_SINCE=
  fi

  # Keep only the newest run of each workflow and event: an older one was
  # replaced (and usually cancelled) by it, so it says nothing about the commit.
  RUNS=$(jq '.workflow_runs |= [group_by(.path, .event)[] | max_by(.id)]' <<<"$RUNS")

  STATE=$(jq -r '.state' <<<"$STATUS")
  COUNT=$(jq -r '.total_count' <<<"$STATUS")
  RUN_COUNT=$(jq -r '.workflow_runs | length' <<<"$RUNS")
  RUNS_PENDING=$(jq -r '[.workflow_runs[] | select(.status != "completed")] | length' <<<"$RUNS")
  RUNS_FAILED=$(jq -r '[.workflow_runs[] | select(.status == "completed"
      and (.conclusion == "failure" or .conclusion == "cancelled"))] | length' <<<"$RUNS")

  if [[ "$STATE" == failure || "$STATE" == error ]] || ((RUNS_FAILED > 0)); then
    echo "ERROR: One or more checks failed for ${SHA:0:7}:" >&2
    jq -r '.statuses[]? | select(.status == "failure" or .status == "error")
      | "  \(.context): \(.description) (\(.target_url))"' <<<"$STATUS" >&2
    jq -r '.workflow_runs[] | select(.status == "completed"
        and (.conclusion == "failure" or .conclusion == "cancelled"))
      | "  \(.path) [\(.event)]: \(.conclusion) (\(.html_url))"' <<<"$RUNS" >&2
    exit 1
  fi

  # Done only when no run is queued/running and every posted status is terminal.
  # Zero statuses with completed runs means every job was skipped (no status posted).
  if ((RUNS_PENDING == 0)) && { [[ "$STATE" == success || "$STATE" == warning ]] ||
    ((COUNT == 0 && RUN_COUNT > 0)); }; then
    echo "SUCCESS: All ${RUN_COUNT} workflow runs and ${COUNT} checks passed for ${SHA:0:7}." >&2
    exit 0
  fi

  # A commit with no workflows reports "pending" with zero checks forever
  if ((COUNT == 0 && RUN_COUNT == 0 && SECONDS - SILENT >= GRACE)); then
    echo "NO CI: No checks registered for ${SHA:0:7} after ${GRACE}s." >&2
    exit 3
  fi

  sleep "$INTERVAL"
done

echo "ERROR: Timeout reached (${TIMEOUT}s) waiting for CI on ${SHA:0:7}." >&2
if [[ -n "$FAILING_SINCE" ]]; then
  echo "The last requests got no usable answer. ${LAST_ERROR}" >&2
fi
exit 124
