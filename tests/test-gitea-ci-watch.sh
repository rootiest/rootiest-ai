#!/usr/bin/env bash
#
# Copyright (c) 2026 Christopher Robert Laprade (Rootiest)
# Licensed under the MIT License.
#
# Checks for verify-it's gitea-ci-watch.sh, against a stub gt that plays back answers.

# shellcheck source=tests/lib.sh
. "$(dirname "$0")/lib.sh"
WATCH=$REPO_ROOT/plugins/ship-it/skills/verify-it/scripts/gitea-ci-watch.sh

# Answers come from $STUB/<status|runs>/<call number>; the highest-numbered file repeats.
# Line 1 is gt's exit code, the rest is what it prints (to stderr when it fails).
stub gt <<'EOF'
#!/usr/bin/env bash
case $2 in
  */status) kind=status ;;
  */actions/runs*) kind=runs ;;
  *) echo "Error: unexpected path $2" >&2; exit 1 ;;
esac
echo "$2" >>"$STUB/calls"
echo "${GITEA_CLI_HTTP_TIMEOUT:-}" >"$STUB/http-timeout"
n=$(($(cat "$STUB/$kind/n") + 1))
echo "$n" >"$STUB/$kind/n"
while [ ! -e "$STUB/$kind/$n" ]; do n=$((n - 1)); done
rc=$(head -n1 "$STUB/$kind/$n")
if [ "$rc" = 0 ]; then tail -n +2 "$STUB/$kind/$n"; else tail -n +2 "$STUB/$kind/$n" >&2; fi
exit "$rc"
EOF
real_sleep=$(command -v sleep)
stub sleep <<EOF
#!/bin/sh
exec $real_sleep 0.1
EOF

# answer <status|runs> <call number> <gt exit code> <output>
answer() { printf '%s\n%s\n' "$3" "$4" >"$T/$1/$2"; }

# Start a case with these answers to the first status and runs request.
start() {
  begin "$1"
  rm -rf "$T/status" "$T/runs" "$T/calls"
  mkdir "$T/status" "$T/runs"
  echo 0 >"$T/status/n"
  echo 0 >"$T/runs/n"
  answer status 1 0 "$2"
  answer runs 1 0 "$3"
}

# watch <timeout> [VAR=value ...]
watch() {
  local timeout=$1
  shift
  OUT=$(cd "$T" && clean_env "$@" timeout 60 bash "$WATCH" owner/repo 0123456789abcdef "$timeout" 2>&1)
  RC=$?
}
calls() { wc -l <"$T/calls" | tr -d ' '; }

run() { # <id> <status> <conclusion> [path]
  printf '{"id":%s,"path":"%s","event":"push","status":"%s","conclusion":%s,"html_url":"https://forge.test/run/%s"}' \
    "$1" "${4:-ci.yml}" "$2" "$3" "$1"
}
runs() { local IFS=,; printf '{"workflow_runs":[%s]}' "$*"; }

S_OK='{"state":"success","total_count":1,"statuses":[{"context":"ci","status":"success"}]}'
S_PENDING='{"state":"pending","total_count":1,"statuses":[{"context":"ci","status":"pending"}]}'
S_FAIL='{"state":"failure","total_count":1,"statuses":[{"context":"ci / lint","status":"failure","description":"Failing after 3s","target_url":"https://forge.test/job/1"}]}'
S_NONE='{"state":"pending","total_count":0,"statuses":null}'
R_OK=$(runs "$(run 1 completed '"success"')")
R_BUSY=$(runs "$(run 1 in_progress null)")
R_FAIL=$(runs "$(run 7 completed '"failure"')")
R_NONE='{"workflow_runs":[]}'
# gt prints an error answer's body as it came, then its own message.
E502='<html>bad gateway</html>Error: Gitea API returned HTTP 502 for GET /api/v1/x'

# ── Results ──────────────────────────────────────────────────────────────────

start "all checks passed" "$S_OK" "$R_OK"
watch 5
expect_rc 0

start "waits for a running workflow" "$S_PENDING" "$R_BUSY"
answer status 3 0 "$S_OK"
answer runs 3 0 "$R_OK"
watch 5
expect_rc 0
expect_eq "$(calls)" 6 "requests"

start "every job skipped" "$S_NONE" "$R_OK"
watch 5
expect_rc 0

start "failed status" "$S_FAIL" "$R_BUSY"
watch 5
expect_rc 1
expect_out "ci / lint: Failing after 3s (https://forge.test/job/1)"

