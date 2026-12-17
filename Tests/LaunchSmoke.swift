import AppKit

@main @MainActor
enum LaunchSmoke {
    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    private static var now: Double { ProcessInfo.processInfo.systemUptime }
    private static let files = FileManager.default

    static func main() async {
        guard CommandLine.arguments == [CommandLine.arguments[0], "--run"] else {
            print("Pass --run from the repository root to time three private launches.")
            exit(2)
        }
        do { try await run() }
        catch { fputs("Launch smoke: \(error.localizedDescription)\n", stderr); exit(1) }
    }

    private static func run() async throws {
        let root = URL(fileURLWithPath: files.currentDirectoryPath, isDirectory: true).resolvingSymlinksInPath()
        let original = root.appendingPathComponent("dist/Focal.app", isDirectory: true)
        let suffix = UUID().uuidString.lowercased()
        let identifier = "dev.focaltesting.launchsmoke"
        guard NSRunningApplication.runningApplications(withBundleIdentifier: identifier).isEmpty else {
            throw Failure("A launch test is already running.")
        }
        let work = root.appendingPathComponent(".build/launch-smoke-" + suffix, isDirectory: true)
        try files.createDirectory(at: work, withIntermediateDirectories: false)
        defer {
            if NSRunningApplication.runningApplications(withBundleIdentifier: identifier).isEmpty {
                try? files.removeItem(at: work)
            } else {
                print("Retaining the test copy while its process is still active: \(work.path)")
            }
        }
        let app = work.appendingPathComponent("Focal Launch Smoke.app", isDirectory: true)
        let info = app.appendingPathComponent("Contents/Info.plist")
        let entitlements = work.appendingPathComponent("Original.entitlements")
        try tool("/usr/bin/codesign", ["--verify", "--deep", "--strict", original.path])
        let signed = try tool("/usr/bin/codesign", ["-d", "--entitlements", "-", "--xml", original.path])
        let permissions = try PropertyListSerialization.propertyList(from: signed, format: nil) as? NSDictionary
        let configured = try Data(contentsOf: root.appendingPathComponent("Config/Focal.entitlements"))
        guard let expected = try PropertyListSerialization.propertyList(from: configured, format: nil) as? NSDictionary,
              expected["com.apple.security.app-sandbox"] as? Bool == true, permissions == expected else {
            throw Failure("Unexpected Release entitlements. No app was launched.")
        }
        try signed.write(to: entitlements)
        try tool("/usr/bin/ditto", [original.path, app.path])
        guard var metadata = try PropertyListSerialization.propertyList(from: Data(contentsOf: info), format: nil) as? [String: Any],
              metadata["CFBundleIdentifier"] as? String == "app.focal.viewer",
              metadata["CFBundleExecutable"] as? String == "Focal" else { throw Failure("Unexpected Release app.") }
        metadata["CFBundleIdentifier"] = identifier
        metadata["CFBundleDisplayName"] = "Focal Launch Smoke"
        metadata["CFBundleName"] = "Focal Launch Smoke"
        for key in ["CFBundleDocumentTypes", "CFBundleURLTypes", "UTImportedTypeDeclarations", "UTExportedTypeDeclarations", "NSServices"] {
            metadata.removeValue(forKey: key)
        }
        try PropertyListSerialization.data(fromPropertyList: metadata, format: .binary, options: 0).write(to: info, options: .atomic)
        try tool("/usr/bin/codesign", ["--force", "--sign", "-", "--options", "runtime", "--identifier", identifier,
                                      "--entitlements", entitlements.path, app.path])
        try tool("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path])
        let resigned = try tool("/usr/bin/codesign", ["-d", "--entitlements", "-", "--xml", app.path])
        guard try PropertyListSerialization.propertyList(from: resigned, format: nil) as? NSDictionary == permissions else {
            throw Failure("Re-signing changed the sandbox permissions.")
        }
        print("Isolated Release launch smoke, empty catalog, test ID \(identifier)")
        var samples = [(Double, Double)]()
        for index in 1...3 {
            let sample = try await measure(app, identifier)
            samples.append(sample)
            print(String(format: "Launch %d: finished %.1f ms, first onscreen layer-zero window %.1f ms", index, sample.0, sample.1))
            if index < 3 { try await Task.sleep(for: .milliseconds(400)) }
        }
        print(String(format: "Median: finished %.1f ms, first window %.1f ms", samples.map(\.0).sorted()[1], samples.map(\.1).sorted()[1]))
    }

    @discardableResult
    private static func tool(_ executable: String, _ arguments: [String]) throws -> Data {
        let task = Process()
        let pipe = Pipe()
        task.executableURL = URL(fileURLWithPath: executable)
        task.arguments = arguments
        task.standardOutput = pipe
        try task.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        guard task.terminationStatus == 0 else { throw Failure("\(executable) exited with status \(task.terminationStatus).") }
        return data
    }

    private static func measure(_ app: URL, _ identifier: String) async throws -> (Double, Double) {
        func matches(_ process: NSRunningApplication) -> Bool {
            process.bundleIdentifier == identifier &&
                process.bundleURL?.resolvingSymlinksInPath().path == app.path &&
                process.executableURL?.resolvingSymlinksInPath().path == app.appendingPathComponent("Contents/MacOS/Focal").path
        }
        guard NSRunningApplication.runningApplications(withBundleIdentifier: identifier).isEmpty else {
            throw Failure("A process already uses this test ID.")
        }
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        config.addsToRecentItems = false
        config.promptsUserIfNeeded = false
        let workspace = NSWorkspace.shared
        let start = now
        let launch = Task { try await workspace.openApplication(at: app, configuration: config) }
        var observed: NSRunningApplication?
        var finished: Double?
        var visible: Double?
        // Observe launch and window independently, including before the
        // Launch Services completion handler returns its process.
        while now - start < 20 {
            if observed == nil {
                observed = NSRunningApplication.runningApplications(withBundleIdentifier: identifier).first(where: matches)
            }
            if let observed {
                if observed.isTerminated { break }
                if finished == nil && observed.isFinishedLaunching { finished = (now - start) * 1_000 }
                if visible == nil && hasWindow(pid: observed.processIdentifier) { visible = (now - start) * 1_000 }
                if finished != nil && visible != nil { break }
            }
            try await Task.sleep(for: .milliseconds(5))
        }
        let launched = try await launch.value
        guard matches(launched), !launched.isTerminated, launched.processIdentifier > 0 else {
            throw Failure("Unexpected launch identity or early exit. No termination requested.")
        }
        guard launched.terminate() else { throw Failure("The private app refused normal termination.") }
        let deadline = now + 10
        while !launched.isTerminated && now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        guard launched.isTerminated else { throw Failure("The private app did not exit normally.") }
        guard observed?.processIdentifier == launched.processIdentifier, let finished, let visible else {
            throw Failure("Launch completion and an onscreen window were not both observed within 20 seconds.")
        }
        return (finished, visible)
    }

    private static func hasWindow(pid: pid_t) -> Bool {
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return false }
        return windows.contains {
            guard $0[kCGWindowOwnerPID as String] as? pid_t == pid,
                  $0[kCGWindowLayer as String] as? Int == 0,
                  let bounds = $0[kCGWindowBounds as String] as? [String: NSNumber] else { return false }
            return (bounds["Width"]?.doubleValue ?? 0) >= 600 && (bounds["Height"]?.doubleValue ?? 0) >= 380
        }
    }
}
