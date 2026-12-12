import XCTest
import UIKit

final class SignDockUITests: XCTestCase {
    /// Run on an iPhone with the test action language zh-Hans and region CN.
    /// The workflow may separately configure real simulator accessibility settings.
    /// This test never overrides Dynamic Type or Reduce Transparency in the app.
    @MainActor
    func testColdLaunchAndNavigationInLightAndDark() async throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        let device = XCUIDevice.shared
        let previousAppearance = device.appearance
        defer {
            app.terminate()
            device.appearance = previousAppearance
        }

        // Public device setting, restored above; no application-only appearance flag.
        // https://developer.apple.com/documentation/xcuiautomation/xcuidevice/appearance-swift.property
        let appearances: [(value: XCUIDevice.Appearance, name: String)] = [
            (.light, "light"), (.dark, "dark")
        ]
        let destinations = [
            (title: "工作区", screen: "screen.workspace", image: "01-workspace"),
            (title: "文件", screen: "screen.files", image: "02-files"),
            (title: "证书", screen: "screen.certificates", image: "03-certificates"),
            (title: "软件源", screen: "screen.sources", image: "04-sources"),
            (title: "设置", screen: "screen.settings", image: "06-settings")
        ]

        for appearance in appearances {
            app.terminate()
            app.launch()
            XCTAssertTrue(app.wait(for: .runningForeground, timeout: 15), "SignDock must cold-launch into the foreground.")
            // Apply to the running app, then verify the device's actual setting.
            try await applyAppearance(appearance.value)
            assertScreen("screen.workspace", title: "工作区", in: app)

            let tabBar = app.tabBars.firstMatch
            XCTAssertTrue(tabBar.waitForExistence(timeout: 10), "The iPhone tab bar must be visible.")
            for destination in destinations {
                let tab = tabBar.buttons[destination.title]
                tap(tab)
                XCTAssertTrue(waitFor(tab, matching: "selected == true"), "The requested tab must become selected.")
                assertScreen(destination.screen, title: destination.title, in: app)
                if destination.screen == "screen.certificates" {
                    for identifier in ["certificates.import-identity", "certificates.import-profile"] {
                        let action = app.buttons[identifier]
                        XCTAssertTrue(action.waitForExistence(timeout: 5))
                        XCTAssertTrue(action.isEnabled, "The simulator's real Keychain must allow certificate import.")
                    }
                }
                capture("\(destination.image)-zh-Hans-\(appearance.name)", in: app, expectedAppearance: appearance.value)

                if destination.screen == "screen.sources" {
                    tap(app.buttons["action.add-source"])
                    assertScreen("screen.add-source", title: "添加软件源", in: app)
                    let navigation = app.navigationBars["添加软件源"]
                    let add = navigation.buttons["添加"]
                    XCTAssertTrue(add.waitForExistence(timeout: 5))
                    XCTAssertFalse(add.isEnabled, "An empty source address must not start a network request.")
                    capture("05-add-source-zh-Hans-\(appearance.name)", in: app, expectedAppearance: appearance.value)
                    tap(navigation.buttons["取消"])
                    XCTAssertTrue(waitFor(screen("screen.add-source", in: app), matching: "exists == false"))
                    assertScreen("screen.sources", title: "软件源", in: app)
                } else if destination.screen == "screen.settings" {
                    tap(app.buttons["settings.install-service"])
                    assertScreen("screen.install-settings", title: "安装服务", in: app)
                    XCTAssertTrue(app.textFields["install-settings.base-url"].waitForExistence(timeout: 5))
                    XCTAssertTrue(app.secureTextFields["install-settings.access-token"].exists)
                    capture("07-install-settings-zh-Hans-\(appearance.name)", in: app, expectedAppearance: appearance.value)
                    tap(app.navigationBars["安装服务"].buttons.element(boundBy: 0))
                    XCTAssertTrue(waitFor(screen("screen.install-settings", in: app), matching: "exists == false"))
                    assertScreen("screen.settings", title: "设置", in: app)
                }
            }
        }
    }

    /// Changes real system settings and verifies public readbacks before screenshots.
    @MainActor
    func testSystemReducedTransparencyAndMaximumText() async throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        let originalAppearance = XCUIDevice.shared.appearance
        let originalReduction = UIAccessibility.isReduceTransparencyEnabled
        let originalSize = UIApplication.shared.preferredContentSizeCategory

        // Separate teardown blocks restore font size, transparency, then apps.
        addTeardownBlock { @MainActor () async in
            app.terminate()
            settings.terminate()
            XCUIDevice.shared.appearance = originalAppearance
        }
        addTeardownBlock { @MainActor in
            try self.openDisplayTextSettings(settings)
            let toggle = try self.settingsControl(self.reductionLabels, type: .switch, in: settings)
            try self.setSwitch(toggle, to: originalReduction)
            try await self.requireSystemPreferences(reducedTransparency: originalReduction)
        }

        settings.launch()
        try openDisplayTextSettings(settings)
        try settingsControl(largerTextLabels, in: settings, towardTop: true).tap()
        let largerSizes = try settingsControl(largerSizesLabels, type: .switch, in: settings)
        let originalLargerSizes = try switchValue(largerSizes)
        let slider = try revealSettingsControl(settings.sliders.firstMatch, named: "Larger Text slider", in: settings)
        let originalSliderPosition = slider.normalizedSliderPosition
        addTeardownBlock { @MainActor in
            try self.openDisplayTextSettings(settings)
            try self.settingsControl(self.largerTextLabels, in: settings, towardTop: true).tap()
            let toggle = try self.settingsControl(self.largerSizesLabels, type: .switch, in: settings, towardTop: true)
            try self.setSwitch(toggle, to: originalLargerSizes)
            let restoredSlider = try self.revealSettingsControl(settings.sliders.firstMatch, named: "Larger Text slider", in: settings)
            restoredSlider.adjust(toNormalizedSliderPosition: originalSliderPosition)
            try await self.requireSystemPreferences(contentSize: originalSize)
        }

        try setSwitch(settingsControl(largerSizesLabels, type: .switch, in: settings, towardTop: true), to: true)
        try revealSettingsControl(slider, named: "Larger Text slider", in: settings).adjust(toNormalizedSliderPosition: 1)
        try await requireSystemPreferences(contentSize: .accessibilityExtraExtraExtraLarge)
        try openDisplayTextSettings(settings)
        let reduce = try settingsControl(reductionLabels, type: .switch, in: settings)
        try setSwitch(reduce, to: true)
        try await requireSystemPreferences(reducedTransparency: true, contentSize: .accessibilityExtraExtraExtraLarge)
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 15))
        try await applyAppearance(.light)
        try await requireSystemPreferences(reducedTransparency: true, contentSize: .accessibilityExtraExtraExtraLarge)
        for destination in [
            (title: "工作区", screen: "screen.workspace", image: "ax-01-workspace"),
            (title: "文件", screen: "screen.files", image: "ax-02-files"),
            (title: "证书", screen: "screen.certificates", image: "ax-03-certificates")
        ] {
            tap(app.tabBars.firstMatch.buttons[destination.title])
            assertScreen(destination.screen, title: destination.title, in: app)
            capture("\(destination.image)-zh-Hans-maximum-text-reduced-transparency", in: app, expectedAppearance: .light)
        }
        tap(app.tabBars.firstMatch.buttons["软件源"])
        assertScreen("screen.sources", title: "软件源", in: app)
        tap(app.buttons["action.add-source"])
        assertScreen("screen.add-source", title: "添加软件源", in: app)
        capture("ax-04-add-source-zh-Hans-maximum-text-reduced-transparency", in: app, expectedAppearance: .light)
        tap(app.navigationBars["添加软件源"].buttons["取消"])
        XCTAssertTrue(waitFor(screen("screen.add-source", in: app), matching: "exists == false"))
    }

    // Official English and simplified Chinese Settings labels; no language override.
    private let accessibilityLabels = ["Accessibility", "无障碍", "辅助功能"]
    private let displayTextLabels = ["Display & Text Size", "显示与文字大小"]
    private let largerTextLabels = ["Larger Text", "更大字体"]
    private let largerSizesLabels = ["Larger Accessibility Sizes", "更大的无障碍字体", "辅助功能中的更大字体"]
    private let reductionLabels = ["Reduce Transparency", "降低透明度"]

    private enum SettingsFailure: Error {
        case missingControl(String), unexpectedSwitchValue, preferenceNotApplied(String)
    }

    @MainActor
    private func openDisplayTextSettings(_ settings: XCUIApplication) throws {
        settings.activate()
        let displayBar = settings.navigationBars.matching(NSPredicate(format: "label IN %@ OR identifier IN %@", displayTextLabels as NSArray, displayTextLabels as NSArray)).firstMatch
        if displayBar.exists { return }
        let largerBar = settings.navigationBars.matching(NSPredicate(format: "label IN %@ OR identifier IN %@", largerTextLabels as NSArray, largerTextLabels as NSArray)).firstMatch
        if largerBar.exists {
            // We entered this known child page ourselves; its first bar button is Back.
            tap(largerBar.buttons.firstMatch)
        } else {
            let accessibilityBar = settings.navigationBars.matching(NSPredicate(format: "label IN %@ OR identifier IN %@", accessibilityLabels as NSArray, accessibilityLabels as NSArray)).firstMatch
            if !accessibilityBar.exists { try settingsControl(accessibilityLabels, in: settings).tap() }
            try settingsControl(displayTextLabels, in: settings).tap()
        }
        guard displayBar.waitForExistence(timeout: 5) else {
            capture("ax-settings-navigation-failure", in: settings)
            throw SettingsFailure.missingControl("Display & Text Size navigation")
        }
    }

    @MainActor
    private func settingsControl(_ labels: [String], type: XCUIElement.ElementType = .any,
                                 in settings: XCUIApplication, towardTop: Bool = false) throws -> XCUIElement {
        let element = settings.descendants(matching: type)
            .matching(NSPredicate(format: "label IN %@ OR identifier IN %@", labels as NSArray, labels as NSArray)).firstMatch
        return try revealSettingsControl(element, named: labels.joined(separator: " / "), in: settings, towardTop: towardTop)
    }

    @MainActor
    private func revealSettingsControl(_ element: XCUIElement, named name: String,
                                       in settings: XCUIApplication, towardTop: Bool = false) throws -> XCUIElement {
        for attempt in 0..<7 {
            if element.exists && element.isHittable { return element }
            if attempt < 6 {
                if towardTop { settings.swipeDown() } else { settings.swipeUp() }
            }
        }
        capture("ax-settings-control-unavailable", in: settings)
        throw SettingsFailure.missingControl(name)
    }

    @MainActor
    private func switchValue(_ element: XCUIElement) throws -> Bool {
        let value = (element.value as? String) ?? (element.value as? NSNumber)?.stringValue
        guard value == "0" || value == "1" else { throw SettingsFailure.unexpectedSwitchValue }
        return value == "1"
    }

    @MainActor
    private func setSwitch(_ element: XCUIElement, to enabled: Bool) throws {
        if try switchValue(element) != enabled { element.tap() }
        let expected = enabled ? "value == '1' OR value == 1" : "value == '0' OR value == 0"
        guard waitFor(element, matching: expected) else {
            throw SettingsFailure.preferenceNotApplied("Settings switch did not reach the requested value.")
        }
    }

    @MainActor
    private func requireSystemPreferences(reducedTransparency: Bool? = nil, contentSize: UIContentSizeCategory? = nil) async throws {
        // Public readback in the test runner on this simulator, not inspection of
        // SignDock's process. A fresh SignDock launch follows the successful check.
        for attempt in 0..<50 {
            let reductionMatches = reducedTransparency.map { UIAccessibility.isReduceTransparencyEnabled == $0 } ?? true
            let sizeMatches = contentSize.map { UIApplication.shared.preferredContentSizeCategory == $0 } ?? true
            if reductionMatches && sizeMatches { return }
            if attempt < 49 { try await Task.sleep(nanoseconds: 100_000_000) }
        }
        throw SettingsFailure.preferenceNotApplied("Reduce Transparency: \(UIAccessibility.isReduceTransparencyEnabled); text size: \(UIApplication.shared.preferredContentSizeCategory.rawValue)")
    }

    @MainActor
    private func applyAppearance(_ appearance: XCUIDevice.Appearance) async throws {
        XCUIDevice.shared.appearance = appearance
        for attempt in 0..<50 {
            if XCUIDevice.shared.appearance == appearance { return }
            if attempt < 49 { try await Task.sleep(nanoseconds: 100_000_000) }
        }
        throw SettingsFailure.preferenceNotApplied("Requested appearance \(appearance); observed \(XCUIDevice.shared.appearance).")
    }

    @MainActor
    private func screen(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    @MainActor
    private func assertScreen(_ identifier: String, title: String, in app: XCUIApplication,
                              file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(screen(identifier, in: app).waitForExistence(timeout: 10),
                      "Expected screen \(identifier).", file: file, line: line)
        XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 5),
                      "Expected Chinese title \(title); configure the test language as zh-Hans.", file: file, line: line)
    }

    @MainActor
    private func tap(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.waitForExistence(timeout: 10), "Expected control to exist.", file: file, line: line)
        XCTAssertTrue(waitFor(element, matching: "hittable == true"),
                      "Expected control to be reachable.", file: file, line: line)
        element.tap()
    }

    @MainActor
    private func waitFor(_ element: XCUIElement, matching predicate: String) -> Bool {
        // XCTest predicate expectations keep the UI test target compatible with iOS 17.
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: predicate), object: element)
        return XCTWaiter.wait(for: [expectation], timeout: 5) == .completed
    }

    @MainActor
    private func capture(_ name: String, in app: XCUIApplication, expectedAppearance: XCUIDevice.Appearance? = nil) {
        // Keep passing-run screenshots in the xcresult bundle for visual review.
        // https://developer.apple.com/documentation/xctest/adding-attachments-to-tests-activities-and-issues
        if let expectedAppearance {
            XCTAssertEqual(XCUIDevice.shared.appearance, expectedAppearance, "Device appearance changed before screenshot \(name).")
        }
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
