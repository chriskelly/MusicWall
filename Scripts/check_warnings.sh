#!/usr/bin/env bash
set -euo pipefail

if [[ $# -lt 1 ]]; then
  echo "Usage: $0 <path-to-xcodebuild.log>" >&2
  exit 2
fi

LOG="$1"
FAIL_ON_TEST_WARNINGS="${FAIL_ON_TEST_WARNINGS:-false}"
FAIL_CI="${FAIL_CI:-true}"

if [[ ! -f "$LOG" ]]; then
  echo "error: build log not found: $LOG" >&2
  exit 2
fi

python3 - "$LOG" "$FAIL_ON_TEST_WARNINGS" "$FAIL_CI" <<'PY'
import re, sys

log_path, fail_on_tests, fail_ci = sys.argv[1], sys.argv[2].lower() == "true", sys.argv[3].lower() == "true"

ALLOWLIST = re.compile(r"appintentsmetadataprocessor.*Metadata extraction skipped", re.I)
WARNING_LINE = re.compile(r"warning:", re.I)
APP, TESTS, UI_TESTS, OTHER, FILTERED = "app", "tests", "ui_tests", "other", "filtered"
PATH_BUCKETS = [
    (TESTS, re.compile(r"/MusicWallTests/")),
    (UI_TESTS, re.compile(r"/MusicWallUITests/")),
    (APP, re.compile(r"/MusicWall/")),
]
SUMMARY_BUCKETS = (APP, TESTS, UI_TESTS, OTHER, FILTERED)
DETAIL_BUCKETS = tuple(name for name in SUMMARY_BUCKETS if name != FILTERED)

buckets = {name: [] for name in SUMMARY_BUCKETS}
seen = set()

with open(log_path, encoding="utf-8", errors="replace") as f:
    for line in f:
        if not WARNING_LINE.search(line):
            continue
        key = line.strip()
        if key in seen:
            continue
        seen.add(key)
        if ALLOWLIST.search(line):
            buckets[FILTERED].append(key)
            continue
        placed = False
        for name, pattern in PATH_BUCKETS:
            if pattern.search(line):
                buckets[name].append(key)
                placed = True
                break
        if not placed:
            buckets[OTHER].append(key)

print("Warnings summary")
print(f"{'Bucket':<12} {'Count':>6}")
for name in SUMMARY_BUCKETS:
    print(f"{name:<12} {len(buckets[name]):>6}")

for name in DETAIL_BUCKETS:
    if buckets[name]:
        print(f"\n--- {name} ---")
        for w in buckets[name]:
            print(w)

test_count = len(buckets[TESTS]) + len(buckets[UI_TESTS])
if buckets[APP]:
    print("\nerror: app warnings found in log (compiler should have failed)", file=sys.stderr)
    sys.exit(1)

if fail_on_tests and test_count > 0 and fail_ci:
    print(f"\nerror: {test_count} test-target warning(s) (FAIL_ON_TEST_WARNINGS=true)", file=sys.stderr)
    sys.exit(1)

if test_count > 0:
    print(f"\nnote: {test_count} test-target warning(s) reported (not failing in v1)")
PY
