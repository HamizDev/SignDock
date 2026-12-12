#!/bin/bash
set -euo pipefail

# Use the selected simulator's public settings before the test runner launches.
# XCUIDevice.appearance can read back a requested style before the rendered app
# changes, so each appearance gets a fresh invocation and retained screenshots.
scenario="${1:?Expected light, dark, tablet or accessibility}"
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
  tablet)
    appearance=light
    content_size=large
    test_name=testTabletNavigation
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
previous_contrast="$(xcrun simctl ui "$simulator_id" increase_contrast)"
contrast=disabled
if [[ "$scenario" == accessibility ]]; then contrast=enabled; fi
restore_settings() {
  xcrun simctl ui "$simulator_id" appearance "$previous_appearance"
  xcrun simctl ui "$simulator_id" content_size "$previous_content_size"
  xcrun simctl ui "$simulator_id" increase_contrast "$previous_contrast"
}
trap restore_settings EXIT

xcrun simctl ui "$simulator_id" appearance "$appearance"
xcrun simctl ui "$simulator_id" content_size "$content_size"
xcrun simctl ui "$simulator_id" increase_contrast "$contrast"
check_settings() {
  local actual_appearance actual_content_size actual_contrast
  actual_appearance="$(xcrun simctl ui "$simulator_id" appearance)"
  actual_content_size="$(xcrun simctl ui "$simulator_id" content_size)"
  actual_contrast="$(xcrun simctl ui "$simulator_id" increase_contrast)"
  printf 'appearance=%s\ncontent_size=%s\nincrease_contrast=%s\n' "$actual_appearance" "$actual_content_size" "$actual_contrast" | tee "$1"
  test "$actual_appearance" = "$appearance"
  test "$actual_content_size" = "$content_size"
  test "$actual_contrast" = "$contrast"
}
check_settings "artifacts/system-settings-$scenario.txt"

test_status=0
xcodebuild -project SignDock.xcodeproj -scheme SignDock -configuration Debug \
  -destination "platform=iOS Simulator,id=$simulator_id" \
  -testLanguage zh-Hans -testRegion CN -parallel-testing-enabled NO \
  -onlyUsePackageVersionsFromResolvedFile -derivedDataPath DerivedData \
  -only-testing:"SignDockUITests/SignDockUITests/$test_name" \
  -resultBundlePath "artifacts/SignDock-$scenario.xcresult" test-without-building \
  || test_status=$?

# Confirm that launching XCTest did not change the selected system settings.
check_settings "artifacts/system-settings-$scenario-after.txt"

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
