import AppKit
import SwiftUI

// A small Markdown renderer: paragraphs, headings, lists, quotes, code blocks
// and tables, with inline styles from AttributedString.
//
// Fast for long and streaming answers:
// - Text is parsed once into blocks whose inline styles are resolved up front
//   (MarkdownDocument), and kept per message (MarkdownCache).
// - While an answer streams in, only the text after the last finished block
//   is parsed again (see `parseBlocks`, which reports where that is).
// - Everything between code blocks is one selectable text (TextGroup), so a
//   selection can run across paragraphs, lists and tables; while an answer
//   streams in, only the changed end of that text is replaced.
struct MarkdownView: View {
    let text: String
    // The message the text belongs to: its parse is kept and reused. nil: parsed each time (short texts).
    var id: UUID?
    // While an answer streams in: how many of the newest characters are still fading in.
    var fadeTail = 0
    // Parts marked with Highlight.
    var highlights: [String] = []
    var answerHighlights: [AnswerHighlight] = []

    var body: some View {
        // Read so a change of colors (Settings) restyles this answer.
        let _ = ChatStyle.shared.version
        let blocks = id.map { MarkdownCache.shared.blocks(for: $0, text: text) } ?? parseBlocks(Substring(text)).blocks
        let groups = markdownGroups(blocks)
        VStack(alignment: .leading, spacing: 10) {
            ForEach(groups.indices, id: \.self) { i in
                let fade = i == groups.count - 1 ? fadeTail : 0
                switch groups[i] {
                case .code(let block):
                    BlockView(block: block, fadeTail: fade, highlights: highlights).equatable()
                case .text(let blocks):
                    TextGroup(blocks: blocks, messageID: id, fadeTail: fade,
                              highlights: highlights, answerHighlights: answerHighlights).equatable()
                }
            }
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// One block. Equal when it's the same parsed block (the same object) with the
// same fade, so SwiftUI skips it.
struct BlockView: View, Equatable {
    let block: MDBlock
    var fadeTail = 0
    var highlights: [String] = []

    static func == (a: BlockView, b: BlockView) -> Bool { a.block === b.block && a.fadeTail == b.fadeTail && a.highlights == b.highlights }

    var body: some View {
        switch block.kind {
        case .paragraph(let s):
            Text(faded(s)).font(.system(size: 14)).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
        case .heading(let level, let s):
            Text(faded(s))
                .font(.system(size: level == 1 ? 19 : level == 2 ? 17 : 15, weight: .semibold))
                .padding(.top, 4)
        case .list(let items):
            // One text for the whole list, so a selection can run across items.
            SelectableText(text: styledNS(listText(items)))
        case .quote(let s):
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 1.5).fill(.secondary.opacity(0.5)).frame(width: 3)
                Text(faded(s)).font(.system(size: 14)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .code(let lang, let code):
            CodeBlock(language: lang, code: code)
        case .file:
            SelectableText(text: block.ns)
        case .table(let rows):
            // One text for the whole table (columns at tab stops), so a
            // selection can cover several cells or all of it; copied, it's
            // tab-separated, ready for a spreadsheet.
            ScrollView(.horizontal, showsIndicators: false) {
                SelectableText(text: styledNS(tableText(rows)), wraps: false)
                    .padding(.vertical, 4)
            }
        case .rule:
            Divider()
        case .math:
            SelectableText(text: block.ns)
        }
    }

    // The last ~30 characters ramp up from transparent; as the text grows
    // each character brightens over a few frames: a soft fade-in.
    private func faded(_ s: AttributedString) -> AttributedString {
        let s = marked(s)
        let n = min(fadeTail, s.characters.count)
        guard n > 0 else { return s }
        var a = s
        var i = a.characters.index(a.characters.endIndex, offsetBy: -n)
        var k = 0
        while i < a.characters.endIndex {
            let next = a.characters.index(after: i)
            let opacity = 1 - Double(k + 1) / Double(n + 1)
            a[i..<next].foregroundColor = Color.primary.opacity(0.15 + 0.85 * opacity)
            i = next
            k += 1
        }
        return a
    }
}

struct CodeBlock: View {
    let language: String
    let code: String
    @State private var hovering = false
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(language.isEmpty ? "code" : language).font(.system(size: 11)).foregroundStyle(.secondary)
                Spacer()
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(code, forType: .string)
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
                } label: {
                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 11))
                        // The same height either way, so the block doesn't shift.
                        .frame(height: 16)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .opacity(hovering || copied ? 1 : 0)
            }
            .padding(.horizontal, 12).padding(.top, 8).padding(.bottom, 4)
            ScrollView(.horizontal, showsIndicators: false) {
                Text(code).font(.system(size: 12.5, design: .monospaced)).padding(.horizontal, 12).padding(.bottom, 10)
                    .fixedSize(horizontal: true, vertical: true)
            }
        }
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.06)))
        .onHover { hovering = $0 }
    }
}

// A highlight entry: its text, and whether it's a find match (orange, not yellow).
func markPart(_ raw: String) -> (String, Bool) {
    raw.hasPrefix(ChatModel.findMarkPrefix) ? (String(raw.dropFirst(ChatModel.findMarkPrefix.count)), true) : (raw, false)
}
func markColor(_ find: Bool) -> NSColor {
    find ? NSColor.systemOrange.withAlphaComponent(0.45) : NSColor.systemYellow.withAlphaComponent(0.3)
}

// Highlighted parts get a soft yellow background, wherever they occur.
func highlighted(_ s: AttributedString, _ parts: [String]) -> AttributedString {
    guard !parts.isEmpty else { return s }
    var a = s
    for raw in parts where !raw.isEmpty {
        let (part, find) = markPart(raw)
        var from = a.startIndex
        while !part.isEmpty, from < a.endIndex, let r = a[from...].range(of: part), r.upperBound > from {
            a[r].backgroundColor = find ? Color.orange.opacity(0.45) : Color.yellow.opacity(0.3)
            from = r.upperBound
        }
    }
    return a
}

extension BlockView {
    fileprivate func marked(_ s: AttributedString) -> AttributedString { highlighted(s, highlights) }

    // Highlights and the streaming fade-in, for a list or table drawn by AppKit.
    fileprivate func styledNS(_ base: NSAttributedString) -> NSAttributedString {
        let a = NSMutableAttributedString(attributedString: base)
        let text = a.string as NSString
        for raw in highlights where !raw.isEmpty {
            let (part, find) = markPart(raw)
            var from = 0
            while from < text.length {
                let r = text.range(of: part, range: NSRange(location: from, length: text.length - from))
                guard r.location != NSNotFound, r.length > 0 else { break }
                a.addAttribute(.backgroundColor, value: markColor(find), range: r)
                from = NSMaxRange(r)
            }
        }
        let n = min(fadeTail, text.length)
        for k in 0..<n {
            let opacity = 1 - Double(k + 1) / Double(n + 1)
            a.addAttribute(.foregroundColor, value: ChatStyle.answerText(alpha: 0.15 + 0.85 * opacity),
                           range: NSRange(location: text.length - n + k, length: 1))
        }
        return a
    }
}

