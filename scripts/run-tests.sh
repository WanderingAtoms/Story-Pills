#!/usr/bin/env bash
# Runs the Story Pills test suite. See docs/testing.md.
#
#   scripts/run-tests.sh            backend unit/integration tests + iOS unit and UI tests
#   scripts/run-tests.sh backend    backend only (fast, no simulator)
#   scripts/run-tests.sh ios        iOS only
#   scripts/run-tests.sh live       read-only security checks against the deployed Supabase project
#
# iOS tests use the simulator named in SIM (default "iPhone 18 Pro"). A simulator with no saved
# login gives the cleanest run: `xcrun simctl create StoryPills-Test "iPhone 18 Pro"`.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT=$(pwd)
OUT="$ROOT/.test-results"
mkdir -p "$OUT"
what=${1:-all}

backend() {
  echo "== Backend (Deno) =="
  (cd supabase/functions && rm -rf "$OUT/deno-cov" &&
    deno test --allow-env --allow-net --allow-read --coverage="$OUT/deno-cov" tests/ &&
    deno coverage --exclude='tests/' "$OUT/deno-cov")
}

ios() {
  echo "== iOS (XCTest + XCUITest) =="
  rm -rf "$OUT/ios.xcresult"
  xcodebuild test -project StoryPills.xcodeproj -scheme StoryPills \
    -destination "platform=iOS Simulator,name=${SIM:-iPhone 18 Pro}" \
    -resultBundlePath "$OUT/ios.xcresult" | grep -E "Test Case|Executed|error:|TEST (SUCCEEDED|FAILED)"
  xcrun xccov view --report --files-for-target StoryPills.app "$OUT/ios.xcresult"
}

live() {
  echo "== Live system checks (read-only, anonymous) =="
  plist=StoryPills/Info.plist
  (cd supabase/functions && LIVE=1 \
    SUPABASE_URL=$(plutil -extract SupabaseURL raw "$ROOT/$plist") \
    SUPABASE_KEY=$(plutil -extract SupabaseKey raw "$ROOT/$plist") \
    deno test --allow-env --allow-net tests/live_system_test.ts)
}

case $what in
  backend) backend ;;
  ios) ios ;;
  live) live ;;
  all) backend; ios ;;
  *) echo "usage: $0 [all|backend|ios|live]"; exit 2 ;;
esac
