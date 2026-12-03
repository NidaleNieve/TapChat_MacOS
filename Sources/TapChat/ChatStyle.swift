import AppKit
import SwiftUI

// How the chat is colored (Settings → Appearance → Colors): your messages'
// color, colored code, and colored headings, inline code and quotes. All but
// the stronger gray of your messages are choices, easy to turn off again.
//
// Read from any thread (answers are parsed in the background), so the values
// live in UserDefaults; `ChatStyle.shared.version` changes when they do, which
// redraws the chat (MarkdownView reads it), with answers styled again.
enum ChatColor: String, CaseIterable, Identifiable {
    case gray, accent, blue, indigo, purple, pink, orange, green, teal
    var id: String { rawValue }

    var title: String {
        switch self {
        case .gray: "Gray"
        case .accent: "System Accent"
        default: rawValue.capitalized
        }
    }

    // nil for gray (no color).
    var nsColor: NSColor? {
        switch self {
        case .gray: nil
        case .accent: .controlAccentColor
        case .blue: .systemBlue
        case .purple: .systemPurple
        case .pink: .systemPink
        case .indigo: .systemIndigo
        case .orange: .systemOrange
        case .green: .systemGreen
        case .teal: .systemTeal
        }
    }
}

@Observable final class ChatStyle {
    static let shared = ChatStyle()
    // Bumped when anything that colors answers changes.
    private(set) var version = 0

    var color: ChatColor = ChatStyle.storedColor {
        didSet { UserDefaults.standard.set(color.rawValue, forKey: "chatColor"); restyle() }
    }
    var solid: Bool = UserDefaults.standard.bool(forKey: "chatBubbleSolid") {
        didSet { UserDefaults.standard.set(solid, forKey: "chatBubbleSolid") }
    }
    var codeColors: Bool = ChatStyle.storedCodeColors {
        didSet { UserDefaults.standard.set(codeColors, forKey: "codeColors"); restyle() }
    }
    var colorfulText: Bool = ChatStyle.storedColorfulText {
        didSet { UserDefaults.standard.set(colorfulText, forKey: "colorfulText"); restyle() }
    }

    private func restyle() {
        MarkdownCache.shared.removeAll()
        version += 1
    }

    // For styling off the main thread.
    static var storedColor: ChatColor { UserDefaults.standard.string(forKey: "chatColor").flatMap(ChatColor.init) ?? .gray }
    static var storedCodeColors: Bool { UserDefaults.standard.object(forKey: "codeColors") as? Bool ?? true }
    static var storedColorfulText: Bool { UserDefaults.standard.bool(forKey: "colorfulText") }

    // The color headings, inline code and quote bars take when colorful text
    // is on: the chosen color, or the system accent with gray.
    static var textTint: NSColor? {
        guard storedColorfulText else { return nil }
        return storedColor.nsColor ?? .controlAccentColor
    }
}

// MARK: Your messages

// Your messages' bubble. Gray by default, but clearly set apart from the
// window (it was a faint 8%); or a soft tint of a color, or solid with white text.
struct UserBubbleStyle {
    let fill: Color
    let text: Color?

    static var current: UserBubbleStyle {
        let s = ChatStyle.shared
        guard let c = s.color.nsColor else {
            return UserBubbleStyle(fill: Color(nsColor: Self.gray), text: nil)
        }
        if s.solid { return UserBubbleStyle(fill: Color(nsColor: c), text: .white) }
        return UserBubbleStyle(fill: Color(nsColor: c).opacity(0.24), text: nil)
    }

    private static let gray = NSColor(name: nil) { a in
        a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(white: 1, alpha: 0.16) : NSColor(white: 0, alpha: 0.11)
    }
}

// MARK: Settings

struct ChatColorSettings: View {
    @Bindable private var style = ChatStyle.shared

