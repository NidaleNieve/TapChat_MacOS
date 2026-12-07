import AppKit
import ImageIO

@MainActor
final class ScreenshotCapture {
    enum Mode {
        case window, area, display(CGRect)

        var arguments: [String] {
            switch self {
            case .window: return ["-i", "-w", "-o"]
            case .area: return ["-i", "-s"]
            case let .display(bounds):
                let rect = bounds.integral
                return ["-R\(Int(rect.minX)),\(Int(rect.minY)),\(Int(rect.width)),\(Int(rect.height))"]
            }
        }

        var isInteractive: Bool {
            if case .display = self { return false }
            return true
        }
    }

    enum Outcome {
        case image(CGImage)
        case cancelled
        case failed
        case permissionRequired
    }

    static let shared = ScreenshotCapture()
    private let executable: URL
    private var capture: Process?

    init(executable: URL = URL(fileURLWithPath: "/usr/sbin/screencapture")) {
        self.executable = executable
    }

    func take(_ mode: Mode, completion: @escaping (Outcome) -> Void) {
        guard capture == nil else { return }
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("TapChat-Screenshot-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
        } catch {
            completion(.failed)
            return
        }

        let output = folder.appendingPathComponent("Screenshot.png")
        let process = Process()
        let errors = Pipe()
        process.executableURL = executable
        process.arguments = ["-x", "-tpng"] + mode.arguments + [output.path]
        process.standardError = errors
        process.terminationHandler = { [weak self] done in
            let diagnostics = errors.fileHandleForReading.readDataToEndOfFile()
            let result = Self.result(at: output, status: done.terminationStatus,
                                     diagnostics: diagnostics, interactive: mode.isInteractive)
            try? FileManager.default.removeItem(at: folder)
            Task { @MainActor in
                guard let self, self.capture === done else { return }
                self.capture = nil
                completion(result)
            }
        }
        capture = process
        // A display capture is immediate. Let the attachment menu fade out first.
        DispatchQueue.main.asyncAfter(deadline: .now() + (mode.isInteractive ? 0 : 0.2)) { [weak self] in
            guard let self else {
                try? FileManager.default.removeItem(at: folder)
                return
            }
            do {
                try process.run()
            } catch {
                self.capture = nil
                try? FileManager.default.removeItem(at: folder)
                completion(.failed)
            }
        }
    }

    private nonisolated static func result(at url: URL, status: Int32, diagnostics: Data, interactive: Bool) -> Outcome {
        if status == 0, let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
           let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
               kCGImageSourceCreateThumbnailFromImageAlways: true,
               kCGImageSourceCreateThumbnailWithTransform: true,
               kCGImageSourceShouldCacheImmediately: true,
               kCGImageSourceThumbnailMaxPixelSize: Int(Attachments.maxImageSide),
           ] as CFDictionary) {
            return .image(image)
        }
        if interactive, diagnostics.isEmpty, !FileManager.default.fileExists(atPath: url.path) {
            return .cancelled
        }
        return CGPreflightScreenCaptureAccess() ? .failed : .permissionRequired
    }
}

@MainActor
enum ScreenshotPermissionGuide {
    private static let privacySettings = "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension"

    static func show() {
        let alert = makeAlert()
        alert.window.level = .modalPanel
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let screenRecording = URL(string: privacySettings + "?Privacy_ScreenCapture")!
        if !NSWorkspace.shared.open(screenRecording) {
            NSWorkspace.shared.open(URL(string: privacySettings)!)
        }
    }

    static func makeAlert() -> NSAlert {
        let alert = NSAlert()
        alert.messageText = "Allow TapChat to take screenshots"
        alert.informativeText = "In System Settings, go to Privacy & Security → Screen & System Audio Recording and turn on TapChat."
        alert.addButton(withTitle: "Open System Settings")
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        return alert
    }
}
