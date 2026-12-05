import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum CodeTheme: String, CaseIterable, Identifiable {
    case editor, xcode, custom

    var id: String { rawValue }
    var title: String {
        switch self {
        case .editor: "Light+ / Dark+"
        case .xcode: "Xcode"
        case .custom: "Imported"
        }
    }

    static var current: CodeTheme {
        UserDefaults.standard.string(forKey: "codeTheme").flatMap(Self.init) ?? .editor
    }

    var palette: [CodeToken: NSColor] {
        switch self {
        case .editor: [:]
        case .xcode: Self.xcodePalette
        case .custom: ImportedCodeTheme.saved?.palette ?? [:]
        }
    }

    private static let xcodePalette: [CodeToken: NSColor] = [
        .keyword: dynamicColor(0x9B2393, 0xFC5FA3),
        .string: dynamicColor(0xC41A16, 0xFC6A5D),
        .number: dynamicColor(0x1C00CF, 0xD0BF69),
        .comment: dynamicColor(0x526575, 0x9AA9B5),
        .type: dynamicColor(0x0B4F79, 0x5DD8FF),
        .function: dynamicColor(0x326D74, 0x67B7A4),
        .attribute: dynamicColor(0x815F03, 0xBF8555),
    ]
}

// A small color-only JSON format. Either mode can omit tokens to use the
// matching default, and an invalid import leaves the previous theme selected.
struct ImportedCodeTheme: Codable {
    static let storageKey = "importedCodeTheme"
    static let maxBytes = 16_384

    let name: String
    let light: [String: String]
    let dark: [String: String]

    static var saved: Self? {
        UserDefaults.standard.data(forKey: storageKey).flatMap { try? parse($0) }
    }

    static func parse(_ data: Data) throws -> Self {
        guard data.count <= maxBytes else { throw ImportError.tooLarge }
        guard let theme = try? JSONDecoder().decode(Self.self, from: data),
              !theme.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              theme.name.count <= 60,
              !theme.light.isEmpty || !theme.dark.isEmpty else { throw ImportError.invalid }
        for colors in [theme.light, theme.dark] {
            guard colors.allSatisfy({ CodeToken(rawValue: $0.key) != nil && rgb($0.value) != nil })
            else { throw ImportError.invalid }
        }
        return theme
    }

    var palette: [CodeToken: NSColor] {
        var result: [CodeToken: NSColor] = [:]
        for token in CodeToken.allCases {
            let lightColor = light[token.rawValue].flatMap(Self.rgb)
            let darkColor = dark[token.rawValue].flatMap(Self.rgb)
            guard lightColor != nil || darkColor != nil else { continue }
            result[token] = NSColor(name: nil) { appearance in
                let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                guard let rgb = dark ? darkColor : lightColor else { return token.color }
                return NSColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                               blue: CGFloat(rgb & 255) / 255, alpha: 1)
            }
        }
        return result
    }

    private static func rgb(_ hex: String) -> UInt32? {
        guard hex.utf8.count == 7, hex.first == "#",
              hex.dropFirst().allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return nil }
        return UInt32(hex.dropFirst(), radix: 16)
    }

    enum ImportError: LocalizedError {
        case invalid, tooLarge
        var errorDescription: String? {
            switch self {
            case .invalid: "Choose a JSON theme with a name and light and dark color dictionaries. Colors must look like #569CD6."
            case .tooLarge: "Choose a theme file smaller than 16 KB."
            }
        }
    }
}

struct CodeThemeSettings: View {
    @Bindable private var style = ChatStyle.shared
    @State private var importing = false
    @State private var problem: String?

    var body: some View {
        Picker("Code theme", selection: $style.codeTheme) {
            Text(CodeTheme.editor.title).tag(CodeTheme.editor)
            Text(CodeTheme.xcode.title).tag(CodeTheme.xcode)
            if let theme = ImportedCodeTheme.saved {
                Text(theme.name).tag(CodeTheme.custom)
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
            do {
                let url = try result.get()
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let handle = try FileHandle(forReadingFrom: url)
                defer { try? handle.close() }
                try style.importCodeTheme(handle.read(upToCount: ImportedCodeTheme.maxBytes + 1) ?? Data())
                problem = nil
            } catch {
                problem = error.localizedDescription
            }
        }
        HStack {
            Button("Import Code Theme…") { importing = true }
            Button("Copy Template") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(Self.template, forType: .string)
            }
            .help("Copy an example JSON theme to edit and import.")
        }
        if let problem {
            Text(problem).font(.caption).foregroundStyle(.orange)
        }
    }

    private static let template = """
        {
          "name": "My Code Theme",
          "light": {
            "keyword": "#0000FF", "string": "#A31515", "number": "#098658",
            "comment": "#008000", "type": "#267F99", "function": "#795E26", "attribute": "#795E26"
          },
          "dark": {
            "keyword": "#569CD6", "string": "#CE9178", "number": "#B5CEA8",
            "comment": "#83A46B", "type": "#4EC9B0", "function": "#DCDCAA", "attribute": "#D7BA7D"
          }
        }
        """
}
