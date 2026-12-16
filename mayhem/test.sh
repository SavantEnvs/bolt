#!/usr/bin/env bash
#
# mayhem/test.sh — RUN this repo's OWN functional test suite (already built by mayhem/build.sh).
# exit 0 = pass. EDIT per repo. PATCH-grade oracle: after an agent patches the source, the grader
# rebuilds (build.sh) then runs this. DELETE this file if the repo has no meaningful tests.
#
# IMPORTANT:
#  * Must assert BEHAVIOR/OUTPUT, not just exit status. The oracle has to check asserted values /
#    golden-output diffs / known-answer results — so a PATCH that "fixes" a bug by making the program
#    exit(0) (or any no-op) FAILS here. Running inputs and checking only "exit 0 / didn't crash" is
#    NOT a functional test (it's trivially reward-hackable) — use the project's real assertion suite.
#  * Do NOT build here — mayhem/build.sh already compiled the test suite (with the project's normal
#    flags). This script only RUNS the pre-built tests and reports counts. If the test runner is
#    missing, that's a build.sh bug — fail loudly rather than silently rebuilding.
#  * REQUIRED OUTPUT — a CTRF (https://ctrf.io) summary so Mayhem/the PATCH grader reads the counts:
#      - writes a CTRF JSON report to ${CTRF_REPORT:-$SRC/ctrf-report.json}, and
#      - prints a one-line `CTRF {...}` marker to stdout (same JSON, compact).
#    Only `results.summary` (with tests/passed/failed/pending/skipped/other) is required.
#    Use the emit_ctrf helper below; it computes tests = passed+failed+skipped and sets the exit
#    code (0 iff failed==0). Map your framework's output to passed/failed/skipped.
set -uo pipefail
[ -n "${SOURCE_DATE_EPOCH:-}" ] || unset SOURCE_DATE_EPOCH
: "${MAYHEM_JOBS:=$(nproc)}"   # build parallelism; env-overridable, falls back to nproc (use -j"$MAYHEM_JOBS")
cd "$SRC"

# emit_ctrf <tool> <passed> <failed> [skipped] [pending] [other]
# Writes a CTRF report (file + stdout `CTRF {...}` marker) and returns non-zero iff failed>0.
emit_ctrf() {
  local tool="$1" passed="$2" failed="$3" skipped="${4:-0}" pending="${5:-0}" other="${6:-0}"
  local tests=$(( passed + failed + skipped + pending + other ))
  cat > "${CTRF_REPORT:-$SRC/ctrf-report.json}" <<JSON
{
  "results": {
    "tool": { "name": "$tool" },
    "summary": {
      "tests": $tests,
      "passed": $passed,
      "failed": $failed,
      "pending": $pending,
      "skipped": $skipped,
      "other": $other
    }
  }
}
JSON
  printf 'CTRF {"results":{"tool":{"name":"%s"},"summary":{"tests":%d,"passed":%d,"failed":%d,"pending":%d,"skipped":%d,"other":%d}}}\n' \
    "$tool" "$tests" "$passed" "$failed" "$pending" "$skipped" "$other"
  [ "$failed" -eq 0 ]
}

# Upstream's own suite: tests/all.bolt (parser, runtime, stdlib, regression scopes), run by bolt-cli
# from tests/ (module paths are relative). The suite's test.bolt asserts values with expect() and
# prints "[scope] P/N tests successful!" per scope and a final "DONE: P/T tests passed!".
CLI="$SRC/mayhem/obj/bolt-cli"
[ -x "$CLI" ] || { echo "bolt-cli test runner missing ($CLI): run mayhem/build.sh" >&2; emit_ctrf bolt-tests 0 1; exit 1; }

out=$(cd "$SRC/tests" && "$CLI" all 2>&1); rc=$?
printf '%s\n' "$out"
done_line=$(printf '%s\n' "$out" | grep -E '^DONE: [0-9]+/[0-9]+ tests passed!$' | tail -n1)
if [ $rc -ne 0 ] || [ -z "$done_line" ]; then
  echo "test.sh: bolt-cli exited $rc or printed no DONE summary" >&2
  emit_ctrf bolt-tests 0 1
  exit 1
fi
passed=$(printf '%s' "$done_line" | sed -E 's#^DONE: ([0-9]+)/([0-9]+).*#\1#')
total=$(printf '%s' "$done_line" | sed -E 's#^DONE: ([0-9]+)/([0-9]+).*#\2#')
failed=$(( total - passed ))
# A suite that ran nothing is a failure, not a pass.
[ "$total" -gt 0 ] || failed=1
emit_ctrf bolt-tests "$passed" "$failed"