    var body: some View {
        Section("Colors") {
            LabeledContent("Your messages") {
                HStack(spacing: 6) {
                    ForEach(ChatColor.allCases) { c in
                        Button { style.color = c } label: {
                            Circle()
                                .fill(c.nsColor.map { Color(nsColor: $0) } ?? Color.secondary.opacity(0.45))
                                .frame(width: 16, height: 16)
                                .overlay(Circle().stroke(Color.primary.opacity(style.color == c ? 0.85 : 0), lineWidth: 2).padding(-3))
                        }
                        .buttonStyle(.plain)
                        .help(c.title)
                    }
                }
                .padding(.vertical, 3)
            }
            if style.color != .gray {
                Picker("Bubble", selection: $style.solid) {
                    Text("Soft").tag(false)
                    Text("Solid").tag(true)
                }
                .pickerStyle(.segmented)
                .fixedSize()
            }
            Toggle(isOn: $style.codeColors) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Colored code")
                    Text("Keywords, strings, numbers and comments in code blocks, each in its own color.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Toggle(isOn: $style.colorfulText) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Colored text in answers")
                    Text("Headings, inline code, list markers and quotes in \(style.color == .gray ? "your accent color" : "the color above").")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            ChatColorPreview()
        }
    }
}

// A small sample of a chat with the colors chosen.
struct ChatColorPreview: View {
    var body: some View {
        let style = ChatStyle.shared
        let bubble = UserBubbleStyle.current
        let tint = style.colorfulText ? Color(nsColor: style.color.nsColor ?? .controlAccentColor) : Color.primary
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Spacer()
                Text("How do I loop in Python?")
                    .font(.system(size: 12))
                    .foregroundStyle(bubble.text ?? .primary)
                    .padding(.horizontal, 11).padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 14).fill(bubble.fill))
            }
            Text("Looping").font(.system(size: 13, weight: .semibold)).foregroundStyle(tint)
            (Text("Use ") + Text("for").font(.system(size: 11.5, design: .monospaced)).foregroundColor(style.colorfulText ? tint : .primary)
                + Text(" over any list:")).font(.system(size: 12))
            Text(AttributedString(highlightedCode("for name in names:  # each one\n    print(f\"Hi {name}\", 3)", language: "python", size: 11.5)))
                .padding(.horizontal, 10).padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.06)))
        }
        .padding(.vertical, 4)
        .allowsHitTesting(false)
    }
}

// MARK: Code colors

// Code, colored when "Colored code" is on: keywords, strings, numbers,
// comments, types, function names and attributes, for common languages (and
// a sensible guess for others). A quick scan, not a full parser; colors that
// suit both light and dark.
func highlightedCode(_ code: String, language: String, size: CGFloat = 12.5) -> NSAttributedString {
    let out = NSMutableAttributedString(string: code, attributes: [
        .font: NSFont.monospacedSystemFont(ofSize: size, weight: .regular), .foregroundColor: NSColor.labelColor,
    ])
    guard ChatStyle.storedCodeColors else { return out }
    for (range, kind) in CodeScanner.tokens(code, language: language) {
        out.addAttribute(.foregroundColor, value: kind.color, range: range)
    }
    return out
}

enum CodeToken {
    case keyword, string, number, comment, type, function, attribute

    var color: NSColor {
        switch self {
        case .keyword: Self.keywordColor
        case .string: Self.stringColor
        case .number: Self.numberColor
        case .comment: Self.commentColor
        case .type: Self.typeColor
        case .function: Self.functionColor
        case .attribute: Self.attributeColor
        }
    }

    // (light, dark), close to Xcode's default themes.
    private static func pair(_ light: UInt32, _ dark: UInt32) -> NSColor {
        func c(_ v: UInt32) -> NSColor {
            NSColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255, alpha: 1)
        }
        let l = c(light), d = c(dark)
        return NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? d : l }
    }
    private static let keywordColor = pair(0x9B2393, 0xFC5FA3)
    private static let stringColor = pair(0xC41A16, 0xFC6A5D)
    private static let numberColor = pair(0x1C00CF, 0xD0BF69)
    private static let commentColor = pair(0x5D6C79, 0x7F8C98)
    private static let typeColor = pair(0x0B4F79, 0x5DD8FF)
    private static let functionColor = pair(0x326D74, 0x67B7A4)
    private static let attributeColor = pair(0x815F03, 0xBF8555)
}

enum CodeScanner {
    private struct Lang {
        var line: [String] = []                 // line comments
        var block: [(String, String)] = []      // block comments
        var quotes: [Character] = ["\"", "'"]
        var triple = false                      // """ … """ (and ''' in Python)
        var keywords: Set<String> = []
        var caps = true                         // Capitalized names are types
        var markup = false                      // HTML / XML
        // The comment markers as UTF-16, made once (not on every character).
        var lineU: [[UInt16]] { line.map { Array($0.utf16) } }
        var blockU: [([UInt16], [UInt16])] { block.map { (Array($0.0.utf16), Array($0.1.utf16)) } }
    }
    private static let common = cFamily.union(python).union(js).union(swift)

