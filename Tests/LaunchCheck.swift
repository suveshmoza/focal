import AppKit
import Foundation

@main
struct LaunchCheck {
    static func main() async {
        guard CommandLine.arguments.count == 2 else {
            print("Pass the path to Focal.app.")
            exit(2)
        }
        let url = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        guard let bundle = Bundle(url: url), let id = bundle.bundleIdentifier else {
            print("Couldn’t read the app at \(url.path).")
            exit(1)
        }
        guard NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty else {
            print("Quit Focal to measure its next launch.")
            exit(1)
        }
        do {
            let start = ProcessInfo.processInfo.systemUptime
            let running = try await NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
            while !running.isFinishedLaunching && !running.isTerminated && ProcessInfo.processInfo.systemUptime - start < 20 {
                try await Task.sleep(nanoseconds: 2_000_000)
            }
            guard running.isFinishedLaunching else {
                print("Focal did not finish launching within 20 seconds.")
                exit(1)
            }
            let seconds = ProcessInfo.processInfo.systemUptime - start
            print(String(format: "Launch Services request to app launch completion: %.1f ms", seconds * 1000))
        } catch {
            print(error.localizedDescription)
            exit(1)
        }
    }
}
