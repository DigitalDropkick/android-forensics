#!/usr/bin/env bash

set -euo pipefail

TEST_SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
readonly TEST_SCRIPT_DIR
REPO_DIR="$(cd -- "$TEST_SCRIPT_DIR/.." && pwd)"
readonly REPO_DIR
readonly MAIN="$REPO_DIR/android_forensic_extract.sh"
readonly WRAPPER="$REPO_DIR/android_forensic_extract_v2.sh"
readonly FAKE_ADB="$REPO_DIR/tests/fixtures/adb"

tests_run=0

pass() {
  tests_run=$((tests_run + 1))
  printf '[PASS] %s\n' "$1"
}

fail_test() {
  printf '[FAIL] %s\n' "$1" >&2
  exit 1
}

assert_contains() {
  local haystack=$1 needle=$2 label=$3
  [[ $haystack == *"$needle"* ]] || fail_test "$label"
  pass "$label"
}

bash -n "$MAIN" "$WRAPPER" "$FAKE_ADB" "$0"
pass 'Bash syntax'

if command -v shellcheck >/dev/null 2>&1; then
  shellcheck -x "$MAIN" "$WRAPPER" "$FAKE_ADB" "$0"
  pass 'ShellCheck'
else
  printf '[SKIP] ShellCheck is not installed\n'
fi

[[ -x $MAIN ]] || fail_test 'Maintained collector is executable'
[[ -x $WRAPPER ]] || fail_test 'Compatibility launcher is executable'
pass 'Executable entry points'

help_output=$("$MAIN" --help)
assert_contains "$help_output" 'consent-based logical acquisition' 'Help states acquisition scope'
assert_contains "$help_output" '--serial SERIAL' 'Help documents exact device selection'
assert_contains "$help_output" '--acknowledge-authority' 'Help documents non-interactive authority gate'

wrapper_help=$("$WRAPPER" --help 2>/dev/null)
assert_contains "$wrapper_help" 'Digital Dropkick Android Logical Collector 3.0.0' 'v2 compatibility launcher'

if "$MAIN" --unknown-option >/dev/null 2>&1; then
  fail_test 'Unknown options must fail'
fi
pass 'Unknown option rejection'

if grep -Eq '(^|[[:space:]])adb[[:space:]]+backup([[:space:]]|$)' "$MAIN"; then
  fail_test 'Obsolete adb backup command must not be present'
fi
pass 'No obsolete adb backup command'

ANDROID_FORENSICS_SOURCE_ONLY=1
export ANDROID_FORENSICS_SOURCE_ONLY
# shellcheck disable=SC1090,SC1091
source "$MAIN"

[[ $(sanitize_slug '..//Case 24/001--') == 'Case_24_001' ]] \
  || fail_test 'Case path sanitization'
pass 'Case path sanitization'

[[ $(sanitize_slug '---') == 'unknown' ]] || fail_test 'Empty sanitized path fallback'
pass 'Empty sanitized path fallback'

[[ $(clean_field $'one\ttwo\nthree') == 'one two three' ]] \
  || fail_test 'TSV field sanitization'
pass 'TSV field sanitization'

hash_unit_tmp=$(mktemp -d)
# shellcheck disable=SC2034  # Consumed by the sourced generate_hash_manifest function.
OUTPUT_ROOT=$hash_unit_tmp
CASE_DIR="$hash_unit_tmp/case"
mkdir -p -- "$CASE_DIR/nested"
printf 'ordinary evidence\n' > "$CASE_DIR/evidence.txt"
printf 'owner file with manifest-like name\n' > "$CASE_DIR/nested/hashes.sha256"
generate_hash_manifest || fail_test 'Nested manifest-like filename hashing setup'
grep -q 'nested/hashes.sha256$' "$CASE_DIR/hashes.sha256" \
  || fail_test 'Nested manifest-like filename remains covered'
(cd -- "$CASE_DIR" && sha256sum --check --quiet hashes.sha256) \
  || fail_test 'Nested manifest-like filename verification'
rm -r -- "$hash_unit_tmp"
pass 'Nested manifest-like filename remains covered'
unset ANDROID_FORENSICS_SOURCE_ONLY

integration_tmp=$(mktemp -d)
cleanup() {
  rm -r -- "$integration_tmp"
}
trap cleanup EXIT
mkdir -p -- "$integration_tmp/bin"
ln -s -- "$FAKE_ADB" "$integration_tmp/bin/adb"

if FAKE_ADB_MODE=multi PATH="$integration_tmp/bin:$PATH" "$MAIN" \
  --case-id 'Fixture Multi' \
  --acknowledge-authority \
  --wait-seconds 1 \
  >"$integration_tmp/multi.stdout.log" \
  2>"$integration_tmp/multi.stderr.log"; then
  fail_test 'Ambiguous multi-device selection must fail'
fi
grep -q 'Multiple authorized devices' "$integration_tmp/multi.stderr.log" \
  || fail_test 'Ambiguous multi-device diagnostic'
pass 'Ambiguous multi-device rejection'

if ! PATH="$integration_tmp/bin:$PATH" "$MAIN" \
  --case-id 'Fixture 2026/001' \
  --examiner 'Fixture Examiner' \
  --serial 'FIXTURE-SERIAL' \
  --output-root "$integration_tmp/cases" \
  --acknowledge-authority \
  --no-pause \
  --skip-storage \
  --skip-bugreport \
  --skip-exif \
  >"$integration_tmp/collector.stdout.log" \
  2>"$integration_tmp/collector.stderr.log"; then
  sed -n '1,240p' "$integration_tmp/collector.stdout.log" >&2
  sed -n '1,240p' "$integration_tmp/collector.stderr.log" >&2
  fail_test 'Simulated end-to-end acquisition'
fi
pass 'Simulated end-to-end acquisition'

mapfile -t fixture_cases < <(find "$integration_tmp/cases" -mindepth 1 -maxdepth 1 -type d -print)
((${#fixture_cases[@]} == 1)) || fail_test 'One unique simulated case directory'
fixture_case=${fixture_cases[0]}
pass 'One unique simulated case directory'

[[ $(stat -c '%a' "$fixture_case") == '700' ]] || fail_test 'Private case-directory permissions'
pass 'Private case-directory permissions'

if grep -q $'\tWARN\t' "$fixture_case/logs/acquisition_status.tsv"; then
  fail_test 'Simulated acquisition has no false warnings'
fi
pass 'Simulated acquisition has no false warnings'

grep -q '^Status: COMPLETE$' "$fixture_case/reports/summary.txt" \
  || fail_test 'Simulated case finalized as complete'
pass 'Simulated case finalized as complete'

grep -q '^com.example.fixture' "$fixture_case/analysis/app_install_timeline.tsv" \
  || fail_test 'Package timeline extraction'
pass 'Package timeline extraction'

[[ $(grep -c $'\tok$' "$fixture_case/apks/pulled_apks.tsv") -eq 2 ]] \
  || fail_test 'Base and split APK acquisition'
pass 'Base and split APK acquisition'

manifest_count=$(wc -l < "$fixture_case/hashes.sha256")
case_file_count=$(find "$fixture_case" -type f ! -path "$fixture_case/hashes.sha256" | wc -l)
[[ $manifest_count -eq $case_file_count ]] || fail_test 'Manifest covers every other regular case file'
pass 'Manifest covers every other regular case file'

(cd -- "$fixture_case" && sha256sum --check --quiet hashes.sha256) \
  || fail_test 'Final SHA-256 verification'
pass 'Final SHA-256 verification'

printf '\nAll %s tests passed.\n' "$tests_run"
