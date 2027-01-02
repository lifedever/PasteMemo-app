import XCTest

@MainActor final class MobileNavigationTests: XCTestCase {
    private func launch() -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        return app
    }

    func testSystemTabsAllowDraggingInBothDirections() {
        let app = launch()
        let tabs = app.tabBars.firstMatch
        XCTAssertTrue(tabs.waitForExistence(timeout: 8))
        let history = tabs.buttons["记录"]
        let pinned = tabs.buttons["置顶"]
        XCTAssertTrue(history.isSelected)
        let middle = CGVector(dx: 0.5, dy: 0.5)
        history.coordinate(withNormalizedOffset: middle).press(forDuration: 0.35,
            thenDragTo: pinned.coordinate(withNormalizedOffset: middle), withVelocity: .slow, thenHoldForDuration: 0.35)
        XCTAssertTrue(pinned.isSelected)
        pinned.coordinate(withNormalizedOffset: middle).press(forDuration: 0.35,
            thenDragTo: history.coordinate(withNormalizedOffset: middle), withVelocity: .slow, thenHoldForDuration: 0.35)
        XCTAssertTrue(history.isSelected)
        tabs.buttons["传输"].tap()
        XCTAssertTrue(app.buttons["发送文件"].waitForExistence(timeout: 3))
        history.tap()
        XCTAssertTrue(app.buttons["设置"].waitForExistence(timeout: 3))
    }

    func testSettingsAndBanner() {
        let app = launch()
        XCTAssertTrue(app.buttons["设置"].waitForExistence(timeout: 8))
        app.buttons["设置"].tap()
        XCTAssertTrue(app.buttons["settings.banner"].waitForExistence(timeout: 3))
        app.buttons["settings.banner"].tap()
        XCTAssertTrue(app.navigationBars["配对电脑"].waitForExistence(timeout: 3)
                      || app.navigationBars["切换设备"].exists)
    }
}
