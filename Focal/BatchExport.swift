import AppKit

enum BatchExport {
    enum Event: Sendable, Equatable {
        case starting(index: Int, filename: String)
        case finished(url: URL, saved: Int, failed: Int)
    }

    struct Report: Sendable {
        var saved = 0
        var cancelled = false
        var interrupted: String?
        var failed = 0
        var failures = [String]()
    }

    // Render one original at a time. Only progress updates cross to the main actor.
    static func run(_ targets: [PhotoActionTarget], to folder: URL, format: ExportFormat, options: ExportOptions,
                    progress: @MainActor @Sendable (Event) -> Void = { _ in }) async -> Report {
        let destination = ScopedAccess(folder)
        defer { withExtendedLifetime((targets, destination)) {} }
        var report = Report()
        let directory = folder.resolvingSymlinksInPath()
        // Even a missing input must stay reserved. On a case-insensitive
        // volume, creating Lake.jpg could also populate a missing LAKE.JPG.
        let caseSensitive = (try? directory.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
            .volumeSupportsCaseSensitiveNames) == true
        func key(_ url: URL) -> String {
            let path = url.path
            return caseSensitive ? path : path.folding(options: .caseInsensitive, locale: nil)
        }
        let originals = Set(targets.lazy.map { key($0.url) })
        var nextNumber = [String: Int]()
        for (index, target) in targets.enumerated() {
            do {
                try Task.checkCancellation()
                await progress(.starting(index: index, filename: target.url.lastPathComponent))
                let stem = target.url.deletingPathExtension().lastPathComponent
                var number = nextNumber[stem] ?? 1
                while true {
                    try Task.checkCancellation()
                    let suffix = (number == 1 ? "" : " \(number)") + "." + format.rawValue
                    var name = stem
                    while name.utf8.count + suffix.utf8.count > NAME_MAX { name.removeLast() }
                    let output = directory.appendingPathComponent((name.isEmpty ? "Photo" : name) + suffix,
                                                                  isDirectory: false)
                    number += 1
                    // Skip known collisions before decoding. The final move is also exclusive.
                    if originals.contains(key(output)) || FileManager.default.fileExists(atPath: output.path) { continue }
                    do {
                        try await ImagePipeline.shared.export(url: target.url, edit: target.edit, to: output,
                                                              options: options, replaceExisting: false,
                                                              frameIndex: target.frameIndex == nil ? nil : 0,
                                                              source: target.requiredSource())
                        break
                    } catch CocoaError.fileWriteFileExists { continue }
                }
                nextNumber[stem] = number
                report.saved += 1
            } catch is CancellationError {
                report.cancelled = true
                break
            } catch {
                report.failed += 1
                // Bound the text AppKit lays out if a whole source drive goes offline.
                if report.failures.count < 50 {
                    report.failures.append("\(target.url.path) — \(error.localizedDescription)")
                }
                if outOfSpace(error, at: directory) {
                    report.interrupted = "The destination is out of space."
                } else if !FileManager.default.isWritableFile(atPath: directory.path) {
                    report.interrupted = "The destination folder is no longer writable. Check its permissions or reconnect the drive."
                }
            }
            await progress(.finished(url: target.url, saved: report.saved, failed: report.failed))
            if report.interrupted != nil { break }
        }
        return report
    }

    static func outOfSpace(_ error: Error, at directory: URL) -> Bool {
        if case CocoaError.fileWriteOutOfSpace = error { return true }
        let failure = error as NSError
        if failure.domain == NSPOSIXErrorDomain && failure.code == Int(ENOSPC) { return true }
        if let cause = failure.userInfo[NSUnderlyingErrorKey] as? NSError {
            return outOfSpace(cause, at: directory)
        }
        // Image I/O may fail at finalization without returning the filesystem error.
        guard case ImagePipeline.Failure.writing = error else { return false }
        let values = try? directory.resourceValues(forKeys: [.volumeAvailableCapacityKey])
        return values?.volumeAvailableCapacity == 0
    }

    @MainActor
    static func configure(_ panel: NSOpenPanel, count: Int, preferences: UserDefaults) -> ExportAccessory {
        let accessory = ExportAccessory(panel: panel, preferences: preferences)
        panel.title = "Export \(count.formatted()) Photos"
        panel.prompt = "Export"
        panel.message = "Choose a folder for \(count.formatted()) photos. Focal adds a number if a filename is taken."
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.accessoryView = accessory.view
        panel.isAccessoryViewDisclosed = true
        return accessory
    }

    @MainActor
    static func present(_ targets: [PhotoActionTarget], model: Workspace) async {
        guard let window = model.hostWindow, window.attachedSheet == nil else { return }
        let panel = NSOpenPanel()
        let count = targets.count
        let accessory = configure(panel, count: count, preferences: model.preferences)
        if targets.contains(where: { $0.frameIndex != nil }) {
            panel.message += " Animated images export as stills of their first frame."
        }
        guard await panel.beginSheetModal(for: window) == .OK, let folder = panel.url,
              let options = accessory.acceptOptions() else { return }
        let format = accessory.selectedFormat
        let alert = NSAlert()
        alert.messageText = "Exporting \(count.formatted()) Photos"
        alert.informativeText = "Completed copies will stay in “\(folder.lastPathComponent)” if you cancel."
        let bar = NSProgressIndicator()
        bar.isIndeterminate = false
        bar.maxValue = Double(count)
        bar.setAccessibilityLabel("Export progress")
        let name = NSTextField(labelWithString: "")
        name.lineBreakMode = .byTruncatingMiddle
        name.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        name.textColor = .secondaryLabelColor
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let status = NSStackView(views: [bar, name])
        status.orientation = .vertical
        status.alignment = .leading
        bar.widthAnchor.constraint(equalToConstant: 320).isActive = true
        name.widthAnchor.constraint(equalTo: bar.widthAnchor).isActive = true
        status.setFrameSize(status.fittingSize)
        alert.accessoryView = status
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        let job: Task<Report, Never>
        do {
            job = try await model.startBatch(targets, to: folder, format: format, options: options) { event in
                switch event {
                case .starting(let index, let filename):
                    name.stringValue = "\((index + 1).formatted()) of \(count.formatted()) · \(filename)"
                case .finished(_, let saved, let failed):
                    bar.doubleValue = Double(saved + failed)
                }
            }
        } catch {
            model.message("Couldn’t Export Photos", error.localizedDescription)
            return
        }
        alert.beginSheetModal(for: window) { _ in job.cancel() }
        let report = await job.value
        if alert.window.sheetParent === window { window.endSheet(alert.window) }
        guard window.isVisible, !report.failures.isEmpty else { return }
        let summary = NSAlert()
        summary.messageText = "Exported \(report.saved.formatted()) of \(count.formatted()) Photos"
        if let reason = report.interrupted {
            summary.informativeText = reason
        } else {
            let details = report.failed > report.failures.count
                ? "Showing the first \(report.failures.count) of \(report.failed.formatted()) errors."
                : "These photos couldn’t be exported."
            summary.informativeText = (report.cancelled ? "Export canceled. " : "") + details
        }
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 380, height: 130))
        scroll.hasVerticalScroller = true
        let text = NSTextView(frame: scroll.bounds)
        text.isEditable = false
        text.string = report.failures.joined(separator: "\n\n")
        scroll.documentView = text
        summary.accessoryView = scroll
        summary.addButton(withTitle: "OK")
        await summary.beginSheetModal(for: window)
    }
}