// The blocks between code blocks, drawn as one text; code blocks on their own.
enum MDGroup {
    case text([MDBlock])
    case code(MDBlock)

    // Its text as drawn (what a selection in it is part of).
    var plain: String {
        switch self {
        case .code(let b): return b.plainTexts.first ?? ""
        case .text(let blocks): return blocks.map { $0.ns.string }.joined(separator: "\n")
        }
    }
}

// The whole answer is one text, code blocks included (drawn in their boxes
// by MessageTextView), so a selection can run through all of it.
func markdownGroups(_ blocks: [MDBlock]) -> [MDGroup] {
    blocks.isEmpty ? [] : [.text(blocks)]
}

// Paragraphs, headings, lists, quotes, tables and rules as one selectable
// text. Equal (skipped by SwiftUI) when it's the same blocks, fade and highlights.
struct TextGroup: View, Equatable {
    let blocks: [MDBlock]
    let messageID: UUID?
    var fadeTail = 0
    var highlights: [String] = []
    var answerHighlights: [AnswerHighlight] = []

    static func == (a: TextGroup, b: TextGroup) -> Bool {
        a.messageID == b.messageID && a.fadeTail == b.fadeTail && a.highlights == b.highlights
            && a.answerHighlights == b.answerHighlights && a.blocks.count == b.blocks.count
            && zip(a.blocks, b.blocks).allSatisfy { $0 === $1 }
    }

    private static func isCode(_ b: MDBlock) -> Bool {
        switch b.kind {
        case .code, .file: return true
        default: return false
        }
    }

    private static func gapAfter(_ b: MDBlock) -> CGFloat? {
        switch b.kind {
        case .list: return 5
        case .table: return 7
        case .code, .file: return 10
        default: return nil
        }
    }

    static func renderedText(from blocks: [MDBlock], startingAt index: Int = 0,
                             onBlockEnd: ((Int) -> Void)? = nil) -> NSAttributedString {
        if index == 0, blocks.count == 1, !isCode(blocks[0]) {
            let text = blocks[0].ns
            onBlockEnd?(text.length)
            return text
        }
        let text = NSMutableAttributedString()
        for i in index..<blocks.count {
            let b = blocks[i]
            if i > 0 { text.append(NSAttributedString(string: "\n", attributes: [.font: NSFont.systemFont(ofSize: 14)])) }
            // A code block first: AppKit drops the space above the first
            // paragraph, so a hairline of a paragraph goes before it.
            if i == 0, Self.isCode(b) {
                text.append(NSAttributedString(string: "\u{200B}\n", attributes: [.font: NSFont.systemFont(ofSize: 1)]))
            }
            // After a list or table (whose own last line keeps its tighter
            // spacing, so it doesn't change when the next item streams in),
            // the next block adds the rest of the 10 pt gap above itself.
            if i > 0, let extra = Self.gapAfter(blocks[i - 1]), !Self.isCode(b) {
                let a = NSMutableAttributedString(attributedString: b.ns)
                a.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: min(1, a.length))) { value, _, _ in
                    let p = ((value as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle) ?? NSMutableParagraphStyle()
                    p.paragraphSpacingBefore += extra
                    let first = (a.string as NSString).paragraphRange(for: NSRange(location: 0, length: 0))
                    a.addAttribute(.paragraphStyle, value: p, range: first)
                }
                text.append(a)
            } else {
                text.append(b.ns)
            }
            onBlockEnd?(text.length)
        }
        return text
    }

    var body: some View {
        SelectableText(messageID: messageID, group: self)
    }
}

// Highlights (soft yellow) and the streaming fade-in on AppKit text.
func styled(_ base: NSAttributedString, highlights: [String], answerHighlights: [AnswerHighlight] = [], fadeTail: Int) -> NSAttributedString {
    guard !highlights.isEmpty || !answerHighlights.isEmpty || fadeTail > 0 else { return base }
    let a = NSMutableAttributedString(attributedString: base)
    for mark in answerHighlights where mark.range.lowerBound >= 0 && mark.range.upperBound <= base.length && !mark.range.isEmpty {
        let range = NSRange(mark.range)
        // The same message can still be streaming and change how its Markdown renders.
        if base.attributedSubstring(from: range).withLatex == mark.quote {
            a.addAttribute(.backgroundColor, value: markColor(false), range: range)
        }
    }
    for raw in highlights where !raw.isEmpty {
        let (part, find) = markPart(raw)
        for r in base.ranges(ofLatexText: part) {
            a.addAttribute(.backgroundColor, value: markColor(find), range: r)
        }
    }
    applyAnswerFade(a, length: fadeTail)
    return a
}

private func applyAnswerFade(_ text: NSMutableAttributedString, length: Int) {
    let n = min(length, text.length)
    for k in 0..<n {
        let opacity = 1 - Double(k + 1) / Double(n + 1)
        text.addAttribute(.foregroundColor, value: ChatStyle.answerText(alpha: 0.15 + 0.85 * opacity),
                          range: NSRange(location: text.length - n + k, length: 1))
    }
}

// Gaps matching the stacked layout this replaced: between blocks 10 pt
// (3 pt line spacing + 7), between list items 5 (3 + 2).
private func paragraphStyle(spacing: CGFloat = 7, before: CGFloat = 0, lineSpacing: CGFloat = 3) -> NSMutableParagraphStyle {
    let p = NSMutableParagraphStyle()
    p.lineSpacing = lineSpacing
    p.paragraphSpacing = spacing
    p.paragraphSpacingBefore = before
    return p
}