    private static let cFamily = Set("if else for while do switch case default break continue return goto sizeof typedef struct union enum static const extern void int char short long float double signed unsigned bool true false NULL nullptr auto register volatile inline class public private protected virtual template typename namespace using new delete this throw try catch operator friend".split(separator: " ").map(String.init))
    private static let swift = Set("let var func if else guard for in while repeat return break continue switch case default where class struct enum protocol extension import init deinit self Self super nil true false try catch throw throws rethrows async await do defer is as some any static private fileprivate internal public open final override mutating lazy weak unowned inout typealias associatedtype subscript get set willSet didSet convenience required optional indirect".split(separator: " ").map(String.init))
    private static let python = Set("def class return if elif else for while in not and or is None True False import from as with try except finally raise pass break continue lambda yield global nonlocal assert del async await match case self print len range".split(separator: " ").map(String.init))
    private static let js = Set("function const let var if else for while do return break continue switch case default new delete typeof instanceof in of class extends super this null undefined true false try catch finally throw async await yield import export from as interface type enum implements public private protected readonly static void any number string boolean never unknown keyof".split(separator: " ").map(String.init))
    private static let rust = Set("fn let mut const static if else match for while loop in return break continue struct enum impl trait pub use mod crate self Self super as where ref move dyn unsafe async await true false Some None Ok Err type".split(separator: " ").map(String.init))
    private static let go = Set("func var const type struct interface map chan package import if else for range return break continue switch case default go defer select fallthrough nil true false make new len append".split(separator: " ").map(String.init))
    private static let java = Set("class interface enum extends implements public private protected static final abstract void int long double float boolean char byte short new return if else for while do switch case default break continue try catch finally throw throws this super null true false import package var val fun object when is in as override data sealed suspend".split(separator: " ").map(String.init))
    private static let ruby = Set("def end class module if elsif else unless while until for in do return yield begin rescue ensure raise nil true false self and or not then case when require attr_accessor puts".split(separator: " ").map(String.init))
    private static let shell = Set("if then else elif fi for while until do done case esac in function return local export echo exit set unset source alias cd sudo".split(separator: " ").map(String.init))
    private static let sql = Set("select from where insert into values update set delete create table drop alter add index primary key foreign references join inner left right outer on group by order having limit offset as and or not null is in like distinct count sum avg min max union all case when then else end with returning default".split(separator: " ").map(String.init))

    private static func lang(_ name: String) -> Lang {
        switch name.lowercased() {
        case "swift": return Lang(line: ["//"], block: [("/*", "*/")], triple: true, keywords: swift)
        case "python", "py", "python3": return Lang(line: ["#"], triple: true, keywords: python)
        case "js", "javascript", "jsx", "ts", "typescript", "tsx", "mjs":
            return Lang(line: ["//"], block: [("/*", "*/")], quotes: ["\"", "'", "`"], keywords: js)
        case "rust", "rs": return Lang(line: ["//"], block: [("/*", "*/")], quotes: ["\""], keywords: rust)
        case "go", "golang": return Lang(line: ["//"], block: [("/*", "*/")], quotes: ["\"", "'", "`"], keywords: go)
        case "java", "kotlin", "kt", "scala", "dart", "cs", "csharp", "c#":
            return Lang(line: ["//"], block: [("/*", "*/")], triple: true, keywords: java)
        case "c", "h", "cpp", "c++", "hpp", "cc", "objc", "objective-c", "m", "mm", "php":
            return Lang(line: ["//"], block: [("/*", "*/")], keywords: cFamily)
        case "ruby", "rb": return Lang(line: ["#"], keywords: ruby)
        case "sh", "bash", "zsh", "shell", "console", "fish", "powershell", "ps1":
            return Lang(line: ["#"], quotes: ["\"", "'"], keywords: shell, caps: false)
        case "sql", "postgres", "postgresql", "mysql", "sqlite":
            return Lang(line: ["--"], block: [("/*", "*/")], keywords: sql, caps: false)
        case "yaml", "yml", "toml", "ini", "dockerfile", "makefile", "r":
            return Lang(line: ["#"], keywords: [], caps: false)
        case "json", "jsonc": return Lang(line: ["//"], quotes: ["\""], keywords: ["true", "false", "null"], caps: false)
        case "css", "scss", "less": return Lang(block: [("/*", "*/")], keywords: [], caps: false)
        case "html", "xml", "svg", "plist", "vue", "xhtml": return Lang(block: [("<!--", "-->")], quotes: ["\""], caps: false, markup: true)
        case "text", "txt", "plain", "plaintext", "output", "log": return Lang(quotes: [], caps: false)
        default:
            // Unknown or none: the common ground.
            return Lang(line: ["//", "#"], block: [("/*", "*/")], quotes: ["\"", "'", "`"],
                        keywords: common, caps: true)
        }
    }

