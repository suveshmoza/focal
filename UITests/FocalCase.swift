import XCTest

@MainActor
class FocalCase: XCTestCase {
    var app: XCUIApplication!
    var window: XCUIElement { app.windows.firstMatch }
    var edit: XCUIElement { window.toolbars.buttons["Edit"] }

    func launch(_ scene: String = "library", dark: Bool = false, compact: Bool = false, resume: Bool = false) {
        // Protect the real library even when the scheme configuration is overridden.
        #if FOCAL_UI_TESTS
        continueAfterFailure = false
        app?.terminate()
        app = XCUIApplication()
        app.launchEnvironment = [
            "FOCAL_SCENE": scene, "FOCAL_APPEARANCE": dark ? "dark" : "light",
            "FOCAL_COMPACT": compact ? "1" : "0", "FOCAL_RESUME": resume ? "1" : "0"
        ]
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        ready(window)
        // During a relaunch AppKit may briefly reactivate the previous app.
        if app.state != .runningForeground { app.activate() }
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 5))
        #else
        fatalError("Use the FocalUITests scheme and UITesting configuration.")
        #endif
    }

    override func tearDown() async throws {
        app?.terminate()
        app = nil
        try await super.tearDown()
    }

    func ready(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.exists || element.waitForExistence(timeout: 6), "Missing \(element)", file: file, line: line)
    }

    func wait(_ message: String, file: StaticString = #filePath, line: UInt = #line,
              until condition: @escaping () -> Bool) {
        if condition() { return }
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in condition() }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 8), .completed, message, file: file, line: line)
    }

    func open(_ name: String = "Bay 2.png") {
        let tile = window.buttons[name]
        ready(tile)
        if app.state != .runningForeground { app.activate() }
        tile.doubleClick()
        ready(window.toolbars.buttons["Back to Library"])
        if name.hasSuffix(".png") {
            wait("Preview not ready") { self.edit.isEnabled }
        }
    }

    func command(_ key: String, modifiers: XCUIElement.KeyModifierFlags = .command) {
        app.typeKey(key, modifierFlags: modifiers)
    }

    func menu(_ name: String, _ title: String) {
        app.menuBarItems[name].click()
        let item = app.menuItems[title]
        ready(item)
        item.click()
    }
}
