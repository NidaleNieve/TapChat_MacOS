import Foundation
import Testing
@testable import TapChat

@MainActor
struct RunResourceTests {
    private final class Owner {
        var watchdog: Watchdog?
        func start() { watchdog = Watchdog(seconds: 180) { self.watchdog?.stop() } }
    }

    @Test func stoppedWatchdogReleasesRequestImmediately() {
        weak var previous: Owner?
        do {
            let owner = Owner()
            owner.start()
            previous = owner
            for _ in 0..<10_000 { owner.watchdog?.kick() }
            owner.watchdog?.stop()
        }
        #expect(previous == nil)
    }

    @Test func allApprovalsPauseTimeoutDespiteProviderActivity() async throws {
        var fired = 0
        let timer = Watchdog(seconds: 0.025) { fired += 1 }
        timer.waitForApproval()
        timer.waitForApproval()
        timer.kick()
        timer.approvalAnswered()
        timer.kick()
        try await Task.sleep(for: .milliseconds(90))
        #expect(fired == 0)
        timer.approvalAnswered()
        for _ in 0..<100 where fired == 0 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(fired == 1)
        timer.kick()
        try await Task.sleep(for: .milliseconds(60))
        #expect(fired == 1)
    }

    @Test func pdfToolRootExcludesDraftsAndTranscript() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: dir) }
        for name in ["chat.json", "removed.png", "selected.pdf"] {
            try Data(name.utf8).write(to: dir.appendingPathComponent(name))
        }
        let pdf = Attachment(name: "selected.pdf", kind: .file, path: dir.appendingPathComponent("selected.pdf").path)
        let request = RunRequest(model: "test", webSearch: false, history: [],
                                 question: Message(role: .user, text: "Read it", attachments: [pdf]), background: true)
        let files = RequestPDFs(request)
        #expect(files.readableDirs.isEmpty)
        files.stage(pdf)
        let root = try #require(files.directory)
        defer { files.clear() }
        #expect(files.readableDirs == [root.path])
        #expect(try fm.contentsOfDirectory(atPath: root.path).count == 1)
        let copy = try #require(files.paths[pdf.path])
        #expect(try Data(contentsOf: URL(fileURLWithPath: copy)) == Data("selected.pdf".utf8))
        for part in promptParts(request, pdfs: files) {
            if case .text(let text) = part {
                #expect(text.contains(copy))
                #expect(!text.contains(dir.path))
            }
        }
        files.clear()
        #expect(!fm.fileExists(atPath: root.path))
        #expect(fm.fileExists(atPath: pdf.path))
    }
}
