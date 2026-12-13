import XCTest
import UIKit

final class SignDockUITests: XCTestCase {
    /// Run each appearance in a separate test invocation after the workflow sets
    /// the real simulator appearance. The test action language is zh-Hans / CN.
    @MainActor
    func testNavigationInLightAppearance() {
        verifyNavigation(appearance: .light, name: "light")
    }

    @MainActor
    func testNavigationInDarkAppearance() {
        verifyNavigation(appearance: .dark, name: "dark")
    }

    @MainActor
    private func verifyNavigation(appearance: XCUIDevice.Appearance, name: String) {
        continueAfterFailure = false
        let app = XCUIApplication()
        defer { app.terminate() }
        let destinations = [
            (title: "工作区", screen: "screen.workspace", image: "01-workspace"),
            (title: "文件", screen: "screen.files", image: "02-files"),
            (title: "证书", screen: "screen.certificates", image: "03-certificates"),
            (title: "设置", screen: "screen.settings", image: "04-settings"),
            (title: "软件源", screen: "screen.sources", image: "06-sources")
        ]

        app.terminate()
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 15), "SignDock must cold-launch into the foreground.")
        XCTAssertEqual(XCUIDevice.shared.appearance, appearance, "Configure this appearance before starting the test runner.")
        assertScreen("screen.workspace", title: "工作区", in: app)

        let tabBar = app.tabBars.firstMatch
        XCTAssertTrue(tabBar.waitForExistence(timeout: 10), "The iPhone tab bar must be visible.")
        // Check the rendered, left-to-right order in zh-Hans, independent of AX traversal order.
        var previousCenter = CGFloat.zero
        for destination in destinations {
            let button = tabBar.buttons[destination.title]
            XCTAssertTrue(button.waitForExistence(timeout: 5), destination.title)
            XCTAssertGreaterThan(button.frame.midX, previousCenter, destination.title)
            previousCenter = button.frame.midX
        }
        for destination in destinations {
            let tab = tabBar.buttons[destination.title]
            tap(tab)
            XCTAssertTrue(waitFor(tab, matching: "selected == true"), "The requested tab must become selected.")
            assertScreen(destination.screen, title: destination.title, in: app)
            if destination.screen == "screen.certificates" {
                for identifier in ["certificates.import-identity", "certificates.import-profile", "certificates.import-folder"] {
                    let action = app.buttons[identifier]
                    XCTAssertTrue(action.waitForExistence(timeout: 5))
                    XCTAssertTrue(action.isEnabled, "The simulator's real Keychain must allow certificate import.")
                }
            }
            capture("\(destination.image)-zh-Hans-\(name)", in: app, expectedAppearance: appearance)

            if destination.screen == "screen.certificates" {
                tap(app.buttons["certificates.developer-center"])
                assertScreen("screen.developer-center", title: "开发者管理", in: app)
                capture("11-developer-center-\(name)", in: app, expectedAppearance: appearance)
                tap(app.navigationBars["开发者管理"].buttons.element(boundBy: 0))
                assertScreen("screen.certificates", title: "证书", in: app)
            } else if destination.screen == "screen.sources" {
                XCTAssertFalse(app.keyboards.firstMatch.exists, "Sources must open directly without presenting a keyboard.")
                tap(app.buttons["action.add-source"])
                assertScreen("screen.add-source", title: "添加软件源", in: app)
                let navigation = app.navigationBars["添加软件源"]
                let add = navigation.buttons["添加"]
                XCTAssertTrue(add.waitForExistence(timeout: 5))
                XCTAssertFalse(add.isEnabled, "An empty source address must not start a network request.")
                capture("07-add-source-zh-Hans-\(name)", in: app, expectedAppearance: appearance)
                verifySourceSheetCanCloseAndReopen(in: app)
            } else if destination.screen == "screen.settings" {
                tap(app.buttons["settings.install-service"])
                assertScreen("screen.install-settings", title: "安装服务", in: app)
                XCTAssertTrue(app.textFields["install-settings.base-url"].waitForExistence(timeout: 5))
                XCTAssertTrue(app.secureTextFields["install-settings.access-token"].exists)
                capture("05-install-settings-zh-Hans-\(name)", in: app, expectedAppearance: appearance)
                tap(app.navigationBars["安装服务"].buttons.element(boundBy: 0))
                XCTAssertTrue(waitFor(app.navigationBars["安装服务"], matching: "exists == false"))
                assertScreen("screen.settings", title: "设置", in: app)
            }
        }
        tap(tabBar.buttons["工作区"])
        assertScreen("screen.workspace", title: "工作区", in: app)
    }

    @MainActor
    func testCertificateImport() {
        continueAfterFailure = false
        let app = XCUIApplication()
        defer { app.terminate() }
        app.launch()
        let name = XCUIDevice.shared.appearance == .dark ? "dark" : "light"
        tap(app.tabBars.firstMatch.buttons["证书"])
        assertScreen("screen.certificates", title: "证书", in: app)
        // The CI simulator contains only the throwaway pair created for this run.
        tap(app.buttons["certificates.import-folder"])
        XCTAssertTrue(app.buttons["certificate-folder.identity"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["certificate-folder.profile"].exists)
        capture("08-certificate-folder-\(name)", in: app)
        tap(app.buttons["certificate-folder.identity"])
        assertScreen("screen.certificate-import", title: "导入证书", in: app)
        tap(app.buttons["certificate-import.confirm"])
        XCTAssertTrue(waitFor(app.navigationBars["导入证书"], matching: "exists == false"))
        let identity = app.buttons["certificates.identity"].firstMatch
        XCTAssertTrue(identity.waitForExistence(timeout: 10))
        tap(app.buttons["certificates.import-folder"])
        tap(app.buttons["certificate-folder.profile"])
        assertScreen("screen.profile-details", title: "描述文件详情", in: app)
        tap(app.buttons["profile.capabilities"])
        assertScreen("screen.certificate-capabilities", title: "签名能力", in: app)
        XCTAssertTrue(app.staticTexts["development"].waitForExistence(timeout: 10))
        capture("09-profile-capabilities-\(name)", in: app)
        tap(app.navigationBars["签名能力"].buttons.element(boundBy: 0))
        tap(app.navigationBars["描述文件详情"].buttons.element(boundBy: 0))
        tap(identity)
        assertScreen("screen.certificate-details", title: "证书详情", in: app)
        let linked = app.buttons["certificate.linked-profile"].firstMatch
        XCTAssertTrue(linked.waitForExistence(timeout: 10))
        capture("10-linked-certificate-\(name)", in: app)
        tap(linked)
        XCTAssertTrue(app.staticTexts["development"].waitForExistence(timeout: 10))
        tap(app.navigationBars["签名能力"].buttons.element(boundBy: 0))
        tap(app.navigationBars["证书详情"].buttons.element(boundBy: 0))
        assertScreen("screen.certificates", title: "证书", in: app)
    }

    @MainActor
    func testPluginPackageFromFiles() {
        continueAfterFailure = false
        let app = XCUIApplication()
        defer { app.terminate() }
        app.launch()
        let files = UIDevice.current.userInterfaceIdiom == .pad ? app.buttons["文件"].firstMatch : app.tabBars.firstMatch.buttons["文件"]
        tap(files)
        tap(app.buttons["files.tools"])
        let ipa = app.staticTexts["Plugin-Fixture.ipa"].firstMatch
        XCTAssertTrue(ipa.waitForExistence(timeout: 10))
        ipa.press(forDuration: 1)
        tap(app.buttons["导入工作区"].firstMatch)
        assertScreen("screen.workspace", title: "工作区", in: app)
        let pluginRow = app.buttons["workspace.plugins"]
        for _ in 0..<8 where !pluginRow.isHittable { app.swipeUp() }
        XCTAssertTrue(waitFor(pluginRow, matching: "enabled == true && hittable == true"))

        tap(files)
        let zip = app.staticTexts["Plugins.zip"].firstMatch
        if !zip.exists { tap(app.buttons["files.tools"]) }
        XCTAssertTrue(zip.waitForExistence(timeout: 10))
        zip.press(forDuration: 1)
        tap(app.buttons["添加插件到当前项目"].firstMatch)
        assertScreen("screen.workspace", title: "工作区", in: app)
        for _ in 0..<8 where !pluginRow.isHittable { app.swipeUp() }
        XCTAssertTrue(waitFor(pluginRow, matching: "enabled == true && hittable == true"))
        tap(pluginRow)
        assertScreen("screen.project-libraries", title: "插件与动态库", in: app)
        XCTAssertTrue(app.buttons["project-libraries.import"].waitForExistence(timeout: 5))
        let enabled = app.switches["Fixture.bundle"].firstMatch
        for _ in 0..<5 where !enabled.isHittable { app.swipeUp() }
        XCTAssertTrue(enabled.waitForExistence(timeout: 5))
        XCTAssertEqual(enabled.value as? String, "1")
        capture("project-plugins", in: app)
        // SwiftUI exposes the full labeled row as a switch. Hit its trailing
        // control; the row's center only lands on the label on iOS 27.2.
        let offset = min(44, enabled.frame.width / 2)
        enabled.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5))
            .withOffset(CGVector(dx: -offset, dy: 0)).tap()
        XCTAssertTrue(waitFor(enabled, matching: "value == '0' OR value == 0"))
        capture("project-plugins-disabled", in: app)
    }

    @MainActor
    func testTabletNavigation() {
        continueAfterFailure = false
        let app = XCUIApplication()
        defer { app.terminate() }
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 15))
        assertScreen("screen.workspace", title: "工作区", in: app)
        capture("ipad-workspace", in: app, expectedAppearance: .light)
        // iPad can use a top tab bar or sidebar. Exercise the same destinations.
        for (title, identifier) in [("证书", "screen.certificates"), ("设置", "screen.settings"), ("软件源", "screen.sources"), ("工作区", "screen.workspace")] {
            tap(app.buttons[title].firstMatch)
            assertScreen(identifier, title: title, in: app)
            if identifier == "screen.certificates" { capture("ipad-certificates", in: app, expectedAppearance: .light) }
            if identifier == "screen.sources" {
                capture("ipad-sources", in: app, expectedAppearance: .light)
                tap(app.buttons["action.add-source"])
                assertScreen("screen.add-source", title: "添加软件源", in: app)
                dismissSourceSheet(in: app)
            }
        }
    }

    /// The workflow sets real maximum content_size before launching this runner.
    /// Reduce Transparency is changed in Settings and restored in teardown.
    @MainActor
    func testSystemReducedTransparencyAndMaximumText() async throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        let originalReduction = UIAccessibility.isReduceTransparencyEnabled

        // Teardown blocks restore transparency before terminating the apps.
        addTeardownBlock { @MainActor () async in
            app.terminate()
            settings.terminate()
        }
        try await requireSystemPreferences(contentSize: .accessibilityExtraExtraExtraLarge)

        // Check the real maximum text and contrast layout independently of the
        // Settings app. A Settings failure must still fail the overall test.
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 15))
        assertScreen("screen.workspace", title: "工作区", in: app)
        capture("ax-workspace-maximum-text-increased-contrast", in: app, expectedAppearance: .light)
        tap(app.tabBars.firstMatch.buttons["证书"])
        assertScreen("screen.certificates", title: "证书", in: app)
        capture("ax-certificates-maximum-text-increased-contrast", in: app, expectedAppearance: .light)
        tap(app.tabBars.firstMatch.buttons["软件源"])
        assertScreen("screen.sources", title: "软件源", in: app)
        capture("ax-sources-maximum-text-increased-contrast", in: app, expectedAppearance: .light)
        app.terminate()

        settings.launch()
        try openDisplayTextSettings(settings)
        let reduce = try settingsControl(reductionLabels, type: .switch, in: settings)
        addTeardownBlock { @MainActor in
            try self.openDisplayTextSettings(settings)
            let toggle = try self.settingsControl(self.reductionLabels, type: .switch, in: settings)
            try self.setSwitch(toggle, to: originalReduction, in: settings)
            try await self.requireSystemPreferences(reducedTransparency: originalReduction)
        }

        try setSwitch(reduce, to: true, in: settings)
        try await requireSystemPreferences(reducedTransparency: true, contentSize: .accessibilityExtraExtraExtraLarge)
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 15))
        try await requireSystemPreferences(reducedTransparency: true, contentSize: .accessibilityExtraExtraExtraLarge)
        let readback = XCTAttachment(string: "Runner UIKit readback: Reduce Transparency = \(UIAccessibility.isReduceTransparencyEnabled); content size = \(UIApplication.shared.preferredContentSizeCategory.rawValue). Review screenshots for SignDock's rendered result.")
        readback.name = "ax-system-preferences-readback"
        readback.lifetime = .keepAlways
        add(readback)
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
        capture("ax-sources-zh-Hans-maximum-text-reduced-transparency", in: app, expectedAppearance: .light)
        tap(app.buttons["action.add-source"])
        assertScreen("screen.add-source", title: "添加软件源", in: app)
        capture("ax-04-add-source-zh-Hans-maximum-text-reduced-transparency", in: app, expectedAppearance: .light)
        verifySourceSheetCanCloseAndReopen(in: app)
    }

    // Official English and simplified Chinese Settings labels; no language override.
    private let accessibilityLabels = ["Accessibility", "无障碍", "辅助功能"]
    private let displayTextLabels = ["Display & Text Size", "显示与文字大小"]
    private let reductionLabels = ["Reduce Transparency", "降低透明度"]

    private enum SettingsFailure: Error {
        case missingControl(String), unexpectedSwitchValue, preferenceNotApplied(String)
    }

    @MainActor
    private func openDisplayTextSettings(_ settings: XCUIApplication) throws {
        settings.activate()
        let displayBar = settings.navigationBars.matching(NSPredicate(format: "label IN %@ OR identifier IN %@", displayTextLabels as NSArray, displayTextLabels as NSArray)).firstMatch
        if displayBar.exists { return }
        let accessibilityBar = settings.navigationBars.matching(NSPredicate(format: "label IN %@ OR identifier IN %@", accessibilityLabels as NSArray, accessibilityLabels as NSArray)).firstMatch
        if !accessibilityBar.exists {
            try settingsControl(accessibilityLabels, type: .button, in: settings).tap()
        }
        // Settings can expose offscreen buttons with zero frames. Navigate
        // forward until a labeled button is hittable before using its geometry.
        let button = try settingsControl(displayTextLabels, type: .button, in: settings)
        let frame = button.frame
        let firstLine = CGPoint(x: frame.minX + frame.width * 0.6, y: frame.minY + frame.height * 0.25)
        let window = settings.windows.firstMatch.frame.insetBy(dx: 8, dy: 24)
        if !frame.isEmpty, firstLine.y > settings.navigationBars.firstMatch.frame.maxY,
           window.contains(firstLine) {
            button.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.25)).tap()
        } else {
            button.tap()
        }
        if displayBar.waitForExistence(timeout: 5) { return }
        // One tap may have only halted the scroll. Retry only on the same
        // screen, using the accessible row instead of its disabled chevron.
        let row = settings.cells["DISPLAY_AND_TEXT"]
        if accessibilityBar.exists, row.exists, row.isHittable {
            row.tap()
            if displayBar.waitForExistence(timeout: 5) { return }
        }
        capture("ax-settings-navigation-failure", in: settings)
        throw SettingsFailure.missingControl("Display & Text Size navigation")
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
    private func setSwitch(_ element: XCUIElement, to enabled: Bool, in settings: XCUIApplication) throws {
        if try switchValue(element) != enabled {
            // Settings exposes a label-wide switch as well as its visible trailing
            // control. Tapping the label's center did not toggle it on iOS 27.2.
            let row = settings.cells.matching(identifier: element.identifier).firstMatch
            let labeledFrame = element.frame
            let controls = row.exists ? row.switches.allElementsBoundByIndex : []
            let visibleSwitch = controls
                .filter { $0.isHittable && $0.frame.width < labeledFrame.width }
                .min { $0.frame.width < $1.frame.width }
            if let visibleSwitch {
                visibleSwitch.tap()
            } else {
                // The observed Settings AX frame includes the trailing switch.
                // Use that current element's bounds; do not retry blind taps.
                element.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
            }
        }
        let expected = enabled ? "value == '1' OR value == 1" : "value == '0' OR value == 0"
        guard waitFor(element, matching: expected) else {
            capture("ax-settings-switch-failure", in: settings)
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
    private func verifySourceSheetCanCloseAndReopen(in app: XCUIApplication) {
        dismissSourceSheet(in: app)
        let addSource = app.navigationBars["软件源"].buttons["action.add-source"]
        guard addSource.waitForExistence(timeout: 5), addSource.isEnabled else {
            capture("failure-source-reopen-control", in: app)
            XCTFail("The source navigation bar must contain an enabled Add Source button.")
            return
        }
        let frame = addSource.frame
        guard !frame.isEmpty, app.windows.firstMatch.frame.contains(frame) else {
            capture("failure-source-reopen-frame", in: app)
            XCTFail("The Add Source button must have a visible, on-screen frame.")
            return
        }
        if addSource.isHittable {
            addSource.tap()
        } else {
            // The recorded dark run showed a visible button with no modal, while
            // the broad AX query failed. Make one tap in this live scoped frame.
            addSource.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        guard app.navigationBars["添加软件源"].waitForExistence(timeout: 5) else {
            capture("failure-source-reopen", in: app)
            XCTFail("Add Source must reopen after cancellation.")
            return
        }
        assertScreen("screen.add-source", title: "添加软件源", in: app)
        dismissSourceSheet(in: app)
    }

    @MainActor
    private func dismissSourceSheet(in app: XCUIApplication) {
        let navigation = app.navigationBars["添加软件源"]
        tap(navigation.buttons["取消"])
        // Scope the disappearance query to the modal navigation bar, rather than
        // snapshotting every descendant of the disappearing SwiftUI Form.
        let dismissed = waitFor(navigation, matching: "exists == false")
        if !dismissed { capture("failure-add-source-dismissal", in: app) }
        XCTAssertTrue(dismissed, "Cancel must dismiss the Add Source sheet.")
        assertScreen("screen.sources", title: "软件源", in: app)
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
        // The getter proves the system setting, not the app's rendered colors.
        if let expectedAppearance {
            XCTAssertEqual(XCUIDevice.shared.appearance, expectedAppearance, "Device appearance changed before screenshot \(name).")
        }
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
