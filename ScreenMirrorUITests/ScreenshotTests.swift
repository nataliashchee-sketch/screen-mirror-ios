import XCTest

/// Takes the App Store screenshots. Runs only when SCREENSHOT_DIR is set
/// (the "App Store screenshots" workflow sets it), so normal test runs skip it.
final class ScreenshotTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = true
    }

    func testAppStoreScreenshots() throws {
        let env = ProcessInfo.processInfo.environment
        guard let dir = env["SCREENSHOT_DIR"], !dir.isEmpty else {
            throw XCTSkip("Screenshots are taken only by the screenshots workflow.")
        }
        let language = env["SCREENSHOT_LANG"] ?? "en"
        let prefix = env["SCREENSHOT_PREFIX"] ?? "iphone"
        let locale = ["en": "en_US", "uk": "uk_UA", "ru": "ru_RU"][language] ?? "en_US"

        let app = XCUIApplication()
        app.launchArguments = ["-uiTesting", "-skipOnboarding", "-screenshots",
                               "-AppleLanguages", "(\(language))", "-AppleLocale", locale]
        app.launch()

        func shot(_ number: Int) {
            sleep(2)
            let data = XCUIScreen.main.screenshot().pngRepresentation
            let url = URL(fileURLWithPath: dir).appendingPathComponent("\(language)/\(prefix)-\(number).png")
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url)
        }
        func back() {
            let button = app.navigationBars.buttons.element(boundBy: 0)
            if button.waitForExistence(timeout: 3) { button.tap() }
            sleep(1)
        }
        func open(_ id: String) -> Bool {
            let tile = app.buttons[id]
            for _ in 0..<4 where !tile.isHittable { app.swipeUp() }
            guard tile.waitForExistence(timeout: 5) else { return false }
            tile.tap()
            return true
        }

        XCTAssertTrue(app.buttons["card.connection"].waitForExistence(timeout: 15))
        shot(1)

        if open("tile.remote") { shot(2); back() }
        app.swipeDown(); app.swipeDown()
        if open("tile.music") { shot(3); back() }
        app.swipeDown(); app.swipeDown()
        if open("tile.radio") { sleep(4); shot(4); back() }
        if open("tile.slideshow") { shot(5); back() }
        if open("tile.party") { sleep(2); shot(6); back() }
    }
}