extension MDBlock {
    // The block in AppKit attributes, made once (blocks never change).
    func makeNS() -> NSAttributedString {
        switch kind {
        case .paragraph(let s):
            let a = nsInline(s, size: 14)
            a.addAttribute(.paragraphStyle, value: paragraphStyle(), range: NSRange(location: 0, length: a.length))
            return a
        case .heading(let level, let s):
            let a = nsInline(s, size: level == 1 ? 19 : level == 2 ? 17 : 15, weight: .semibold)
            a.addAttribute(.paragraphStyle, value: paragraphStyle(spacing: 10, before: 4, lineSpacing: 0), range: NSRange(location: 0, length: a.length))
            if let tint = ChatStyle.textTint { a.addAttribute(.foregroundColor, value: tint, range: NSRange(location: 0, length: a.length)) }
            return a
        case .list(let items):
            return listText(items)
        case .quote(let s):
            // A bar on the left, like the stacked layout's.
            let a = nsInline(s, size: 14)
            a.addAttribute(.foregroundColor, value: ChatStyle.storedMoreContrast ? ChatStyle.answerText : NSColor.secondaryLabelColor, range: NSRange(location: 0, length: a.length))
            let bar = NSTextBlock()
            bar.setWidth(3, type: .absoluteValueType, for: .border, edge: .minX)
            bar.setBorderColor(ChatStyle.textTint?.withAlphaComponent(0.7) ?? NSColor.secondaryLabelColor.withAlphaComponent(0.5), for: .minX)
            bar.setWidth(10, type: .absoluteValueType, for: .padding, edge: .minX)
            let p = paragraphStyle()
            p.textBlocks = [bar]
            a.addAttribute(.paragraphStyle, value: p, range: NSRange(location: 0, length: a.length))
            return a
        case .table(let rows):
            return tableText(rows)
        case .rule:
            // A hairline: an empty paragraph with a bottom border.
            let line = NSTextBlock()
            line.setWidth(0.5, type: .absoluteValueType, for: .border, edge: .maxY)
            line.setBorderColor(NSColor.separatorColor, for: .maxY)
            let p = paragraphStyle()
            p.textBlocks = [line]
            return NSAttributedString(string: " ", attributes: [.font: NSFont.systemFont(ofSize: 6), .paragraphStyle: p])
        case .math(let tex):
            // Centred on a line of its own.
            let p = paragraphStyle()
            p.alignment = .center
            let a = NSMutableAttributedString(attributedString: mathString(tex, size: 14, display: true)
                ?? NSAttributedString(string: tex, attributes: [.font: NSFont.monospacedSystemFont(ofSize: 13, weight: .regular),
                                                                 .foregroundColor: NSColor.secondaryLabelColor]))
            a.addAttribute(.paragraphStyle, value: p, range: NSRange(location: 0, length: a.length))
            return a
        case .file(let name, let content, let done):
            return FileInfo(name: name, content: content, done: done).cardText()
        case .code(let language, let code):
            // In a box (drawn by MessageTextView, from its first and last
            // lines): its lines indented 12 pt each side, 28 pt above the
            // first for the language and Copy, 10 below the last.
            let info = CodeInfo(language: language, code: code)
            let lines = (code.isEmpty ? " " : code).components(separatedBy: "\n")
            let out = NSMutableAttributedString()
            for (i, line) in lines.enumerated() {
                let p = paragraphStyle(spacing: i == lines.count - 1 ? 10 : 0, before: i == 0 ? 28 : 0, lineSpacing: 2)
                p.firstLineHeadIndent = CodeLayout.padding
                p.tabStops = CodeLayout.tabs
                p.defaultTabInterval = CodeLayout.columnWidth * 4
                // Leave enough room to wrap even deeply nested code in a
                // narrow chat. This is layout only. Copy keeps the raw code.
                p.headIndent = CodeLayout.padding + CodeLayout.columnWidth * CGFloat(min(16, codeIndentation(line)))
                p.tailIndent = -CodeLayout.padding
                out.append(NSAttributedString(string: line + (i < lines.count - 1 ? "\n" : ""), attributes: [
                    .font: CodeLayout.font,
                    .foregroundColor: ChatStyle.answerText,
                    .paragraphStyle: p,
                    .tapChatCode: info,
                ]))
            }
            // Colored code (Settings → Appearance): its tokens, over the same
            // text, once the block is finished (coloring it again on every
            // update while it streams in cost ~30% more CPU).
            if !open, !code.isEmpty, ChatStyle.storedCodeColors {
                let palette = CodeTheme.current.palette
                for (range, kind) in CodeScanner.tokens(code, language: language) where NSMaxRange(range) <= out.length {
                    out.addAttribute(.foregroundColor, value: palette[kind] ?? kind.color, range: range)
                }
            }
            return out
        }
    }
}

private enum CodeLayout {
    static let padding: CGFloat = 12
    static let font = NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular)
    static let columnWidth = (" " as NSString).size(withAttributes: [.font: font]).width

    // TextKit's default tabs start at x=0. Start these at the code padding
    // so tabs and spaces line up with the same continuation indent.
    static let tabs = (1...32).map {
        NSTextTab(textAlignment: .left, location: padding + columnWidth * 4 * CGFloat($0))
    }
}

private func codeIndentation(_ line: String) -> Int {
    var columns = 0
    for unit in line.utf8 {
        if unit == 32 { columns += 1 }
        else if unit == 9 { columns += 4 - columns % 4 }
        else { break }
    }
    return columns
}

extension NSAttributedString.Key {
    // A code block's range in a message text, with its language and code.
    static let tapChatCode = NSAttributedString.Key("TapChatCode")
    // A table's range: its cells share one NSTextTable, so it's replaced whole.
    static let tapChatTable = NSAttributedString.Key("TapChatTable")
    // A file card's range (FileInfo).
    static let tapChatFile = NSAttributedString.Key("TapChatFile")
}

final class CodeInfo: NSObject {
    let language: String
    let code: String
    init(language: String, code: String) {
        self.language = language
        self.code = code
    }
}

// The message text: code blocks get a rounded box, their language and, on
// hover, a Copy button.
final class MessageTextView: NSTextView {
    var messageID: UUID?
    // Clicking, selecting a paragraph or the whole text asks AppKit to bring
    // the selection into view, which in the chat's lazy list scrolled it
    // far off. The chat scrolls itself; dragging past an edge still does.
    override func scrollRangeToVisible(_ range: NSRange) {}
    override func scrollToVisible(_ rect: NSRect) -> Bool { false }
    // Formulas copy as their LaTeX.
    override func writeSelection(to pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard type == .string, let storage = textStorage else { return super.writeSelection(to: pboard, type: type) }
        let text = selectedRanges.map { storage.attributedSubstring(from: $0.rangeValue).withLatex }.joined(separator: "\n")
        return pboard.setString(text, forType: .string)
    }
    private var boxes: [(rect: NSRect, info: CodeInfo)] = []
    private var files: [(rect: NSRect, info: FileInfo)] = []
    // How far down the last card reaches: past the text's end when a card ends the message.
    var cardsBottom: CGFloat { (files.map(\.rect.maxY).max() ?? 0) - textContainerOrigin.y }
    private var fileButtons: [[NSButton]] = []
    private var fileDone: (index: Int, action: Int)?
    private var buttons: [NSButton] = []
    private var hovered: Int?
    private var copied: Int?

    // Plain messages have no overlays at any width. Remember the empty
    // result across repeated layout passes until the attributed text changes.
    private var noOverlays = false

