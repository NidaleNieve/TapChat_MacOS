import Foundation
import Testing
@testable import TapChat

@Test func signInLinksSurviveChunkBoundaries() {
    let link = "https://auth.openai.com/oauth/authorize?state=test&code_challenge=example"
    let message = Data(("→ " + link + "\n").utf8)
    for cut in 0...message.count {
        let parser = LoginLinkBuffer()
        let url = parser.append(message.prefix(cut)) ?? parser.append(message.suffix(from: cut))
        #expect(url?.absoluteString == link)
    }
    let parser = LoginLinkBuffer()
    #expect(parser.append(Data("https://openai.com.example.org/ https://other@openai.com/ http://claude.ai/\n".utf8)) == nil)
    #expect(parser.append(Data("https://claude.ai/oauth/authorize".utf8)) == nil)
    #expect(parser.append(Data())?.host == "claude.ai")
}

@Test func earlyOutputCloseStillTimesOut() {
    let start = Date()
    let result = SetupModel.run("/bin/sh", ["-c", "exec 1>&- 2>&-; exec /bin/sleep 4"], timeout: 0.2)
    #expect(result == nil)
    #expect(Date().timeIntervalSince(start) < 3)
}

@Test func reentrantApprovalIsAnsweredOnce() {
    var calls = 0
    var request: Approval?
    request = Approval(kind: .read, title: "Read", detail: "example.txt") { _ in
        calls += 1
        if calls == 1 { request?.respond(.deny) }
    }
    request?.respond(.allow)
    #expect(calls == 1)
}

@Test @MainActor func processDeliversFinalDiagnostics() async throws {
    let process = LineProcess(executable: "/bin/sh", arguments: ["-c", "printf 'one\\ntwo'; printf 'last error' >&2; exit 7"], directory: FileManager.default.temporaryDirectory)
    var lines = [String]()
    var result: String?
    process.onLine = { lines.append($0) }
    process.onExit = { code, message in result = "\(code) \(message)" }
    try process.start()
    for _ in 0..<150 where result == nil { try await Task.sleep(for: .milliseconds(20)) }
    #expect(lines == ["one", "two"])
    #expect(result == "7 last error")
}

@Test func memoryKeepsOnlyTheLatestContext() {
    let message = Message(role:.user,text:String(repeating:"🌿", count:3000))
    let text = MemoryStore.transcript(Array(repeating: message, count:10000) + [Message(role:.user,text:"last")],from:0)
    #expect(text?.count == 12001)
    #expect(text?.hasSuffix("User: last") == true)
}

@Test func loginStatusWithWarnings() {
    #expect(SetupModel.status(.codex, code:0, output:"Viðvörun\nLogged in using ChatGPT") == .ready)
    #expect(SetupModel.status(.codex, code:0, output:"Logged in using an API key") == .ready)
    #expect(SetupModel.status(.codex, code:0, output:"Not logged in") == .signedOut)
    #expect(SetupModel.status(.codex, code:1, output:"Logged in using ChatGPT") == .signedOut)
    #expect(SetupModel.status(.codex, code:0, output:"Proxy error. Are you logged in?") == .signedOut)
    #expect(SetupModel.status(.claude, code:0, output:"注意\n{\"loggedIn\":true,\"authMethod\":\"apiKey\"}") == .ready)
    #expect(SetupModel.status(.claude, code:0, output:"{\"loggedIn\":true,\"subscriptionType\":\"expired\"}") == .signedOut)
}

@Test @MainActor func failedBrowserOpenCanRetryAndCancel() throws {
    let setup = SetupModel()
    setup.codex = .signingIn
    setup.links[.codex] = URL(string:"https://auth.openai.com")
    setup.openPage(.codex, using: { _ in false })
    #expect(setup.browserFailed.contains(.codex))
    setup.openPage(.codex, using: { _ in true })
    #expect(setup.browserFailed.isEmpty)
    setup.cancelSignIn(.codex)
    setup.openPage(.codex, using: { _ in Issue.record("Stale browser link"); return false })
    #expect(setup.links.isEmpty)
    #expect(!setup.signingIn)
}

@Test func setupAndAutoUpdateShareOneQueuePerTool() {
    #expect(ToolUpdates.mutationQueue(for:.codex) === ToolUpdates.mutationQueue(for:.codex))
    #expect(ToolUpdates.mutationQueue(for:.codex) !== ToolUpdates.mutationQueue(for:.claude))
}