    // Long code is left plain past this (a quick scan stays quick).
    private static let maxLength = 80_000

    static func tokens(_ code: String, language: String) -> [(NSRange, CodeToken)] {
        let s = Array(code.utf16)
        guard !s.isEmpty, s.count <= maxLength else { return [] }
        let lower = language.lowercased()
        return scan(s, from: 0, language: language, lower: lower, keyed: lower.hasPrefix("json") || lower == "yaml" || lower == "yml")
    }

    private static func scan(_ s: [UInt16], from: Int, language: String, lower: String, keyed: Bool) -> [(NSRange, CodeToken)] {
        let l = lang(language)
        let sqlCase = l.keywords == sql
        let lineU = l.lineU, blockU = l.blockU
        var out: [(NSRange, CodeToken)] = []
        var i = from
        let n = s.count
        func starts(_ u: [UInt16], at j: Int) -> Bool {
            guard j + u.count <= n, s[j] == u[0] else { return false }
            for k in 1..<max(1, u.count) where s[j + k] != u[k] { return false }
            return true
        }
        func isIdentStart(_ c: UInt16) -> Bool { (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95 || c > 127 }
        func isIdent(_ c: UInt16) -> Bool { isIdentStart(c) || (c >= 48 && c <= 57) }
        func isDigit(_ c: UInt16) -> Bool { c >= 48 && c <= 57 }
        var lastSignificant: UInt16 = 0
        var back = from - 1
        while back >= 0, s[back] == 32 || s[back] == 10 || s[back] == 9 { back -= 1 }
        if back >= 0 { lastSignificant = s[back] }
        // Where a string's prefix began (Python's f"…", r'…', b"…").
        var prefix: Int?
        while i < n {
            let c = s[i]
            // Comments.
            if let lc = lineU.first(where: { starts($0, at: i) }) {
                // "#" in a URL-ish or "#if": only when it starts a comment for real.
                if lc == [35], i > 0, isIdent(s[i - 1]) { i += 1; continue }
                var j = i + lc.count
                while j < n, s[j] != 10 { j += 1 }
                out.append((NSRange(location: i, length: j - i), .comment)); i = j; continue
            }
            if let (open, close) = blockU.first(where: { starts($0.0, at: i) }) {
                var j = i + open.count
                while j < n, !starts(close, at: j) { j += 1 }
                j = min(n, j + close.count)
                out.append((NSRange(location: i, length: j - i), .comment)); i = j; continue
            }
            // Markup: tags and their attributes.
            if l.markup {
                if c == 60 { // <
                    var j = i + 1
                    if j < n, s[j] == 47 || s[j] == 33 || s[j] == 63 { j += 1 } // / ! ?
                    let start = j
                    while j < n, isIdent(s[j]) || s[j] == 45 || s[j] == 58 { j += 1 }
                    if j > start { out.append((NSRange(location: start, length: j - start), .keyword)) }
                    i = max(j, i + 1); continue
                }
                if isIdentStart(c) {
                    var j = i
                    while j < n, isIdent(s[j]) || s[j] == 45 || s[j] == 58 { j += 1 }
                    if j < n, s[j] == 61 { out.append((NSRange(location: i, length: j - i), .attribute)) } // name=
                    i = j; continue
                }
            }
            // Strings (with their f/r/b prefixes).
            if let q = Character(Unicode.Scalar(c) ?? " ").asQuote(in: l.quotes) {
                let qc = UInt16(q.asciiValue ?? 34)
                let start = prefix ?? i
                prefix = nil
                let triple = l.triple && i + 2 < n && s[i + 1] == qc && s[i + 2] == qc
                var j = i + (triple ? 3 : 1)
                var closed = false
                while j < n {
                    if s[j] == 92 { j += 2; continue } // backslash
                    if triple {
                        if j + 2 < n, s[j] == qc, s[j + 1] == qc, s[j + 2] == qc { j += 3; closed = true; break }
                    } else {
                        if s[j] == qc { j += 1; closed = true; break }
                        if s[j] == 10, qc != 96 { break } // a newline ends all but `…`
                    }
                    j += 1
                }
                // A lone ' (Rust's lifetimes, an apostrophe) that doesn't close on its line isn't a string.
                if !closed, qc == 39, !triple { i += 1; continue }
                j = min(j, n)
                out.append((NSRange(location: start, length: j - start), .string)); i = j; lastSignificant = qc; continue
            }
            // Numbers.
            if isDigit(c), i == 0 || !isIdent(s[i - 1]) {
                var j = i + 1
                if c == 48, j < n, s[j] == 120 || s[j] == 98 || s[j] == 111 { j += 1 } // 0x 0b 0o
                while j < n, isIdent(s[j]) || (s[j] == 46 && j + 1 < n && isDigit(s[j + 1])) { j += 1 }
                out.append((NSRange(location: i, length: j - i), .number)); i = j; continue
            }
            // Attributes and decorators: @name, #name (Swift's #if, Rust's #[…]).
            if (c == 64 || (c == 35 && !l.line.contains("#"))), i + 1 < n, isIdentStart(s[i + 1]) || s[i + 1] == 91 {
                var j = i + 1
                if s[j] == 91 { while j < n, s[j] != 93, s[j] != 10 { j += 1 }; j = min(n, j + 1) }
                else { while j < n, isIdent(s[j]) || s[j] == 46 { j += 1 } }
                out.append((NSRange(location: i, length: j - i), .attribute)); i = j; continue
            }
            // Shell and PHP variables: $name, ${…}.
            if c == 36, i + 1 < n, isIdentStart(s[i + 1]) || s[i + 1] == 123 {
                var j = i + 1
                if s[j] == 123 { while j < n, s[j] != 125, s[j] != 10 { j += 1 }; j = min(n, j + 1) }
                else { while j < n, isIdent(s[j]) { j += 1 } }
                out.append((NSRange(location: i, length: j - i), .attribute)); i = j; continue
            }
            // Words: keywords, types, function names.
            if isIdentStart(c) {
                var j = i + 1
                while j < n, isIdent(s[j]) { j += 1 }
                let word = String(utf16CodeUnits: Array(s[i..<j]), count: j - i)
                // A string's prefix: the string takes it in.
                if j < n, j - i <= 2, word.allSatisfy({ "fFrRbBuU".contains($0) }),
                   let q = Unicode.Scalar(s[j]).map(Character.init), l.quotes.contains(q) {
                    prefix = i
                    i = j; continue
                }
                var k = j
                while k < n, s[k] == 32 { k += 1 }
                let next: UInt16 = k < n ? s[k] : 0
                if l.keywords.contains(sqlCase ? word.lowercased() : word), lastSignificant != 46 { // not after "."
                    out.append((NSRange(location: i, length: j - i), .keyword))
                } else if next == 40 { // name(
                    out.append((NSRange(location: i, length: j - i), .function))
                } else if l.caps, s[i] >= 65, s[i] <= 90, j - i > 1 {
                    out.append((NSRange(location: i, length: j - i), .type))
                }
                lastSignificant = s[j - 1]
                i = j; continue
            }
            if c != 32, c != 10, c != 9 { lastSignificant = c }
            i += 1
        }
        // JSON and YAML keys: a string or word right before ":".
        if keyed {
            out = out.map { range, kind in
                var k = NSMaxRange(range)
                while k < n, s[k] == 32 { k += 1 }
                return (range, kind == .string && k < n && s[k] == 58 ? .function : kind)
            }
            if lower == "yaml" || lower == "yml" {
                // A bare key at a line's start.
                var j = 0
                while j < n {
                    var a = j
                    while a < n, s[a] == 32 || s[a] == 45 { a += 1 }
                    var b = a
                    while b < n, isIdent(s[b]) || s[b] == 45 || s[b] == 46 { b += 1 }
                    if b > a, b < n, s[b] == 58 { out.append((NSRange(location: a, length: b - a), .function)) }
                    while j < n, s[j] != 10 { j += 1 }
                    j += 1
                }
            }
        }
        return out
    }
}

private extension Character {
    func asQuote(in quotes: [Character]) -> Character? { quotes.contains(self) ? self : nil }
}
