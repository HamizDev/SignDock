import XCTest

final class SignDockUITests: XCTestCase {
    /// Run on an iPhone with the test action language zh-Hans and region CN.
    /// The workflow may separately configure real simulator accessibility settings.
    /// This test never overrides Dynamic Type or Reduce Transparency in the app.
    @MainActor
    func testColdLaunchAndNavigationInLightAndDark() {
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
            device.appearance = appearance.value
            app.launch()
            XCTAssertTrue(app.wait(for: .runningForeground, timeout: 15), "SignDock must cold-launch into the foreground.")
            assertScreen("screen.workspace", title: "工作区", in: app)

            let tabBar = app.tabBars.firstMatch
            XCTAssertTrue(tabBar.waitForExistence(timeout: 10), "The iPhone tab bar must be visible.")
            for destination in destinations {
                let tab = tabBar.buttons[destination.title]
                tap(tab)
                XCTAssertTrue(waitFor(tab, matching: "selected == true"), "The requested tab must become selected.")
                assertScreen(destination.screen, title: destination.title, in: app)
                capture("\(destination.image)-zh-Hans-\(appearance.name)", in: app)

                if destination.screen == "screen.sources" {
                    tap(app.buttons["action.add-source"])
                    assertScreen("screen.add-source", title: "添加软件源", in: app)
                    let navigation = app.navigationBars["添加软件源"]
                    let add = navigation.buttons["添加"]
                    XCTAssertTrue(add.waitForExistence(timeout: 5))
                    XCTAssertFalse(add.isEnabled, "An empty source address must not start a network request.")
                    capture("05-add-source-zh-Hans-\(appearance.name)", in: app)
                    tap(navigation.buttons["取消"])
                    XCTAssertTrue(waitFor(screen("screen.add-source", in: app), matching: "exists == false"))
                    assertScreen("screen.sources", title: "软件源", in: app)
                } else if destination.screen == "screen.settings" {
                    tap(app.buttons["settings.install-service"])
                    assertScreen("screen.install-settings", title: "安装服务", in: app)
                    XCTAssertTrue(app.textFields["install-settings.base-url"].waitForExistence(timeout: 5))
                    XCTAssertTrue(app.secureTextFields["install-settings.access-token"].exists)
                    capture("07-install-settings-zh-Hans-\(appearance.name)", in: app)
                    tap(app.buttons["install-settings.close"])
                    XCTAssertTrue(waitFor(screen("screen.install-settings", in: app), matching: "exists == false"))
                    assertScreen("screen.settings", title: "设置", in: app)
                }
            }
        }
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
    private func capture(_ name: String, in app: XCUIApplication) {
        // Keep passing-run screenshots in the xcresult bundle for visual review.
        // https://developer.apple.com/documentation/xctest/adding-attachments-to-tests-activities-and-issues
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