    private var overlayLayout: NSRect?

    func textReplaced() {
        noOverlays = false
        overlayLayout = nil
    }

    // After layout: where the code boxes are.
    func refreshCodeBoxes() {
        guard !noOverlays, let storage = textStorage, let layout = layoutManager, let container = textContainer else { return }
        // SwiftUI can measure the same text several times per frame.
        let geometry = NSRect(origin: textContainerOrigin, size: container.containerSize)
        guard geometry != overlayLayout else { return }
        overlayLayout = geometry
        var hasOverlayAttributes = false
        var found: [(NSRect, CodeInfo)] = []
        storage.enumerateAttribute(.tapChatCode, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard let info = value as? CodeInfo, range.length > 0 else { return }
            hasOverlayAttributes = true
            let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            guard glyphs.length > 0 else { return }
            // From its first and last lines (inside the block's padding: 28 pt
            // above, 10 below), across the full width.
            // Its first line's rect starts with the 28 pt above it, its last
            // line's ends with the 10 below.
            let first = layout.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil)
            let last = layout.lineFragmentRect(forGlyphAt: NSMaxRange(glyphs) - 1, effectiveRange: nil)
            let rect = NSRect(x: 0, y: first.minY, width: container.size.width, height: last.maxY - first.minY)
            found.append((rect.offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y), info))
        }
        boxes = found
        var cards: [(NSRect, FileInfo)] = []
        storage.enumerateAttribute(.tapChatFile, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard let info = value as? FileInfo, range.length > 0 else { return }
            hasOverlayAttributes = true
            let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            guard glyphs.length > 0 else { return }
            let first = layout.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil)
            // Below its name: the detail line and 12 pt of padding (the name's
            // own rect may or may not include that room, at the end of the text).
            let last = layout.lineFragmentUsedRect(forGlyphAt: NSMaxRange(glyphs) - 1, effectiveRange: nil)
            let rect = NSRect(x: 0, y: first.minY, width: container.size.width,
                              height: last.maxY + FileInfo.detailHeight + FileInfo.padding - first.minY)
            cards.append((rect.offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y), info))
        }
        files = cards
        noOverlays = !hasOverlayAttributes
        layoutFileButtons()
        layoutButtons()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        for card in files where card.rect.intersects(dirtyRect) {
            ChatStyle.boxFill.setFill()
            NSBezierPath(roundedRect: card.rect, xRadius: 10, yRadius: 10).fill()
            let icon = card.info.icon
            icon.draw(in: NSRect(x: card.rect.minX + 12, y: card.rect.midY - 16, width: 32, height: 32),
                      from: .zero, operation: .sourceOver, fraction: card.info.done ? 1 : 0.5, respectFlipped: true, hints: nil)
            (card.info.detail as NSString).draw(at: NSPoint(x: card.rect.minX + 54, y: card.rect.maxY - FileInfo.padding - FileInfo.detailHeight + 1),
                                                withAttributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor])
        }
        for box in boxes where box.rect.intersects(dirtyRect) {
            ChatStyle.boxFill.setFill()
            NSBezierPath(roundedRect: box.rect, xRadius: 10, yRadius: 10).fill()
            let label = box.info.language.isEmpty ? "code" : box.info.language
            (label as NSString).draw(at: NSPoint(x: box.rect.minX + 12, y: box.rect.minY + 8),
                                     withAttributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor])
        }
        super.draw(dirtyRect)
    }

    private func layoutButtons() {
        while buttons.count < boxes.count {
            let b = NSButton(title: "Copy", target: self, action: #selector(copyCode(_:)))
            b.isBordered = false
            b.font = .systemFont(ofSize: 11)
            b.contentTintColor = .secondaryLabelColor
            b.imagePosition = .imageLeading
            addSubview(b)
            buttons.append(b)
        }
        while buttons.count > boxes.count { buttons.removeLast().removeFromSuperview() }
        for (i, b) in buttons.enumerated() {
            b.tag = i
            let done = copied == i
            let title = done ? "Copied" : "Copy"
            if b.image == nil || b.title != title {
                b.title = title
                b.image = NSImage(systemSymbolName: done ? "checkmark" : "doc.on.doc", accessibilityDescription: nil)?
                    .withSymbolConfiguration(.init(pointSize: 10, weight: .regular))
                b.sizeToFit()
            }
            let r = boxes[i].rect
            b.setFrameOrigin(NSPoint(x: r.maxX - b.frame.width - 10, y: r.minY + 5))
            b.isHidden = hovered != i && !done
        }
    }

    // Each card's buttons: Open (or Copy, for files that aren't safe to open) and Save…, once written.
    private func layoutFileButtons() {
        while fileButtons.count < files.count {
            let row = (0..<2).map { k -> NSButton in
                let b = NSButton(title: "", target: self, action: #selector(fileAction(_:)))
                b.bezelStyle = .push
                b.controlSize = .small
                b.font = .systemFont(ofSize: 11)
                addSubview(b)
                return b
            }
            fileButtons.append(row)
        }
        while fileButtons.count > files.count { fileButtons.removeLast().forEach { $0.removeFromSuperview() } }
        for (i, row) in fileButtons.enumerated() {
            let info = files[i].info
            let titles = [info.canOpen ? "Open" : "Copy", "Save…"]
            var x = files[i].rect.maxX - 10
            for k in (0..<2).reversed() {
                let b = row[k]
                b.tag = i * 2 + k
                let done = fileDone.map { $0.index == i && $0.action == k } ?? false
                b.title = done ? (k == 0 && !info.canOpen ? "Copied" : "Saved") : titles[k]
                b.sizeToFit()
                x -= b.frame.width
                b.setFrameOrigin(NSPoint(x: x, y: files[i].rect.midY - b.frame.height / 2))
                x -= 4
                b.isHidden = !info.done
            }
        }
    }

    @objc private func fileAction(_ sender: NSButton) {
        let i = sender.tag / 2, k = sender.tag % 2
        guard files.indices.contains(i) else { return }
        let info = files[i].info
        var ok = false
        if k == 0 {
            if info.canOpen { info.open() } else { ok = info.copy() }
        } else {
            ok = info.save(from: window)
        }
        guard ok else { return }
        Haptics.confirm()
        fileDone = (i, k)
        layoutFileButtons()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { [weak self] in
            self?.fileDone = nil
            self?.layoutFileButtons()
        }
    }

    @objc private func copyCode(_ sender: NSButton) {
        guard boxes.indices.contains(sender.tag) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(boxes[sender.tag].info.code, forType: .string)
        Haptics.confirm()
        copied = sender.tag
        layoutButtons()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            self?.copied = nil
            self?.layoutButtons()
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas where area.owner === self && area.userInfo?["codeHover"] != nil { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: ["codeHover": true]))
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        let p = convert(event.locationInWindow, from: nil)
        let now = boxes.firstIndex { $0.rect.contains(p) }
        if now != hovered { hovered = now; layoutButtons() }
        if overPopup || overCard(p) { NSCursor.arrow.set() }
    }

    // The selection bar or reply box above this text, or a file card (but
    // its name, which can be selected): an arrow, like over any button.
    override func cursorUpdate(with event: NSEvent) {
        if overPopup || overCard(convert(event.locationInWindow, from: nil)) { NSCursor.arrow.set() } else { super.cursorUpdate(with: event) }
    }

    private func overCard(_ p: NSPoint) -> Bool {
        guard let card = files.first(where: { $0.rect.contains(p) }) else { return false }
        return !nameRect(card.info).contains(p)
    }

    // The card's name as laid out.
    private func nameRect(_ info: FileInfo) -> NSRect {
        guard let storage = textStorage, let layout = layoutManager, let container = textContainer else { return .zero }
        var found = NSRect.zero
        storage.enumerateAttribute(.tapChatFile, in: NSRange(location: 0, length: storage.length)) { value, range, stop in
            guard (value as? FileInfo) === info else { return }
            let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            found = layout.boundingRect(forGlyphRange: glyphs, in: container)
                .offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y).insetBy(dx: -2, dy: -2)
            stop.pointee = true
        }
        return found
    }

    // Right-click on a card: copy the file (as a sent attachment copies),
    // its text, open or save it.
    override func menu(for event: NSEvent) -> NSMenu? {
        let p = convert(event.locationInWindow, from: nil)
        guard let i = files.firstIndex(where: { $0.rect.contains(p) }), files[i].info.done else { return super.menu(for: event) }
        let info = files[i].info
        let menu = NSMenu()
        func item(_ title: String, _ action: @escaping () -> Void) {
            let m = NSMenuItem(title: title, action: #selector(CardMenuAction.run), keyEquivalent: "")
            let target = CardMenuAction(action)
            m.target = target
            m.representedObject = target
            menu.addItem(m)
        }
        item("Copy") { if info.copyFile() { Haptics.confirm() } }
        if info.isText { item("Copy Contents") { if info.copy() { Haptics.confirm() } } }
        menu.addItem(.separator())
        if info.canOpen { item("Open") { info.open() } }
        item("Save…") { [weak self] in _ = info.save(from: self?.window) }
        return menu
    }

    private var overPopup: Bool {
        guard let w = window, let model = (w.delegate as? PanelController)?.model, !model.popupFrames.isEmpty,
              let height = w.contentView?.bounds.height else { return false }
        let p = w.mouseLocationOutsideOfEventStream
        let point = CGPoint(x: p.x, y: height - p.y)
        return model.popupFrames.values.contains { $0.contains(point) }
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        if hovered != nil { hovered = nil; layoutButtons() }
    }
}

