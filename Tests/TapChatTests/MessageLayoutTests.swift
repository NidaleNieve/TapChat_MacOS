import AppKit
import Testing
@testable import TapChat

@Test @MainActor func plainTextCanGainAndLoseFileCards() throws {
    let view = MessageTextView(usingTextLayoutManager: false)
    let container = try #require(view.textContainer)
    let storage = try #require(view.textStorage)
    let layout = try #require(view.layoutManager)
    container.widthTracksTextView = false
    container.containerSize = NSSize(width: 480, height: 2000)
    func replace(_ text: NSAttributedString) {
        view.textReplaced()
        storage.setAttributedString(text)
        layout.ensureLayout(for: container)
        view.refreshCodeBoxes()
    }
    let plain = NSAttributedString(string: "Writing a file")
    replace(plain)
    view.refreshCodeBoxes()
    let initial = view.subviews.count
    replace(FileInfo(name: "note.txt", content: "A note", done: true).cardText())
    #expect(view.subviews.count == initial + 2)
    replace(plain)
    #expect(view.subviews.count == initial)
}

@Test @MainActor func streamingMatchesFullLayout() {
    let doc = MarkdownDocument()
    let storage = NSTextStorage(string: "")
    let coordinator = SelectableText.Coordinator()
    let intro = "```swift\nlet value = 1\n```\n\n# Hello 🌱\n\n- One\n- Two\n\n"
    let body = intro + "A **bold** paragraph\n\nAnother line\n\n"
    func check(_ source: String, fade: Int = 0, marks: [String] = []) {
        let blocks = doc.update(source)
        let group = TextGroup(blocks: blocks, messageID: nil, fadeTail: fade, highlights: marks)
        _ = coordinator.update(storage, group: group)
        let expected = styled(TextGroup.renderedText(from: blocks), highlights: marks, fadeTail: fade)
        // AppKit fixes paragraph styles on newlines and substitutes emoji
        // fonts. Compare both through TextKit, resolving dynamic colors.
        func normalized(_ text: NSTextStorage) -> NSAttributedString {
            let range = NSRange(location: 0, length: text.length)
            text.ensureAttributesAreFixed(in: range)
            let copy = NSMutableAttributedString(attributedString: text)
            for key in [NSAttributedString.Key.foregroundColor, .backgroundColor] {
                text.enumerateAttribute(key, in: range) { value, span, _ in
                    if let color = (value as? NSColor)?.usingColorSpace(.sRGB) {
                        copy.addAttribute(key, value: color, range: span)
                    }
                }
            }
            return copy
        }
        let reference = NSTextStorage(string: "")
        reference.setAttributedString(expected)
        let matches = normalized(storage).isEqual(to: normalized(reference))
        #expect(matches, "Full and incremental layouts differ at length \(source.count), fade \(fade)")
    }
    check(intro)
    check(body, fade: 14)
    check(body + "👋🏽", fade: 8)
    check(body + "👋🏽 and a longer ending", fade: 4)
    check(body, fade: 3)
    check(body, marks: ["bold"])
    check(body)
    check(body.replacingOccurrences(of: "One", with: "Three"))
    for fade in [30, 28, 20, 8, 5, 2, 0, 6, 0] {
        check("Hello **there** 🌱! See [this](https://example.com).", fade: fade)
        if fade == 8 { check("Hello **there** 🌱! See [this](https://example.com).", fade: fade, marks: ["Hello"]) }
    }
    check("short")
    check("")
}

@Test @MainActor func canceledPrefetchDoesNotRestoreClearedChat() async {
    let cache = MarkdownCache()
    let answer = Message(role: .assistant, text: "An answer")
    cache.prepare([answer])
    cache.removeAll()
    try? await Task.sleep(for: .milliseconds(100))
    #expect(!cache.contains(answer.id))
}

@Test func spareEligibilityMatchesReadDirectories() throws {
    let directory = Paths.temporary.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let pdf = Attachment(name: "doc.PDF", kind: .file, path: directory.appendingPathComponent("doc.PDF").path)
    try Data().write(to: pdf.url)
    let folder = Attachment(name: "files", kind: .folder, path: directory.appendingPathComponent("files").path)
    try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: false)
    let image = Attachment(name: "photo.png", kind: .image, path: "/tmp/images/photo.png")
    let plain = Attachment(name: "note.txt", kind: .file, path: "/tmp/note.txt")
    let earlier = Message(role: .user, text: "", attachments: [pdf, image])
    let question = Message(role: .user, text: "", attachments: [pdf, folder, plain])
    let req = RunRequest(model: "test", webSearch: false, history: [earlier], question: question)
    let staged = RequestPDFs(req)
    defer { staged.clear() }
    #expect(pdf.needsReadDirectory)
    #expect(req.readableDirs == [folder.path])
    #expect(staged.paths.count == 1)
    #expect(staged.readableDirs.count == 1)
    #expect(!staged.readableDirs.contains(directory.path))
    #expect(staged.paths[pdf.path] != pdf.path)
    #expect(!image.needsReadDirectory)
    #expect(!plain.needsReadDirectory)
}
