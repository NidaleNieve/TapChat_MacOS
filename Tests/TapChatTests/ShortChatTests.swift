import AppKit
import Testing
@testable import TapChat

@MainActor
struct ShortChatTests {
    @Test func compactComposerHonorsHysteresis() {
        let text = "Hello"
        let width = ceil((text as NSString).size(withAttributes: [.font: composerFont]).width)
        #expect(!ComposerBox.shouldExpand("", room: 1, expanded: true))
        #expect(!ComposerBox.shouldExpand(text, room: width + 6, expanded: false))
        #expect(ComposerBox.shouldExpand(text, room: width + 5, expanded: false))
        #expect(ComposerBox.shouldExpand(text, room: width + 23, expanded: true))
        #expect(!ComposerBox.shouldExpand(text, room: width + 24, expanded: true))
    }

    @Test func multilinePasteAndInternationalText() {
        for separator in ["\n", "\r\n", "\r", "\u{2028}"] {
            #expect(ComposerBox.shouldExpand("a" + separator + "b", room: 800, expanded: false))
        }
        #expect(!ComposerBox.shouldExpand("東京 🌱", room: 800, expanded: false))
        #expect(ComposerBox.shouldExpand("one\n" + String(repeating: "x", count: 100_000), room: 800, expanded: false))
    }

    @Test func lineHeightMatchesTheTextViewFontMetrics() {
        let height = ceil(NSLayoutManager().defaultLineHeight(for: composerFont)) + ComposerTextView.inset * 2
        #expect(ComposerTextView.lineHeight == height)
    }
}
