import XCTest

@MainActor final class MobileNavigationTests: XCTestCase {
    private func launch(sample: Bool = false) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        if sample { app.launchArguments.append("-PasteMemoNavigationFixture") }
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

    #if targetEnvironment(simulator)
    func testCopyAndOpenDetailAreSeparateActions() {
        let app = launch(sample: true)
        let copy = app.buttons["复制"].firstMatch
        XCTAssertTrue(copy.waitForExistence(timeout: 8))
        copy.tap()
        XCTAssertTrue(app.buttons["已复制"].waitForExistence(timeout: 1))
        XCTAssertFalse(app.navigationBars["文本"].exists)
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "Navigation sample", "Notes")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 3))
        row.tap()
        XCTAssertTrue(app.navigationBars["文本"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["编辑"].exists)
        let origin = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Notes")).firstMatch
        XCTAssertTrue(origin.exists)
        app.navigationBars.firstMatch.buttons.firstMatch.tap()
        XCTAssertTrue(row.waitForExistence(timeout: 4))
    }
    #endif

    func testSettingsAndBanner() {
        let app = launch()
        XCTAssertTrue(app.buttons["设置"].waitForExistence(timeout: 8))
        app.buttons["设置"].tap()
        XCTAssertTrue(app.buttons["settings.banner"].waitForExistence(timeout: 3))
        app.buttons["settings.banner"].tap()
        if app.navigationBars["配对电脑"].waitForExistence(timeout: 3) {
            let manual = app.buttons["输入配对码"]
            XCTAssertTrue(manual.exists)
            manual.tap()
            let connect = app.buttons["连接"]
            XCTAssertTrue(connect.waitForExistence(timeout: 3))
            XCTAssertFalse(connect.isEnabled)
            app.textFields.firstMatch.typeText("82017364")
            XCTAssertTrue(connect.isEnabled)
            app.navigationBars["配对电脑"].buttons["返回"].tap()
            XCTAssertTrue(manual.waitForExistence(timeout: 3))
        } else {
            XCTAssertTrue(app.navigationBars["切换设备"].exists)
        }
    }
}
