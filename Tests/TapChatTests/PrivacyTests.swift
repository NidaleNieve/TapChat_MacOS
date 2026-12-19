import Foundation
import Testing
@testable import TapChat

@Test func workspaceReview() {
    let root = URL(fileURLWithPath: "/tmp/chat")
    let args = ClaudeRunner.shared.arguments(model: "test", effort: nil, webSearch: false,
                                             readable: ["/tmp/other"], work: root)
    #expect(!args.contains("acceptEdits"))
    #expect(args.contains("--permission-prompt-tool"))
    #expect(!args.contains("--allowedTools"))
    let path = root.appendingPathComponent("alias/draft").path
    var decision: Approval.Decision?
    let request = claudeApproval("Write", ["file_path": path]) { decision = $0 }
    #expect(request.detail == path)
    #expect(decision == nil)
    request.respond(.deny)
    #expect(decision == .deny)
}

@Test func decisionsAreIndependent() {
    var results = [Approval.Decision]()
    let first = claudeApproval("Bash", ["command": "echo hello"]) { results.append($0) }
    let second = claudeApproval("Bash", ["command": "echo hello"]) { results.append($0) }
    first.respond(.allow)
    first.respond(.deny)
    second.respond(.deny)
    #expect(results == [.allow, .deny])
}

@Test func savedPreferencesAndLearningBoundary() {
    #expect(MemoryStore.cleaned("  Metric\nunits  ") == "Metric units")
    #expect(MemoryStore.cleaned(" \n") == nil)
    #expect(MemoryStore.cleaned(String(repeating: "x", count: 301)) == nil)
    let messages = [Message(role: .user, text: "private"), Message(role: .assistant, text: "old"),
                    Message(role: .user, text: "metric"), Message(role: .assistant, text: "ok")]
    #expect(MemoryStore.transcript(messages, from: 2) == "User: metric\n\nAssistant: ok")
    #expect(MemoryStore.transcript(messages, from: 4) == nil)
}

@Test func requestScopedEditing() {
    for action in ["deny", "allow", "cancel", "ordinary"] {
        let request = RunRequest(model: "test", webSearch: false, history: [],
                                 question: Message(role: .user, text: "Update notes.txt"))
        var permissions = [Bool]()
        var card: Approval?
        var text: String?
        var complete: ((RunResult) -> Void)?
        let handle = runWithEditReview(request, chatID: UUID(), onEvent: { event in
            if case .approval(let a) = event { card = a }
            if case .text = event { Issue.record("Exposed a permission marker") }
        }, completion: { text = $0.text }) { req, event, finish in
            permissions.append(req.canEdit)
            if !req.canEdit { event(.text("<request-")) }
            complete = finish
            return RunHandle()
        }
        complete?(RunResult(text: action == "ordinary" ? "Hello" : "<request-edit>Update notes.txt</request-edit>"))
        #expect(permissions == [false])
        if action == "ordinary" {
            #expect(card == nil && text == "Hello")
            continue
        }
        #expect(card != nil && text == nil)
        if action == "cancel" { handle.cancel() }
        card?.respond(action == "deny" ? .deny : .allow)
        card?.respond(.allow)
        #expect(permissions == (action == "allow" ? [false, true] : [false]))
        #expect(!request.canEdit)
        if action == "deny" { #expect(text == "No changes made.") }
        if action == "allow" {
            complete?(RunResult(text: "Done"))
            #expect(text == "Done")
        }
    }
}

@Test func currentModelsPerFamily() {
    let ids = ["codex:gpt-6-sol", "codex:gpt-6.2-astra", "codex:gpt-6.2-sol", "codex:gpt-6.3-astra", "codex:gpt-6-luna", "codex:gpt-6.10-sol", "codex:gpt-6.1-terra", "opus", "claude-fable-5-2[1m]", "sonnet", "haiku"]
    let options = ids.map { ModelOption(value: $0, title: $0, efforts: []) }
    #expect(ModelOption.featured(options).map(\.value) == [ids[5], ids[3], ids[6], ids[7], ids[8], ids[9]])
}

@Test func expiredClaudeAccount() {
    #expect(!SetupModel.claudeReady(["loggedIn": false]))
    for plan in ["expired", "free", "none", ""] {
        #expect(!SetupModel.claudeReady(["loggedIn": true, "authMethod": "claude.ai", "subscriptionType": plan]))
    }
    #expect(SetupModel.claudeReady(["loggedIn": true, "authMethod": "claude.ai", "subscriptionType": "max"]))
    #expect(SetupModel.claudeReady(["loggedIn": true, "authMethod": "apiKey"]))
    #expect(classify("Your subscription has expired").kind == .notLoggedIn)
}
