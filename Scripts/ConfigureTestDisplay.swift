import CoreGraphics
import Foundation

// The 1100 × 735 point UI fixture needs room for the menu bar, Dock, and its margin.
let minimumWidth = 1120
let minimumHeight = 820
let display = CGMainDisplayID()

func fitsFixture(_ mode: CGDisplayMode) -> Bool {
    mode.width >= minimumWidth && mode.height >= minimumHeight
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("error: \(message)\n".utf8))
    exit(1)
}

guard let current = CGDisplayCopyDisplayMode(display) else { fail("No active test display.") }
if !fitsFixture(current) {
    let modes = (CGDisplayCopyAllDisplayModes(display, nil) as? [CGDisplayMode] ?? [])
        .filter { $0.isUsableForDesktopGUI() && fitsFixture($0) }
        .sorted { $0.width * $0.height < $1.width * $1.height }
    guard let mode = modes.first, CGDisplaySetDisplayMode(display, mode, nil) == .success else {
        fail("Could not enlarge the \(current.width) × \(current.height) point test display to fit the UI fixture.")
    }
}
guard let configured = CGDisplayCopyDisplayMode(display), fitsFixture(configured) else {
    fail("The test display cannot fit the UI fixture.")
}
print("Test display: \(configured.width) × \(configured.height) points")
