import Foundation
import Observation

// What TapChat has learned about how you like answers ("writes open
// intervals as ]a,b["): a few short lines, added to every chat's
// instructions. Learned in the background from finished chats (never
// temporary ones), only while the window is closed; nothing to approve.
// Kept on this Mac, in memory.json; Settings lists it.
@Observable
final class MemoryStore {
    static let shared = MemoryStore()

    private(set) var items: [String] = []
    // Bumped on every change: a note-taking run that started before a
    // change (say, you deleted a line meanwhile) is dropped, not merged.
    @ObservationIgnored private(set) var version = 0
    // Per chat, how many of its messages have been read already.
    @ObservationIgnored private var seen: [UUID: Int] = [:]
    @ObservationIgnored var onChange: (() -> Void)?

    private let url = Paths.support.appendingPathComponent("memory.json")
    private struct Saved: Codable { var items: [String]; var seen: [UUID: Int] }

    // Only a safeguard against a runaway reply, not a limit in practice.
    static let maxItems = 50

    private init() {
        if let data = try? Data(contentsOf: url), let saved = try? JSONDecoder().decode(Saved.self, from: data) {
            items = saved.items
            seen = saved.seen
        }
    }

    var enabled: Bool { Settings.memory }

    // The part added to the instructions; empty when off or when nothing's learned.
    var promptSection: String {
        guard enabled, !items.isEmpty else { return "" }
        return "\n\nWhat you know about this user from earlier chats (follow it without mentioning it):\n"
            + items.map { "- " + $0 }.joined(separator: "\n")
    }

    var canLearn: Bool { enabled && Settings.autoMemory }

    func invalidateLearning() {
        version += 1
        onChange?()
    }

    static func cleaned(_ raw: String) -> String? {
        let note = raw.split(whereSeparator: { $0.isNewline }).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return !note.isEmpty && note.count <= 300 ? note : nil
    }

    func saveNote(_ raw: String, replacing original: String?) -> Bool {
        guard let note = Self.cleaned(raw), !items.contains(note) else { return false }
        if let original {
            guard let index = items.firstIndex(of: original) else { return false }
            items[index] = note
        } else {
            guard items.count < Self.maxItems else { return false }
            items.append(note)
        }
        changed()
        return true
    }

    func remove(_ item: String) {
        items.removeAll { $0 == item }
        changed()
    }

    func clear() {
        items = []
        changed()
    }

    func seenCount(_ chat: UUID) -> Int { seen[chat] ?? 0 }

    func markSeen(_ chat: UUID, count: Int) {
        seen[chat] = count
        write()
    }

    // A learning run's result, if nothing changed since it started.
    func apply(_ new: [String], from startVersion: Int) {
        guard canLearn, startVersion == version, new != items else { return }
        var unique = Set<String>()
        items = Array(new.filter { unique.insert($0).inserted }.prefix(Self.maxItems))
        changed()
    }

    private func changed() {
        version += 1
        write()
        onChange?()
    }

    private func write() {
        guard let data = try? JSONEncoder().encode(Saved(items: items, seen: seen)) else { return }
        try? data.write(to: url, options: .atomic)
    }

    // The request for the small model: the current memory, the new part of
    // a chat, and what's worth keeping.
    static func prompt(current: [String], transcript: String) -> String {
        """
        You keep a very small memory of standing conventions for answering this user. It's added to every future chat, so it must stay tiny: most conversations add nothing.

        Add a fact only when one of these is true:
        - the user explicitly states a standing preference ("I always write open intervals as ]a,b[", "use SI units", "never use bullet points")
        - the user writes in a notation or convention that differs from the usual one (for example ]a,b[ for open intervals, a decimal comma). This is the main thing to look for: one use in the user's own messages is enough.

        Never add:
        - what they're studying, working on or preparing for, or the topics of the conversation
        - guesses from one conversation's tone, length or style ("prefers short answers" unless they said so)
        - the language they write in (answers already follow it)
        - anything sensitive (health, money, passwords, addresses, other people)

        Write each fact as one short line, like "Writes open intervals as ]a,b[".

        Current memory:
        \(current.isEmpty ? "(empty)" : current.map { "- " + $0 }.joined(separator: "\n"))

        Conversation:
        \(transcript)

        If nothing qualifies, which is the usual case, reply with exactly: NO_CHANGE
        Otherwise reply with the complete updated memory and nothing else: one fact per line, each starting with "- ". Keep existing facts unless the user contradicts them; merge duplicates.
        """
    }

    // The reply as a list; nil for no change (or a reply that isn't one).
    static func parse(_ reply: String) -> [String]? {
        let text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.contains("NO_CHANGE") else { return nil }
        let lines = text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.hasPrefix("- ") || $0.hasPrefix("* ") }
            .map { String($0.dropFirst(2)).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && $0.count <= 300 }
        return lines.isEmpty ? nil : lines
    }

    // Only pending turns. User messages in full, answers shortened. At most ~12,000
    // characters, the latest kept.
    static func transcript(_ messages: [Message], from start: Int) -> String? {
        let from = max(0, min(start, messages.count))
        var parts = [String]()
        var length = 0
        var hasUser = false
        for m in messages[from...].reversed() where m.error == nil && !m.text.isEmpty {
            let user = m.role == .user
            hasUser = hasUser || user
            let part = (user ? "User: " : "Assistant: ") + String(m.text.prefix(user ? 3000 : 800))
            length += part.count + (parts.isEmpty ? 0 : 2)
            parts.append(part)
            if length > 12_000 { break }
        }
        guard hasUser else { return nil }
        let text = parts.reversed().joined(separator: "\n\n")
        return length > 12_000 ? "…" + String(text.suffix(12_000)) : text
    }
}
