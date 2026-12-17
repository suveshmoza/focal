import XCTest

final class AccessibilityTests: FocalCase {
    private func audit(_ scene: String) throws {
        // Keep all native observations for review. System controls, filenames,
        // vibrancy and SwiftUI hosting groups can produce OS-dependent advice.
        // Gate on hit regions and the explicit interaction contracts below.
        var notes: [String] = []
        try app.performAccessibilityAudit { issue in
            guard issue.auditType != .hitRegion else { return false }
            notes.append("\(issue.compactDescription) — \(issue.detailedDescription)")
            return true
        }
        print("Accessibility: \(scene), \(notes.count) advisory findings")
        let report = XCTAttachment(string: notes.joined(separator: "\n"))
        report.name = "Accessibility review — \(scene)"
        report.lifetime = .keepAlways
        add(report)
    }

    func testWelcome() throws {
        launch("welcome", compact: true)
        for (id, label) in [("welcome.choose", "Choose Folders…"), ("welcome.open", "Open Files…")] {
            let button = window.buttons[id]
            ready(button)
            XCTAssertEqual(button.label, label)
            XCTAssertTrue(button.isEnabled)
        }
        try audit("Welcome")
    }

    func testLibraryAndViewer() throws {
        launch()
        ready(window.buttons["Bay 2.png"])
        ready(window.sliders.matching(NSPredicate(format: "label BEGINSWITH 'Thumbnail size'")).firstMatch)
        try audit("Library")
        open()
        ready(window.toolbars.buttons["Show Info"])
        ready(window.toolbars.buttons["Next Photo"])
        XCTAssertTrue(edit.isEnabled)
        try audit("Viewer")
        command("i")
        ready(window.buttons["Close Info"])
        ready(window.toolbars.buttons["Hide Info"])
        try audit("Info")
    }

    func testEditor() throws {
        launch()
        open()
        command("e")
        ready(window.textFields["Exposure value"])
        ready(window.toolbars.buttons["Done"])
        try audit("Editor")
        command("k")
        ready(window.buttons["Apply Crop"])
        ready(window.buttons["Discard Crop"])
        try audit("Crop")
    }
}
