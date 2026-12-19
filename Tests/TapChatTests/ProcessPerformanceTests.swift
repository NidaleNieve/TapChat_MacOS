import Foundation
import Testing
@testable import TapChat

@Test @MainActor func queuedJSONPreservesValuesAndCloseOrder() async throws {
    let process = LineProcess(executable: "/bin/cat", arguments: [], directory: FileManager.default.temporaryDirectory)
    var output = [String]()
    var exit: Int32?
    process.onLine = { output.append($0) }
    process.onExit = { code, _ in exit = code }
    try process.start()
    defer { if process.isRunning { process.kill() } }
    let label = NSMutableString(string: "Iceland\n🌿")
    let payload = NSMutableArray(objects: label, NSNull(), NSNumber(value: false))
    let large = String(repeating: "á", count: 90_000)
    process.writeJSON(["id": 0, "data": large])
    process.writeJSON(["id": 1, "values": payload])
    label.setString("changed")
    payload.removeAllObjects()
    process.writeJSON(["invalid": Double.nan])
    process.writeJSON(["id": 2])
    process.closeInput()
    for _ in 0..<200 where exit == nil { try await Task.sleep(for: .milliseconds(10)) }
    #expect(exit == 0)
    let lines = output.compactMap(jsonObject)
    #expect(lines.compactMap { $0["id"] as? Int } == [0, 1, 2])
    guard lines.count == 3 else { return }
    #expect(lines[0]["data"] as? String == large)
    let values = try #require(lines[1]["values"] as? [Any])
    try #require(values.count == 3)
    #expect(values[0] as? String == "Iceland\n🌿")
    #expect(values[1] is NSNull)
    #expect(values[2] as? Bool == false)
}

@Test func automaticUpdateAvoidsRedundantProbes() {
    for p in [Provider.claude, .codex] {
        var reads = 0
        let result = ToolUpdates.updateVersions(p, chosen: false, progress: nil, installed: {
            reads += 1
            return reads == 1 ? "1.0" : "1.1"
        }, latest: { Issue.record("Unnecessary release lookup"); return nil },
           update: { 0 }, install: { Issue.record("Unexpected reinstall"); return 1 })
        #expect(result.before == "1.0" && result.after == "1.1")
        #expect(reads == 2)
    }
}

@Test func versionProbeReuseKeepsFallbackAndCustomPaths() {
    for chosen in [false, true] {
        var released = 0, installs = 0
        var progress = [String]()
        let result = ToolUpdates.updateVersions(.codex, chosen: chosen, progress: { progress.append($0) },
            installed: { installs == 0 ? "1.0" : "2.0" },
            latest: { released += 1; return "2.0" }, update: { 0 }, install: { installs += 1; return 0 })
        #expect(released == 1)
        #expect(progress.count == 1)
        #expect(installs == (chosen ? 0 : 1))
        #expect(result.after == (chosen ? "1.0" : "2.0"))
    }
}

@Test func launchSchedulesOnlyEligibleToolChecks() {
    #expect(ToolUpdates.launchDelay(newBuild: true, age: 30) == 5)
    #expect(ToolUpdates.launchDelay(newBuild: false, age: 30) == nil)
    #expect(ToolUpdates.launchDelay(newBuild: false, age: 86_339) == nil)
    #expect(ToolUpdates.launchDelay(newBuild: false, age: 86_340) == 60)
    #expect(ToolUpdates.launchDelay(newBuild: false, age: 172_800) == 60)
}

@Test func setupReleaseChecksRespectWindowAndToolChanges() {
    var checks = SetupReleaseChecks()
    func begin(_ provider: Provider, revision: Int, at time: TimeInterval) -> Bool {
        checks.begin(provider, revision: revision, at: time)
    }
    #expect(begin(.codex, revision: 0, at: 10))
    #expect(!begin(.codex, revision: 0, at: 12))
    #expect(begin(.claude, revision: 0, at: 12))
    #expect(begin(.codex, revision: 1, at: 15))
    checks.finish(.codex, revision: 0, at: 30)
    #expect(!begin(.codex, revision: 1, at: 31))
    checks.finish(.codex, revision: 1, at: 35)
    #expect(!begin(.codex, revision: 1, at: 334))
    #expect(begin(.codex, revision: 1, at: 335))
}
