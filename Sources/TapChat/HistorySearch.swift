import Foundation
import Observation

// Only the version is observed by the UI. Workers don't touch ChatStore's
// mutable index, pending writes, or the four most recently opened chats.
@Observable final class HistorySearch {
    private(set) var revision = 0
    @ObservationIgnored private var cache = Cache()

    func invalidate(_ id: UUID) {
        cache.remove(id)
        revision &+= 1
    }

    func clear() {
        // A worker already reading a file can only refill its detached cache.
        cache = Cache()
    }

    func snapshot(index: [ChatSummary], directory: URL, live: [UUID: Chat]) -> Scan {
        Scan(index: index, directory: directory, live: live, cache: cache, generation: cache.generation)
    }

    fileprivate final class Entry {
        let raw: String
        let folded: String
        init(_ raw: String) { self.raw = raw; folded = Scan.fold(raw) }
    }

    fileprivate final class Cache: @unchecked Sendable {
        private let entries = NSCache<NSUUID, Entry>()
        private let lock = NSLock()
        // Only advanced on the main thread. Workers check under the lock
        // before storing so an old snapshot can't resurrect an edited row.
        private(set) var generation = 0
        init() {
            entries.totalCostLimit = 20 << 20
            entries.countLimit = 12000
        }
        func remove(_ id: UUID) {
            lock.lock(); defer { lock.unlock() }
            generation &+= 1
            entries.removeObject(forKey: id as NSUUID)
        }
        func read(_ id: UUID) -> Entry? { entries.object(forKey: id as NSUUID) }
        func insert(_ entry: Entry, id: UUID, generation: Int) {
            let cost = entry.raw.utf8.count + entry.folded.utf8.count + 160
            guard cost <= 2 << 20 else { return }
            lock.lock(); defer { lock.unlock() }
            if generation == self.generation {
                entries.setObject(entry, forKey: id as NSUUID, cost: cost)
            }
        }
    }

    struct Scan {
        let index: [ChatSummary]
        let directory: URL
        let live: [UUID: Chat]
        fileprivate let cache: Cache
        fileprivate let generation: Int

        // Skip revisions, attachments, highlights and other nested fields.
        private struct Body: Decodable {
            struct Line: Decodable { let text: String }
            let id: UUID
            let messages: [Line]
        }

        fileprivate static func fold(_ s: String) -> String {
            s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        }

        private func entry(_ id: UUID) -> Entry? {
            if let cached = cache.read(id) { return cached }
            let raw: String
            if let chat = live[id] {
                raw = chat.messages.map(\.text).joined(separator: "\n")
            } else {
                let url = directory.appendingPathComponent(id.uuidString).appendingPathComponent("chat.json")
                guard let data = try? Data(contentsOf: url),
                      let chat = try? JSONDecoder().decode(Body.self, from: data), chat.id == id else { return nil }
                raw = chat.messages.map(\.text).joined(separator: "\n")
            }
            let entry = Entry(raw)
            cache.insert(entry, id: id, generation: generation)
            return entry
        }

        func results(_ query: String) throws -> [ChatStore.Hit] {
            try Task.checkCancellation()
            var terms: [String] = []
            for (i, part) in query.components(separatedBy: "\"").enumerated() {
                if i % 2 == 1 { terms.append(Self.fold(part)) }
                else { terms += part.split(whereSeparator: \.isWhitespace).map { Self.fold(String($0)) } }
            }
            terms.removeAll(where: \.isEmpty)
            guard !terms.isEmpty else { return index.map { ChatStore.Hit(summary: $0) } }
            var titles = [ChatStore.Hit](), bodies = [ChatStore.Hit]()
            for item in index {
                try Task.checkCancellation()
                autoreleasepool {
                    let title = Self.fold(item.title)
                    let entry = entry(item.id)
                    let body = entry?.folded ?? ""
                    let missing = terms.filter { !title.contains($0) }
                    guard missing.allSatisfy({ body.contains($0) }) else { return }
                    let passage = missing.first ?? terms.first { body.contains($0) }
                    let snippet = passage.flatMap { ChatStore.snippet(entry?.raw ?? "", term: $0) }
                    let hit = ChatStore.Hit(summary: item, snippet: snippet, terms: terms)
                    if missing.isEmpty { titles.append(hit) } else { bodies.append(hit) }
                }
            }
            try Task.checkCancellation()
            return titles + bodies
        }

        func backgroundResults(_ query: String) async throws -> [ChatStore.Hit] {
            let worker = Task.detached(priority: .userInitiated) { try results(query) }
            return try await withTaskCancellationHandler {
                try await worker.value
            } onCancel: { worker.cancel() }
        }
    }
}

// The index is already newest first. A family's first occurrence gives
// its position, so moving keyboard focus doesn't require a date sort.
struct HistoryItem: Identifiable {
    let hit: ChatStore.Hit
    let depth: Int
    let children: Int
    let isLast: Bool
    var id: UUID { hit.id }

    static func group(_ summaries: [ChatSummary], collapsed: Set<UUID>) -> [HistoryItem] {
        func root(_ summary: ChatSummary, count: Int = 0) -> HistoryItem {
            HistoryItem(hit: .init(summary: summary), depth: 0, children: count, isLast: false)
        }
        guard summaries.contains(where: { $0.parentId != nil }) else {
            return summaries.map { root($0) }
        }
        let roots = Dictionary(uniqueKeysWithValues: summaries.filter { $0.parentId == nil }.map { ($0.id, $0) })
        var ordered = [ChatSummary]()
        var seen = Set<UUID>()
        var kids = [UUID: [ChatSummary]]()
        for item in summaries {
            // Only real roots can own children. Corrupt cycles and orphans
            // remain accessible as individual rows rather than disappearing.
            let family = item.parentId.flatMap { roots[$0] } ?? item
            if seen.insert(family.id).inserted { ordered.append(family) }
            if family.id != item.id { kids[family.id, default: []].append(item) }
        }
        var out = [HistoryItem]()
        for family in ordered {
            let children = kids[family.id] ?? []
            out.append(root(family, count: children.count))
            guard !children.isEmpty, !collapsed.contains(family.id) else { continue }
            let sorted = children.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
            for (i, child) in sorted.enumerated() {
                out.append(.init(hit: .init(summary: child), depth: 1, children: 0, isLast: i == sorted.count - 1))
            }
        }
        return out
    }
}
