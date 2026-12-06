import XCTest

final class AppUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    private func require(_ element: XCUIElement, in app: XCUIApplication, timeout: TimeInterval = 10, file: StaticString = #filePath, line: UInt = #line) {
        if !element.waitForExistence(timeout: timeout) {
            print("UI TREE >>>\n\(app.debugDescription)\n<<< UI TREE")
            XCTFail("Missing element: \(element)", file: file, line: line)
        }
    }

    func testOnboardingFlow() {
        let app = XCUIApplication()
        app.launchArguments = ["-uiTesting"]
        app.launch()
        let next = app.buttons["onboarding.continue"]
        require(next, in: app)
        for _ in 0..<4 { next.tap() }
        require(app.buttons["card.connection"], in: app)
    }

    func testMainScreens() {
        let app = XCUIApplication()
        app.launchArguments = ["-uiTesting", "-skipOnboarding"]
        app.launch()

        require(app.buttons["card.connection"], in: app)

        // Device picker
        app.buttons["card.connection"].tap()
        XCTAssertTrue(app.buttons["link.troubleshoot"].waitForExistence(timeout: 5))
        app.buttons["link.troubleshoot"].tap()
        XCTAssertTrue(app.navigationBars.firstMatch.waitForExistence(timeout: 5))
        app.swipeDown(velocity: .fast)
        app.swipeDown(velocity: .fast)

        // Mirroring screen
        let mirrorTile = app.buttons["tile.mirror"]
        if mirrorTile.waitForExistence(timeout: 5) {
            mirrorTile.tap()
            XCTAssertTrue(app.buttons["button.mirror"].waitForExistence(timeout: 5))
            app.navigationBars.buttons.element(boundBy: 0).tap()
        }

        // Photos and videos
        XCTAssertTrue(app.buttons["tile.photos"].waitForExistence(timeout: 5))
        app.buttons["tile.photos"].tap()
        XCTAssertTrue(app.buttons["button.choosePhotos"].waitForExistence(timeout: 5))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.buttons["tile.videos"].tap()
        XCTAssertTrue(app.buttons["button.chooseVideo"].waitForExistence(timeout: 5))
        app.navigationBars.buttons.element(boundBy: 0).tap()

        // More features
        for (tile, element) in [("tile.camera", "button.camera"), ("tile.documents", "button.chooseDocument"),
                                ("tile.music", "button.addSongs"), ("tile.party", "button.party"),
                                ("tile.frame", "button.frame")] {
            let button = app.buttons[tile]
            var tries = 0
            while !button.isHittable && tries < 4 { app.swipeUp(); tries += 1 }
            require(button, in: app)
            button.tap()
            require(app.buttons[element], in: app)
            app.navigationBars.buttons.element(boundBy: 0).tap()
        }
        let remoteTile = app.buttons["tile.remote"]
        require(remoteTile, in: app)
        remoteTile.tap()
        XCTAssertTrue(app.navigationBars.firstMatch.waitForExistence(timeout: 5))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        let browserTile = app.buttons["tile.browser"]
        var up = 0
        while !browserTile.isHittable && up < 4 { app.swipeDown(); up += 1 }
        browserTile.tap()
        XCTAssertTrue(app.textFields.firstMatch.waitForExistence(timeout: 5))
        app.navigationBars.buttons.element(boundBy: 0).tap()

        // Tabs
        app.tabBars.buttons.element(boundBy: 1).tap()
        XCTAssertTrue(app.navigationBars.element(boundBy: 0).waitForExistence(timeout: 5))
        app.tabBars.buttons.element(boundBy: 2).tap()
        XCTAssertTrue(app.switches.firstMatch.waitForExistence(timeout: 5))
    }
}
