import Foundation

// Older designs use emoji as emotional cues. Resolve the face once per line.
struct PetSpeech {
    enum Tone {
        case natural, annoyed, skeptical, shy, playful, worried, sleepy, surprised, delighted

        func apply(to t: inout PetTargets) {
            switch self {
            case .natural: return
            case .annoyed, .skeptical, .worried:
                t.joy = 0; t.awe = 0; t.wink = 0; t.smirk = 0; t.grin = 0
                t.browShow = 1; t.brow = self == .worried ? -0.9 : 0.95
                t.smile = self == .skeptical ? -0.14 : -0.62
                t.mouth = 0; t.wide = 0; t.lid = min(t.lid, self == .skeptical ? 0.58 : 0.85)
                if self == .skeptical { t.lookY = 0.85 }
            case .shy:
                t.blush = 1; t.lookY = -0.65; t.smile = 0.32; t.joy = 0
            case .playful:
                t.tongue = 0.78; t.smile = 0.72
            case .sleepy:
                t.lid = min(t.lid, 0.38); t.joy = 0; t.smile = 0.13
            case .surprised:
                t.wide = 0.85; t.joy = 0; t.mouth = 0.4; t.grin = -0.35; t.smile = 0.08
            case .delighted:
                t.joy = max(t.joy, 0.7); t.smile = 0.94; t.blush = 0.88
            }
        }
    }

    let words: String
    let tone: Tone

    init(_ line: String) {
        let text = line.replacingOccurrences(of: #"\*+[^*]+\*+"#, with: "", options: .regularExpression)
        words = text.filter { character in
            !character.unicodeScalars.contains { scalar in
                scalar.properties.isEmojiPresentation || (scalar.value > 127 && scalar.properties.isEmoji)
            }
        }.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        let lower = words.lowercased()
        func has(_ symbols: String) -> Bool { text.contains(where: { symbols.contains($0) }) }
        if has("😤😠😡🤬") || lower.contains("rude!") { tone = .annoyed }
        else if has("🙄😒") { tone = .skeptical }
        else if has("🙈😳🫣") { tone = .shy }
        else if has("😛😝😜") { tone = .playful }
        else if has("🥺😢😭😞😔😨🥲😰😟") { tone = .worried }
        else if has("😴🥱💤") || lower.contains("sleepy") { tone = .sleepy }
        else if has("😮😲😯😱🤯") { tone = .surprised }
        else if has("🥰😍😆😂🤣💕😄🤩🥳") { tone = .delighted }
        else { tone = .natural }
    }
}