start "failed run before any status was posted" "$S_NONE" "$R_FAIL"
watch 5
expect_rc 1
expect_out "ci.yml [push]: failure (https://forge.test/run/7)"

start "newest run cancelled" "$S_NONE" "$(runs "$(run 7 completed '"cancelled"')")"
watch 5
expect_rc 1
expect_out "ci.yml [push]: cancelled"

start "cancelled run replaced by a newer one" "$S_OK" \
  "$(runs "$(run 7 completed '"cancelled"')" "$(run 8 completed '"success"')")"
watch 5
expect_rc 0

start "failure in one of two workflows" "$S_PENDING" \
  "$(runs "$(run 7 completed '"failure"' a.yml)" "$(run 8 completed '"success"' b.yml)")"
watch 5
expect_rc 1
expect_out "a.yml [push]: failure"
expect_no_out "b.yml"

start "no checks registered" "$S_NONE" "$R_NONE"
watch 5 GITEA_CI_WATCH_GRACE=0
expect_rc 3

start "timeout" "$S_PENDING" "$R_BUSY"
watch 1
expect_rc 124

# ── API errors ───────────────────────────────────────────────────────────────

start "one failed request" "$S_PENDING" "$R_BUSY"
answer status 2 1 "$E502"
answer status 3 0 "$S_OK"
answer runs 2 0 "$R_OK"
watch 5
expect_rc 0

start "forge restarting" "$S_OK" "$R_OK"
answer status 1 1 "Error: cannot reach https://forge.test (connection refused); check --host or your network"
answer status 2 1 "$E502"
answer status 3 0 "<html>starting up</html>"
answer status 4 1 "{}Error: Gitea rate limit exceeded; try again later: slow down"
answer status 5 0 "$S_OK"
answer runs 1 1 "$E502"
answer runs 2 0 "$R_OK"
watch 5
expect_rc 0

start "failure reported after an outage" "$S_OK" "$R_FAIL"
answer status 1 1 "$E502"
answer status 2 0 "$S_NONE"
watch 5
expect_rc 1

start "outage longer than the retry window" "$S_OK" "$R_OK"
answer status 1 1 "$E502"
watch 20 GITEA_CI_WATCH_RETRY=1
expect_rc 2
expect_out "HTTP 502"

# gt waits 2 minutes for an answer by default, which would leave no time to retry.
start "a request without an answer leaves time to retry" "$S_OK" "$R_OK"
watch 5
expect_eq "$(cat "$T/http-timeout")" 20s "gt's timeout"
watch 5 GITEA_CLI_HTTP_TIMEOUT=5s
expect_eq "$(cat "$T/http-timeout")" 5s "gt's timeout set by the user"

start "outage at the timeout" "$S_OK" "$R_OK"
answer status 1 1 "$E502"
watch 1
expect_rc 124
expect_out "HTTP 502"

# Time without answers is not time without checks: the grace period must not run out in it.
start "outage does not use up the grace period" "$S_NONE" "$R_NONE"
answer status 1 1 "$E502"
for n in $(seq 2 24); do answer status "$n" 1 "$E502"; done
answer status 25 0 "$S_NONE"
answer status 27 0 "$S_OK"
answer runs 3 0 "$R_OK"
watch 20 GITEA_CI_WATCH_GRACE=2
expect_rc 0

while IFS='|' read -r name rc message; do
  start "$name stops at once" "$S_OK" "$R_OK"
  answer status 1 "$rc" "$message"
  watch 5
  expect_rc 2
  expect_eq "$(calls)" 1 "requests"
  expect_out "$message"
done <<'EOF'
401|4|Error: GITEA_TOKEN was rejected by https://forge.test; fix or unset GITEA_TOKEN
no login|4|Error: no account for https://forge.test; run gt auth login
403|1|{"message":"nope"}Error: permission denied by the Gitea instance: nope
404|1|{"message":"nope"}Error: not found (HTTP 404 GET /api/v1/repos/owner/repo): nope
400|1|{"message":"nope"}Error: Gitea API returned HTTP 400 for GET /api/v1/x: nope
EOF

# ── Usage ────────────────────────────────────────────────────────────────────

begin "missing arguments"
OUT=$(cd "$T" && clean_env bash "$WATCH" owner/repo 2>&1)
RC=$?
expect_rc 2

begin "help"
OUT=$(cd "$T" && clean_env bash "$WATCH" --help 2>&1)
RC=$?
expect_rc 0
expect_out GITEA_CI_WATCH_RETRY

finish