// A menu item's action as a closure (kept alive by the item).
final class CardMenuAction: NSObject {
    let action: () -> Void
    init(_ action: @escaping () -> Void) { self.action = action }
    @objc func run() { action() }
}

// Inline Markdown (bold, italic, code, links) in AppKit attributes.
func nsInline(_ a: AttributedString, size: CGFloat, weight: NSFont.Weight = .regular) -> NSMutableAttributedString {
    let out = NSMutableAttributedString()
    for run in a.runs {
        let intent = run.inlinePresentationIntent ?? []
        var font = intent.contains(.code) ? NSFont.monospacedSystemFont(ofSize: size - 1, weight: weight) : NSFont.systemFont(ofSize: size, weight: weight)
        var traits: NSFontDescriptor.SymbolicTraits = []
        if intent.contains(.stronglyEmphasized) { traits.insert(.bold) }
        if intent.contains(.emphasized) { traits.insert(.italic) }
        if !traits.isEmpty { font = NSFont(descriptor: font.fontDescriptor.withSymbolicTraits(traits), size: font.pointSize) ?? font }
        if let link = run.link, let tex = latex(fromMathLink: link) {
            if let math = mathString(tex, size: size, display: false) { out.append(math); continue }
            // Doesn't parse: the LaTeX as written.
            out.append(NSAttributedString(string: tex, attributes: [.font: NSFont.monospacedSystemFont(ofSize: size - 1, weight: .regular),
                                                                     .foregroundColor: NSColor.secondaryLabelColor]))
            continue
        }
        var attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: ChatStyle.answerText]
        if let link = run.link { attrs[.link] = link }
        if intent.contains(.strikethrough) { attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        out.append(NSAttributedString(string: String(a[run.range].characters), attributes: attrs))
    }
    return out
}

// A list as one text: each item a paragraph with its marker hanging in the
// margin (right-aligned, then the text at a tab), wrapped lines indented.
func listText(_ items: [MDListItem]) -> NSAttributedString {
    let out = NSMutableAttributedString()
    for (n, item) in items.enumerated() {
        let indent = CGFloat(item.indent) * 16
        let para = NSMutableParagraphStyle()
        para.firstLineHeadIndent = indent
        para.headIndent = indent + 20
        para.tabStops = [NSTextTab(textAlignment: .right, location: indent + 14), NSTextTab(textAlignment: .left, location: indent + 20)]
        para.lineSpacing = 3
        para.paragraphSpacing = 2
        let start = out.length
        out.append(NSAttributedString(string: "\t\(item.marker)\t", attributes: [
            .font: NSFont.systemFont(ofSize: 14), .foregroundColor: ChatStyle.textTint ?? (ChatStyle.storedMoreContrast ? ChatStyle.answerText : NSColor.secondaryLabelColor)]))
        out.append(nsInline(item.text, size: 14))
        if n < items.count - 1 { out.append(NSAttributedString(string: "\n", attributes: [.font: NSFont.systemFont(ofSize: 14)])) }
        out.addAttribute(.paragraphStyle, value: para, range: NSRange(location: start, length: out.length - start))
    }
    return out
}

// A table as a real text table (NSTextTable): each cell a paragraph in its
// column, wrapping inside it; columns as wide as their widest cell allows
// (at least 12% each); the header bold with a hairline under it.
private let unbroken = try! NSRegularExpression(pattern: "\\S+")

