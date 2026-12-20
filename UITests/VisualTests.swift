import XCTest

final class VisualTests: FocalCase {
    func testLight() throws { try tour(dark: false) }
    func testDark() throws { try tour(dark: true) }

    private func tour(dark: Bool) throws {
        let appearance = dark ? "dark" : "light"
        func capture(_ name: String) throws {
            XCTAssertEqual(app.state, .runningForeground)
            // Capture only the test window, never the desktop. Wait for the
            // compositor to settle after the accessibility tree becomes ready.
            var shot = window.screenshot()
            for _ in 0..<8 {
                Thread.sleep(forTimeInterval: 0.2)
                let next = window.screenshot()
                if next.pngRepresentation == shot.pngRepresentation { break }
                shot = next
            }
            let attachment = XCTAttachment(screenshot: shot)
            attachment.name = "focal-\(appearance)-\(name)"
            attachment.lifetime = .keepAlways
            add(attachment)
        }

        launch("welcome", dark: dark, compact: true)
        ready(window.buttons["welcome.choose"])
        try capture("welcome")

        launch(dark: dark)
        ready(window.buttons["Reef.png"])
        try capture("library")
        open()
        // The reference images use Zoom to Fit. testOpeningZoom covers
        // the default actual-size limit for this small fixture separately.
        command("0")
        let zoom = window.toolbars.sliders["Photo zoom"]
        wait("Expected Zoom to Fit before capturing the viewer") { zoom.value as? String == "Fit" }
        try capture("viewer")
        command("s", modifiers: [.command, .option])
        ready(window.collectionViews["Filmstrip"])
        try capture("filmstrip")
        command("e")
        ready(window.staticTexts["Exposure"])
        try capture("editor")
        command("k")
        ready(window.buttons["Apply Crop"])
        try capture("crop")
    }
}
