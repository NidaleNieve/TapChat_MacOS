import AppKit
import Testing
@testable import TapChat

@Test func independentCatalogRefreshAndRetry() {
    var state = CatalogFreshness()
    let now = Date()
    func begin(_ p: Provider, force: Bool, now: Date) -> Bool {
        state.begin(p, force: force, now: now)
    }
    #expect(begin(.codex, force: false, now: now))
    #expect(begin(.claude, force: false, now: now))
    state.success[.codex] = now
    #expect(!begin(.claude, force: false, now: now.addingTimeInterval(119)))
    #expect(begin(.claude, force: false, now: now.addingTimeInterval(120)))
    #expect(!begin(.codex, force: false, now: now.addingTimeInterval(21599)))
    #expect(begin(.codex, force: false, now: now.addingTimeInterval(21600)))
    #expect(begin(.codex, force: true, now: now))
    #expect(begin(.codex, force: false, now: now.addingTimeInterval(-600)))
}

@MainActor
struct EverydayPerformanceTests {
    @Test func simultaneousUsageChecksShareOneReadPerProvider() {
        let checks = UsageChecks()
        var pending = [Provider: (Usage?) -> Void]()
        var starts = 0, replies = 0
        for p in [Provider.codex, .codex, .claude, .claude] {
            checks.request(p, receive: { _ in replies += 1 }) { done in starts += 1; pending[p] = done }
        }
        #expect(starts == 2)
        pending[.codex]?(nil)
        #expect(replies == 2)
        pending[.claude]?(nil)
        #expect(replies == 4)
        checks.request(.codex, receive: { _ in replies += 1 }) { done in starts += 1; done(nil) }
        #expect(starts == 3)
        #expect(replies == 5)
    }

    @Test func plainResponsePreservesInlineRendering() throws {
        for sample in ["Simple text", "Hello, 🌱", "Café — 今日は", "foo-bar", "it’s 12.5%", "a &amp; b",
                       "First\nSecond", "https://example.com", "Please **try** this", "`code`", "one_two", "www.example.org"] {
            let expected = try AttributedString(markdown: sample, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
            #expect(nsInline(inlineMarkdown(sample), size: 14).isEqual(to: nsInline(expected, size: 14)))
        }
    }
}