func tableText(_ rows: [[AttributedString]]) -> NSAttributedString {
    // A jagged table with one very wide row otherwise creates rows × columns
    // text blocks, mostly empty. Preserve each cell in selectable tab-separated rows.
    let width = rows.lazy.map(\.count).max() ?? 0
    if width > 16 || width > 4096 / max(rows.count, 1) {
        let lines = rows.map { row in row.map { String($0.characters) }.joined(separator: "\t") }
        return NSAttributedString(string: lines.joined(separator: "\n"),
                                  attributes: [.font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular),
                                               .foregroundColor: NSColor.labelColor])
    }
    let cells = rows.enumerated().map { r, row in row.map { nsInline($0, size: 13, weight: r == 0 ? .semibold : .regular) } }
    let columns = cells.map(\.count).max() ?? 0
    guard columns > 0 else { return NSAttributedString() }
    // Each column's widest cell, and its longest word (which mustn't break).
    var natural = [CGFloat](repeating: 1, count: columns)
    var word = [CGFloat](repeating: 0, count: columns)
    for row in cells {
        for (c, cell) in row.enumerated() {
            natural[c] = max(natural[c], min(360, ceil(cell.size().width)))
            // Space-separated chunks: "read_food_diary(file)" is one.
            let text = cell.string as NSString
            for m in unbroken.matches(in: cell.string, range: NSRange(location: 0, length: text.length)) {
                word[c] = max(word[c], min(300, ceil(cell.attributedSubstring(from: m.range).size().width)))
            }
        }
    }
    // Shares of the width by widest cell; at least room for the longest word
    // (and the 14 pt gap) in a narrowish window (380 pt), and 12%.
    let totalWidth = natural.reduce(0, +)
    var share = natural.map { $0 / totalWidth * 100 }
    share = zip(share, word).map { max($0, 12, ($1 + 16) / 380 * 100) }
    let totalShare = share.reduce(0, +)
    share = share.map { $0 / totalShare * 100 }
    let table = NSTextTable()
    table.numberOfColumns = columns
    table.layoutAlgorithm = .automaticLayoutAlgorithm
    table.collapsesBorders = true
    let out = NSMutableAttributedString()
    for (r, row) in cells.enumerated() {
        for c in 0..<columns {
            let block = NSTextTableBlock(table: table, startingRow: r, rowSpan: 1, startingColumn: c, columnSpan: 1)
            block.setValue(share[c], type: .percentageValueType, for: .width)
            block.setWidth(c == columns - 1 ? 0 : 14, type: .absoluteValueType, for: .padding, edge: .maxX)
            block.setWidth(r == 0 ? 5 : 3, type: .absoluteValueType, for: .padding, edge: .maxY)
            if r == 1 { block.setWidth(3, type: .absoluteValueType, for: .padding, edge: .minY) }
            if r == 0 {
                block.setWidth(0.5, type: .absoluteValueType, for: .border, edge: .maxY)
                block.setBorderColor(.separatorColor, for: .maxY)
            }
            let p = NSMutableParagraphStyle()
            p.textBlocks = [block]
            let cell = c < row.count ? NSMutableAttributedString(attributedString: row[c]) : NSMutableAttributedString(string: "")
            if cell.length == 0 { cell.append(NSAttributedString(string: " ", attributes: [.font: NSFont.systemFont(ofSize: 13)])) }
            let last = r == cells.count - 1 && c == columns - 1
            if !last { cell.append(NSAttributedString(string: "\n", attributes: [.font: NSFont.systemFont(ofSize: 13)])) }
            cell.addAttribute(.paragraphStyle, value: p, range: NSRange(location: 0, length: cell.length))
            out.append(cell)
        }
    }
    out.addAttribute(.tapChatTable, value: table, range: NSRange(location: 0, length: out.length))
    return out
}

// Read-only, selectable text drawn by AppKit, as tall as it needs at the
// width it's given (or as wide as its lines, with `wraps` off).
struct SelectableText: NSViewRepresentable {
    var text: NSAttributedString?
    var wraps = true
    var messageID: UUID?
    var group: TextGroup?

    final class Coordinator {
        private var previous: [MDBlock] = []
        private var ends: [Int] = []
        private var fade = 0
        private var colors = ChatStyle.shared.version

