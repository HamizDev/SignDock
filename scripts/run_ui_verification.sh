#!/bin/bash
set -euo pipefail

# Use the selected simulator's public settings before the test runner launches.
# XCUIDevice.appearance can read back a requested style before the rendered app
# changes, so each appearance gets a fresh invocation and retained screenshots.
scenario="${1:?Expected light, dark or accessibility}"
simulator_id="${SIGNDOCK_SIM_ID:?Select a simulator before running UI verification}"

case "$scenario" in
  light)
    appearance=light
    content_size=large
    test_name=testNavigationInLightAppearance
    ;;
  dark)
    appearance=dark
    content_size=large
    test_name=testNavigationInDarkAppearance
    ;;
  accessibility)
    appearance=light
    content_size=accessibility-extra-extra-extra-large
    test_name=testSystemReducedTransparencyAndMaximumText
    ;;
  *) printf 'Unknown UI scenario: %s\n' "$scenario" >&2; exit 2 ;;
esac

xcrun simctl bootstatus "$simulator_id" -b
previous_appearance="$(xcrun simctl ui "$simulator_id" appearance)"
previous_content_size="$(xcrun simctl ui "$simulator_id" content_size)"
restore_settings() {
  xcrun simctl ui "$simulator_id" appearance "$previous_appearance"
  xcrun simctl ui "$simulator_id" content_size "$previous_content_size"
}
trap restore_settings EXIT

xcrun simctl ui "$simulator_id" appearance "$appearance"
xcrun simctl ui "$simulator_id" content_size "$content_size"
actual_appearance="$(xcrun simctl ui "$simulator_id" appearance)"
actual_content_size="$(xcrun simctl ui "$simulator_id" content_size)"
printf 'appearance=%s\ncontent_size=%s\n' "$actual_appearance" "$actual_content_size" \
  | tee "artifacts/system-settings-$scenario.txt"
test "$actual_appearance" = "$appearance"
test "$actual_content_size" = "$content_size"

test_status=0
xcodebuild -project SignDock.xcodeproj -scheme SignDock -configuration Debug \
  -destination "platform=iOS Simulator,id=$simulator_id" \
  -testLanguage zh-Hans -testRegion CN -parallel-testing-enabled NO \
  -onlyUsePackageVersionsFromResolvedFile -derivedDataPath DerivedData \
  -only-testing:"SignDockUITests/SignDockUITests/$test_name" \
  -resultBundlePath "artifacts/SignDock-$scenario.xcresult" test-without-building \
  || test_status=$?

# Confirm that launching XCTest did not change the selected system settings.
actual_appearance="$(xcrun simctl ui "$simulator_id" appearance)"
actual_content_size="$(xcrun simctl ui "$simulator_id" content_size)"
printf 'appearance=%s\ncontent_size=%s\n' "$actual_appearance" "$actual_content_size" \
  | tee "artifacts/system-settings-$scenario-after.txt"
test "$actual_appearance" = "$appearance"
test "$actual_content_size" = "$content_size"

xcrun xcresulttool get test-results summary \
  --path "artifacts/SignDock-$scenario.xcresult" > "artifacts/test-summary-$scenario.json"
python3 - "artifacts/test-summary-$scenario.json" <<'PY'
import json, sys
summary = json.load(open(sys.argv[1]))
print(json.dumps(summary, ensure_ascii=False, indent=2))
if summary.get('totalTestCount') != 1 or summary.get('passedTests') != 1:
    raise SystemExit('Expected one executed, passing UI scenario; empty or failed test selections are not accepted')
PY
exit "$test_status"
