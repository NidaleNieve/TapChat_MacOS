import Foundation
import Testing
@testable import TapChat

struct ProviderFallbackTests {
    @Test func showsRemainingAllowanceWithoutChangingLimitChecks() throws {
        let reading = try #require(Usage(codex: ["primary": ["usedPercent": 92.0],
                                                 "secondary": ["usedPercent": 96.0]]))
        #expect(reading.badge == "8% left · week 4% left")
        #expect(reading.summary.contains("8% left"))
        #expect(reading.summary.contains("Weekly · 4% left"))
        #expect(reading.isCritical && !reading.isExhausted)
        let claude = try #require(Usage(claude: ["unifiedWindows": ["five_hour": ["utilization": 0.15]]]))
        #expect(claude.summary.contains("85% left"))
        #expect(!claude.isHigh)
        #expect(Usage.remaining(99.9) == "<1% left")
        #expect(Usage.remaining(105) == "0% left")
        #expect(Usage.remaining(-1) == "100% left")
        #expect(Usage.rejection(.codex, previous: nil).badge == "limit")
    }

    private let rejected = RunResult(text: "", error: RunError(kind: .usageLimit, message: "Limit reached"))

    @Test func mainAndSideLimitsDoNotSendEachOtherBackToAnExhaustedProvider() throws {
        let now = Date()
        var cached = try #require(Usage(codex: ["primary": ["usedPercent": 12.0]]))
        cached.checkedAt = now.addingTimeInterval(-3)
        // Main first hits Codex while Side already has a Claude request live.
        let main = Usage.rejection(.codex, previous: cached, now: now)
        let side = Usage.rejection(.claude, previous: nil, now: now)
        let sideCodex = Usage.latest(cached, main)
        let mainClaude = Usage.latest(nil, side)
        #expect(sideCodex?.isExhausted == true)
        #expect(mainClaude?.isExhausted == true)
        #expect(Usage.latest(main, cached) == main)
        cached.checkedAt = now.addingTimeInterval(2)
        #expect(Usage.latest(main, cached)?.isExhausted == false)
        let expired = Usage.rejection(.claude, previous: nil, now: now.addingTimeInterval(-301))
        #expect(!expired.isExhausted)
    }

    @Test func fiveHourAndWeeklyLimitsExpireIndependently() throws {
        let past = Date().timeIntervalSince1970 - 30, future = past + 3600
        let five = try #require(Usage(codex: ["primary": ["usedPercent": 100.0, "resetsAt": past]]))
        #expect(!five.isExhausted)
        let mixed = try #require(Usage(codex: ["primary": ["usedPercent": 100.0, "resetsAt": past],
                                              "secondary": ["usedPercent": 55.0, "resetsAt": future]]))
        #expect(!mixed.isExhausted)
        let weekly = try #require(Usage(codex: ["primary": ["usedPercent": 14.0, "resetsAt": future],
                                               "secondary": ["usedPercent": 100.0, "resetsAt": past]]))
        #expect(!weekly.isExhausted)
        let windows: [String: Any] = ["five_hour": ["status": "allowed", "resetsAt": past],
                                      "seven_day": ["status": "rejected", "resetsAt": future]]
        let claude = try #require(Usage(claude: ["unifiedWindows": windows]))
        #expect(claude.isExhausted)
        let data = try JSONEncoder().encode(claude)
        #expect(try JSONDecoder().decode(Usage.self, from: data).isExhausted)
    }

    @Test func partialOutputOrAnApprovalPreventsAutomaticReplay() {
        var run = ReplyFallback(fellBack: false, canEdit: false)
        run.observe(.status("Thinking"))
        #expect(run.permits(rejected))
        #expect(!ReplyFallback(fellBack: true, canEdit: false).permits(rejected))
        #expect(!ReplyFallback(fellBack: false, canEdit: true).permits(rejected))
        var streaming = run
        streaming.observe(.text("Partial answer"))
        streaming.observe(.text(""))
        #expect(!streaming.permits(rejected))
        let restored = ReplyFallback.preservingPartial(rejected, streamed: "Partial answer")
        #expect(restored.text == "Partial answer")
        #expect(restored.error?.kind == .usageLimit)
        for decision in [Approval.Decision.allow, .deny] {
            var attempt = run
            let edit = Approval(kind: .edit, title: "Change file", detail: "notes") { _ in }
            attempt.observe(.approval(edit))
            edit.respond(decision)
            #expect(!attempt.permits(rejected))
        }
    }

    @Test func queuedEditSurvivesOneRetryAndNoSecondRetry() throws {
        let draft = MessageEdit(text: "Unsent change")
        let original = Message(role: .user, text: "First question")
        let queued = Message(role: .user, text: "Edit the file")
        let edits = [original.id: draft]
        var messages = [original, Message(role: .assistant, text: ""), queued]
        let attempt = ReplyFallback(fellBack: false, canEdit: false)
        try #require(attempt.permits(rejected))
        let tail = ChatModel.prepareFallback(&messages, answerAt: 1)
        #expect(messages.last?.id == original.id)
        messages.append(Message(role: .assistant, text: "Partial"))
        messages += tail
        #expect(messages.last?.id == queued.id)
        #expect(edits[messages[0].id] == draft)
        #expect(!ReplyFallback(fellBack: true, canEdit: false).permits(rejected))
    }
}