        // Stable parsed blocks are shared by identity. Keep their TextKit
        // storage intact and assemble just the changing suffix. Include any
        // block touched by the old or new fade, even after a rewrite.
        func update(_ storage: NSTextStorage, group: TextGroup) -> Bool {
            let blocks = group.blocks
            let marked = !group.highlights.isEmpty || !group.answerHighlights.isEmpty
            let version = ChatStyle.shared.version
            // While the last few letters brighten, the Markdown and glyph
            // positions are unchanged. Only restore the old tail's colors.
            if !marked, version == colors, ends.last == storage.length,
               blocks.count == 1, previous.first === blocks[0],
               case .paragraph = blocks[0].kind {
                let n = min(group.fadeTail, storage.length)
                let old = min(fade, storage.length)
                fade = group.fadeTail
                guard n != old else { return false }
                storage.beginEditing()
                if old > n {
                    let restored = NSRange(location: storage.length - old, length: old - n)
                    blocks[0].ns.enumerateAttribute(.foregroundColor, in: restored) { color, span, _ in
                        if let color { storage.addAttribute(.foregroundColor, value: color, range: span) }
                        else { storage.removeAttribute(.foregroundColor, range: span) }
                    }
                }
                applyAnswerFade(storage, length: n)
                storage.endEditing()
                return false   // No replaced characters or changed overlays.
            }
            var keep = 0
            if !marked, version == colors, ends.last == storage.length {
                while keep < min(previous.count, blocks.count), previous[keep] === blocks[keep] {
                    keep += 1
                }
                // Even deleting the entire suffix can move the fade into
                // the retained prefix. Include enough text for either fade.
                let limit = (keep == 0 ? 0 : ends[keep - 1]) - max(fade, group.fadeTail)
                while keep > 0, ends[keep - 1] > limit { keep -= 1 }
            }
            let offset = keep == 0 ? 0 : ends[keep - 1]
            ends.removeLast(ends.count - keep)
            let suffix = TextGroup.renderedText(from: blocks, startingAt: keep) { length in
                if !marked { self.ends.append(offset + length) }
            }
            let replacement = styled(suffix, highlights: group.highlights,
                                     answerHighlights: group.answerHighlights, fadeTail: group.fadeTail)
            previous = marked ? [] : blocks
            colors = version
            fade = group.fadeTail
            let old = NSRange(location: offset, length: storage.length - offset)
            if old.length == replacement.length, storage.attributedSubstring(from: old).isEqual(to: replacement) {
                return false
            }
            storage.replaceCharacters(in: old, with: replacement)
            return true
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> MessageTextView {
        let tv = MessageTextView(usingTextLayoutManager: false)
        tv.messageID = messageID
        tv.isEditable = false
        tv.isSelectable = true
        tv.drawsBackground = false
        tv.textContainerInset = .zero
        tv.textContainer?.lineFragmentPadding = 0
        tv.textContainer?.widthTracksTextView = false
        tv.isVerticallyResizable = false
        tv.isHorizontallyResizable = false
        updateNSView(tv, context: context)
        return tv
    }

    func updateNSView(_ tv: MessageTextView, context: Context) {
        tv.messageID = messageID
        guard let storage = tv.textStorage else { return }
        if let group {
            if context.coordinator.update(storage, group: group) { tv.textReplaced() }
        } else if let text, !storage.isEqual(to: text) {
            tv.textReplaced()
            storage.setAttributedString(text)
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView tv: MessageTextView, context: Context) -> CGSize? {
        guard let container = tv.textContainer, let layout = tv.layoutManager else { return nil }
        let width = wraps ? (proposal.width ?? 400) : 100_000
        let size = NSSize(width: width, height: .greatestFiniteMagnitude)
        if container.containerSize != size { container.containerSize = size }
        layout.ensureLayout(for: container)
        tv.refreshCodeBoxes()
        let used = layout.usedRect(for: container)
        let height = max(used.height, tv.cardsBottom)
        return CGSize(width: wraps ? width : ceil(used.width), height: ceil(height))
    }
}

// A parsed block, inline styles resolved. A class: views compare blocks by
// identity, which is free, and a block parsed once is shared from then on.
final class MDBlock: @unchecked Sendable {
    enum Kind {
        case paragraph(AttributedString)
        case heading(Int, AttributedString)
        case list([MDListItem])
        case quote(AttributedString)
        case code(String, String)
        // A file the model wrote (```file:name): its name, contents, and whether its block is closed.
        case file(String, String, Bool)
        case table([[AttributedString]])
        case rule
        case math(String)
    }
    let kind: Kind
    // A code block whose closing ``` hasn't come yet (still streaming in).
    var open = false
    init(_ kind: Kind, open: Bool = false) { self.kind = kind; self.open = open }
    // In AppKit attributes (TextGroup), made on first use, on the main thread.
    lazy var ns: NSAttributedString = makeNS()

    // Its text as drawn, one string per Text view (each is selected on its own).
    var plainTexts: [String] {
        switch kind {
        case .paragraph(let s), .heading(_, let s), .quote(let s): return [String(s.characters)]
        case .list(let items): return [listText(items).string]
        case .code(_, let code): return [code]
        case .file(let name, _, _): return [name]
        case .table(let rows): return [tableText(rows).string]
        case .rule: return []
        case .math(let tex): return [tex]
        }
    }
}

struct MDListItem {
    var marker: String
    var text: AttributedString
    var indent: Int
}

func inlineMarkdown(_ s: String) -> AttributedString {
    func md(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
    }
    // Multi-megabyte unbroken lines (e.g. JSON) need neither math tokenization
    // nor Markdown's inline parser. Keep every character selectable.
    if s.utf8.count > 512 * 1024 && !s.utf8.contains(10) { return AttributedString(s) }
    // A single line of ordinary prose has no Markdown delimiters, escapes,
    // entities, math or automatic links. Keep the parser for ambiguous input.
    if !s.utf8.contains(where: { byte in
        switch byte {
        case 0...31, 36, 38, 42, 58, 60, 62, 64, 91...93, 95, 96, 126: return true
        default: return false
        }
    }) && !s.contains("www.") && !s.contains("WWW.") {
        return AttributedString(s)
    }
    let parts = mathSegments(s)
    guard parts.contains(where: \.isMath) else { return md(s) }
    // Formulas stand in as tokens while the Markdown is parsed (it would eat
    // their backslashes, underscores and asterisks), so bold or italics
    // around one still work; then each token becomes its formula.
    var source = ""
    var formulas: [String] = []
    for part in parts {
        if part.isMath {
            source += "\u{E000}\(formulas.count)\u{E001}"
            formulas.append(part.text)
        } else {
            source += part.text
        }
    }
    var out = md(source)
    for (k, tex) in formulas.enumerated().reversed() {
        guard let r = out.range(of: "\u{E000}\(k)\u{E001}") else { continue }
        var m = AttributedString(tex)
        m.link = mathLink(tex)
        out.replaceSubrange(r, with: m)
    }
    return out
}

// The blocks of `text`, plus a checkpoint: `stableCount` blocks lie wholly
// before UTF-8 offset `stableEnd`, where the parser is between blocks and no
// later text can change them. A streaming answer only grows, so next time
// only the text after that offset needs parsing.
struct ParseResult {
    var blocks: [MDBlock]
    var stableCount: Int
    var stableEnd: Int
}

func parseBlocks(_ text: Substring) -> ParseResult {
    if text.utf8.count > 512 * 1024, !text.utf8.contains(10), text.first == "{" || text.first == "[" {
        return ParseResult(blocks: [MDBlock(.paragraph(AttributedString(String(text))))], stableCount: 0, stableEnd: 0)
    }
    var blocks: [MDBlock] = []
    var para: [Substring] = []
    var list: [(marker: String, text: String, indent: Int)] = []
    var quote: [String] = []
    var table: [[String]] = []
    let lines = text.split(omittingEmptySubsequences: false) { $0 == "\n" || $0 == "\r\n" }
    var stableCount = 0, stableEnd = 0
    var i = 0

    func flush() {
        if !para.isEmpty { blocks.append(MDBlock(.paragraph(inlineMarkdown(para.joined(separator: "\n"))))); para = [] }
        if !list.isEmpty {
            blocks.append(MDBlock(.list(list.map { MDListItem(marker: $0.marker, text: inlineMarkdown($0.text), indent: $0.indent) })))
            list = []
        }
        if !quote.isEmpty { blocks.append(MDBlock(.quote(inlineMarkdown(quote.joined(separator: "\n"))))); quote = [] }
        if !table.isEmpty { blocks.append(MDBlock(.table(table.map { $0.map(inlineMarkdown) }))); table = [] }
    }
    // After line `last` the parser holds nothing: if that line is complete
    // (a newline follows it), everything so far is final.
    func checkpoint(after last: Int) {
        guard last < lines.count - 1, para.isEmpty, list.isEmpty, quote.isEmpty, table.isEmpty else { return }
        stableCount = blocks.count
        stableEnd = text.utf8.distance(from: text.startIndex, to: lines[last + 1].startIndex)
    }

    while i < lines.count {
        let line = lines[i]
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("```") {
            flush()
            let lang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
            var code: [Substring] = []
            i += 1
            while i < lines.count, !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                code.append(lines[i])
                i += 1
            }
            if lang.lowercased().hasPrefix("file:") {
                let name = String(lang.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                blocks.append(MDBlock(.file(name, code.joined(separator: "\n"), i < lines.count)))
            } else {
                blocks.append(MDBlock(.code(lang, code.joined(separator: "\n")), open: i >= lines.count))
            }
            // Closed: final once the closing line is complete.
            if i < lines.count { checkpoint(after: i) }
            i += 1
            continue
        }
        // A formula on lines of its own: \[ … \] or $$ … $$, opened on a line
        // by itself or whole on one line.
        if let (open, close) = [("\\[", "\\]"), ("$$", "$$")].first(where: { trimmed.hasPrefix($0.0) }),
           trimmed == open || (trimmed.hasSuffix(close) && trimmed.count > open.count + close.count) {
            flush()
            var body = ""
            var closed = false
            if trimmed != open {
                body = String(trimmed.dropFirst(open.count).dropLast(close.count))
                closed = true
            } else {
                var parts: [String] = []
                while i + 1 < lines.count {
                    i += 1
                    let t = lines[i].trimmingCharacters(in: .whitespaces)
                    if t.hasSuffix(close) { parts.append(String(t.dropLast(close.count))); closed = true; break }
                    parts.append(t)
                }
                body = parts.joined(separator: "\n")
            }
            body = body.trimmingCharacters(in: .whitespacesAndNewlines)
            if !body.isEmpty { blocks.append(MDBlock(.math(body))) }
            // Still open while streaming: not final yet.
            if closed { checkpoint(after: i) }
            i += 1
            continue
        }
        if trimmed.isEmpty {
            flush()
        } else if let m = trimmed.firstMatch(of: #/^(#{1,6})\s+(.*)$/#) {
            flush()
            blocks.append(MDBlock(.heading(m.1.count, inlineMarkdown(String(m.2)))))
        } else if trimmed.firstMatch(of: #/^([-*_])(\s*\1){2,}$/#) != nil {
            flush()
            blocks.append(MDBlock(.rule))
        } else if trimmed.hasPrefix("|") {
            if !para.isEmpty || !list.isEmpty || !quote.isEmpty { flush() }
            let cells = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "|"))
                .components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
            if !cells.allSatisfy({ $0.firstMatch(of: #/^:?-+:?$/#) != nil }) { table.append(cells) }
        } else if let m = line.firstMatch(of: #/^(\s*)([-*+]|\d+[.)])\s+(.*)$/#) {
            if !para.isEmpty || !quote.isEmpty || !table.isEmpty { flush() }
            let marker = ["-", "*", "+"].contains(String(m.2)) ? "•" : String(m.2)
            list.append((marker, String(m.3), m.1.count / 2))
        } else if trimmed.hasPrefix(">") {
            if !para.isEmpty || !list.isEmpty || !table.isEmpty { flush() }
            quote.append(String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces))
        } else if !list.isEmpty, line.hasPrefix("  ") {
            list[list.count - 1].text += " " + trimmed
        } else {
            if !list.isEmpty || !quote.isEmpty || !table.isEmpty { flush() }
            para.append(line)
        }
        checkpoint(after: i)
        i += 1
    }
    flush()
    return ParseResult(blocks: blocks, stableCount: stableCount, stableEnd: stableEnd)
}

// A message's parsed text, updated as it grows.
final class MarkdownDocument {
    private(set) var text = ""
    private(set) var blocks: [MDBlock] = []
    // Blocks that can't change while the text only grows, and where they end.
    private var stable: [MDBlock] = []
    private var stableEnd = 0

    init() {}

    init(text: String, parsed: ParseResult) {
        self.text = text
        blocks = parsed.blocks
        stable = Array(parsed.blocks.prefix(parsed.stableCount))
        stableEnd = parsed.stableEnd
    }

    func update(_ new: String) -> [MDBlock] {
        if new == text { return blocks }
        // Still the same up to the checkpoint (the text grew): parse the rest.
        // Anything else (an edit): parse it all.
        if stableEnd > 0, !(new.utf8.count >= stableEnd && new.utf8.prefix(stableEnd).elementsEqual(text.utf8.prefix(stableEnd))) {
            stable = []
            stableEnd = 0
        }
        let utf8 = new.utf8
        let from = utf8.index(utf8.startIndex, offsetBy: stableEnd)
        let rest = parseBlocks(new[from...])
        blocks = stable + rest.blocks
        stable += rest.blocks.prefix(rest.stableCount)
        stableEnd += rest.stableEnd
        text = new
        return blocks
    }
}

// Parsed messages, by id. Bounded; emptied when the window hides.
final class MarkdownCache {
    static let shared = MarkdownCache()
    private var docs: [UUID: MarkdownDocument] = [:]
    private var order: [UUID] = []
    private let limit = 160
    private var preparation: BlockOperation?

    func blocks(for id: UUID, text: String) -> [MDBlock] {
        if let doc = docs[id] { return doc.update(text) }
        let doc = MarkdownDocument()
        insert(id, doc)
        return doc.update(text)
    }

    func contains(_ id: UUID) -> Bool { docs[id] != nil }

    func insert(_ id: UUID, _ doc: MarkdownDocument) {
        if docs[id] == nil { order.append(id) }
        docs[id] = doc
        if order.count > limit {
            let drop = order.prefix(order.count - limit)
            for old in drop { docs[old] = nil }
            order.removeFirst(drop.count)
        }
    }

    func cancelPreparation() {
        preparation?.cancel()
        preparation = nil
    }

    func removeAll() {
        cancelPreparation()
        docs = [:]
        order = []
    }

    // Warm the nearby answers only. A new chat, closing the window or
    // changing styles invalidates both queued work and pending deliveries.
    func prepare(_ messages: [Message]) {
        cancelPreparation()
        var todo: [(UUID, String)] = []
        var bytes = 0
        let nearby = messages.reversed().lazy.filter { $0.role == .assistant && !$0.text.isEmpty }.prefix(32)
        for message in nearby {
            guard !contains(message.id) else { continue }
            bytes += message.text.utf8.count
            if bytes > 512 * 1024 { break }
            todo.append((message.id, message.text))
        }
        guard !todo.isEmpty else { return }
        let operation = BlockOperation()
        preparation = operation
        operation.addExecutionBlock { [weak operation, weak self, todo] in
            for (id, text) in todo {
                guard operation?.isCancelled == false else { return }
                let parsed = autoreleasepool { parseBlocks(Substring(text)) }
                DispatchQueue.main.async { [weak operation, weak self] in
                    guard let self, let operation, self.preparation === operation, !self.contains(id) else { return }
                    self.insert(id, MarkdownDocument(text: text, parsed: parsed))
                }
            }
            DispatchQueue.main.async { [weak operation, weak self] in
                if let self, self.preparation === operation { self.preparation = nil }
            }
        }
        DispatchQueue.global(qos: .userInitiated).async { operation.start() }
    }
}
