import Foundation
import Testing
@testable import TapChat

struct ReplyLifecycleTests {
    @Test func passiveChecksRespectProviderChoice() {
        for p in [Provider.claude, .codex] {
            let alternate: Set<Provider> = [p.other]
            #expect(ChatModel.replacementProvider(for: p, ready: alternate, automatic: false, running: false) == nil)
            #expect(ChatModel.replacementProvider(for: p, ready: alternate, automatic: true, running: true) == nil)
            #expect(ChatModel.replacementProvider(for: p, ready: alternate, automatic: true, running: false) == p.other)
            #expect(ChatModel.replacementProvider(for: p, ready: [], automatic: true, running: false) == nil)
            #expect(ChatModel.replacementProvider(for: p, ready: [p, p.other], automatic: true, running: false) == nil)
        }
    }

    @Test func synchronousCancelCannotRestartQueuedWorkOrClearNewHandle() {
        let run = ActiveReply()
        let oldID = UUID(), nextID = UUID()
        let oldHandle = RunHandle(), nextHandle = RunHandle()
        run.id = oldID
        run.info = ("codex:default", false)
        run.handle = oldHandle
        var completions = 0
        var decisions = [Approval.Decision]()
        run.approval = Approval(kind: .edit, title: "Edit", detail: "") { decisions.append($0) }
        run.queue = [Approval(kind: .command, title: "Run", detail: "") { decisions.append($0) }]
        oldHandle.cancelAction = {
            if run.id == oldID { completions += 1 }
            #expect(run.id == nil)
            #expect(run.approval == nil)
            #expect(run.queue.isEmpty)
            run.id = nextID
            run.handle = nextHandle
        }
        run.cancel()
        #expect(completions == 0)
        #expect(run.id == nextID)
        #expect(run.handle === nextHandle)
        #expect(decisions == [.deny, .deny])
    }

    @Test func approvalProviderBelongsToTheRunningAnswer() {
        let reply = ActiveReply()
        reply.id = UUID()
        reply.info = ("codex:default", true)
        let newlySelected = "sonnet"
        #expect(reply.provider == .codex)
        #expect(reply.provider != providerOf(newlySelected))
        reply.cancel()
        #expect(reply.provider == nil)
    }

    @Test func newRejectionOutlivesThePreviousWeeklyWindow() throws {
        let now = Date().timeIntervalSince1970
        let reading = try #require(Usage(codex: ["primary": ["usedPercent": 12.0, "resetsAt": now + 3600],
                                                "secondary": ["usedPercent": 100.0, "resetsAt": now - 60]]))
        #expect(!reading.isExhausted)
        let newLimit = Usage.rejection(.codex, previous: reading)
        #expect(newLimit.isExhausted)
        #expect(newLimit.fiveHourPercent == 12)
        #expect(!Usage.rejection(.codex, previous: reading, now: Date().addingTimeInterval(-301)).isExhausted)
    }
}
