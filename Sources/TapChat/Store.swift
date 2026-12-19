import Foundation
import Observation

enum Paths {
    #if DEBUG
    // The snapshot harness must never initialize the live chat store or
    // clean up a running app's temporary attachments.
    static let fixtureRoot: URL? = ProcessInfo.processInfo.environment["TAPCHAT_REVIEW"] == nil ? nil :
        dir(FileManager.default.temporaryDirectory.appendingPathComponent("TapChat-review-\(UUID().uuidString)"))
    #else
    static let fixtureRoot: URL? = nil
    #endif
    static let support: URL = {
        if let fixtureRoot { return fixtureRoot }
        let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("TapChat", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()
    static let chats = dir(support.appendingPathComponent("chats"))
    // The CLIs run here, away from real projects.
    static let work = dir(support.appendingPathComponent("work"))
    // File editing: each chat's own folder to work in (its sandbox), made
    // when first needed, so one chat never finds or overwrites another's files.
    static func workspace(for id: UUID) -> URL {
        dir(work.appendingPathComponent(id.uuidString, isDirectory: true))
    }

    // At launch: chat folders left empty are removed (off the main thread).
    static func tidyWorkspaces() {
        DispatchQueue.global(qos: .utility).async {
            let fm = FileManager.default
            for name in (try? fm.contentsOfDirectory(atPath: work.path)) ?? [] where UUID(uuidString: name) != nil {
                let url = work.appendingPathComponent(name)
                _ = rmdir(url.path)  // Atomic, and never removes files created during launch.
            }
        }
    }

    // Temporary chats' attachments; emptied at launch.
    static let temporary = dir((fixtureRoot ?? FileManager.default.temporaryDirectory).appendingPathComponent("TapChat"))

    private static func dir(_ url: URL) -> URL {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    // Each chat's folder: chat.json and its attachments.
    static func folder(for chat: Chat) -> URL {
        let base = chat.isTemporary ? temporary : chats
        return dir(base.appendingPathComponent(chat.id.uuidString))
    }
}

// A fallback setting: whatever was used last on that provider.
let lastUsedModel = "last-used"

enum AppAppearance: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
}

enum Settings {
    private static let d = UserDefaults.standard

    static var model: String {
        get { d.string(forKey: "model") ?? "sonnet" }
        set { d.set(newValue, forKey: "model") }
    }
    // One reasoning level for every chat: Medium until changed.
    static var effort: String {
        get { d.string(forKey: "effort") ?? "medium" }
        set { d.set(newValue, forKey: "effort") }
    }
    // Side chats' own model and reasoning level, last used there (nil: the main chat's).
    static var sideModel: String? {
        get { d.string(forKey: "sideModel") }
        set { d.set(newValue, forKey: "sideModel") }
    }
    static var sideEffort: String? {
        get { d.string(forKey: "sideEffort") }
        set { d.set(newValue, forKey: "sideEffort") }
    }
    static var webSearch: Bool {
        get { d.bool(forKey: "webSearch") }
        set { d.set(newValue, forKey: "webSearch") }
    }
    // Used when the other provider is out of its limit.
    // The model to switch to on `p` when the other provider is out:
    // the one last used there, unless one is chosen in Settings.
    static func fallback(_ p: Provider) -> String {
        let chosen = p == .claude ? fallbackClaude : fallbackCodex
        guard chosen == lastUsedModel else { return chosen }
        return d.string(forKey: "lastModel.\(p.rawValue)") ?? (p == .claude ? "sonnet" : "codex:default")
    }
    static func noteUsed(_ model: String) {
        d.set(model, forKey: "lastModel.\(providerOf(model).rawValue)")
    }
    static var hapticStrength: HapticStrength {
        get { HapticStrength(rawValue: d.object(forKey: "hapticStrength") as? Int ?? 1) ?? .medium }
        set { d.set(newValue.rawValue, forKey: "hapticStrength") }
    }
    static var showSpeed: Bool {
        get { d.bool(forKey: "showSpeed") }
        set { d.set(newValue, forKey: "showSpeed") }
    }
    static var fast: Bool {
        get { d.bool(forKey: "fast") }
        set { d.set(newValue, forKey: "fast") }
    }
    static var toolsUpdatedAt: Date {
        get { d.object(forKey: "toolsUpdatedAt") as? Date ?? .distantPast }
        set { d.set(newValue, forKey: "toolsUpdatedAt") }
    }
    static var toolsUpdatedFor: String {
        get { d.string(forKey: "toolsUpdatedFor") ?? "" }
        set { d.set(newValue, forKey: "toolsUpdatedFor") }
    }
    static var showExtraEfforts: Bool {
        get { d.bool(forKey: "showExtraEfforts") }
        set { d.set(newValue, forKey: "showExtraEfforts") }
    }
    static var onboarded: Bool {
        get { d.bool(forKey: "onboarded") }
        set { d.set(newValue, forKey: "onboarded") }
    }
    static var fallbackClaude: String {
        get { d.string(forKey: "fallbackClaude") ?? lastUsedModel }
        set { d.set(newValue, forKey: "fallbackClaude") }
    }
    static var fallbackCodex: String {
        get { d.string(forKey: "fallbackCodex") ?? lastUsedModel }
        set { d.set(newValue, forKey: "fallbackCodex") }
    }
    static var autoFallback: Bool {
        get { d.object(forKey: "autoFallback") as? Bool ?? true }
        set { d.set(newValue, forKey: "autoFallback") }
    }
    // Minutes after which ⌥Space opens a new chat instead of the last one; 0 = never.
    static var newChatAfter: Int {
        get { d.object(forKey: "newChatAfter") as? Int ?? 0 }
        set { d.set(newValue, forKey: "newChatAfter") }
    }
    // The open new chat's id until it's sent (see ChatModel.blankChat).
    static var newChatId: UUID {
        get {
            if let id = d.string(forKey: "newChatId").flatMap(UUID.init) { return id }
            let id = UUID()
            d.set(id.uuidString, forKey: "newChatId")
            return id
        }
        set { d.set(newValue.uuidString, forKey: "newChatId") }
    }
    // Updates (Settings → Updates): on, weekly, until changed.
    static var automaticUpdates: Bool {
        get { d.object(forKey: "automaticUpdates") as? Bool ?? true }
        set { d.set(newValue, forKey: "automaticUpdates") }
    }
    static var appearance: AppAppearance {
        get { d.string(forKey: "appearance").flatMap(AppAppearance.init) ?? .system }
        set { d.set(newValue.rawValue, forKey: "appearance") }
    }
    static var updateFrequency: UpdateFrequency {
        get { d.string(forKey: "updateFrequency").flatMap(UpdateFrequency.init) ?? .weekly }
        set { d.set(newValue.rawValue, forKey: "updateFrequency") }
    }
    // Memory (MemoryStore): off unless turned on in Settings.
    static var memory: Bool {
        get { d.object(forKey: "memory") as? Bool ?? false }
        set { d.set(newValue, forKey: "memory") }
    }
    static var autoMemory: Bool {
        get { d.object(forKey: "autoMemory") as? Bool ?? memory }
        set { d.set(newValue, forKey: "autoMemory") }
    }
    // Persistent editing is separate from the current chat's temporary grant.
    static var fileEditing: Bool {
        get { d.object(forKey: "fileEditing") as? Bool ?? false }
        set { d.set(newValue, forKey: "fileEditing") }
    }
    // The time, time zone and Mac region sent with each question (see `localContext`).
    static var shareContext: Bool {
        get { d.object(forKey: "shareContext") as? Bool ?? true }
        set { d.set(newValue, forKey: "shareContext") }
    }
    // The dots down the right of a long chat, one per question.
    static var questionRail: Bool {
        get { d.object(forKey: "questionRail") as? Bool ?? true }
        set { d.set(newValue, forKey: "questionRail") }
    }
    // Their hover shows a short summary of a long question (a small model writes it).
    static var questionSummaries: Bool {
        get { d.object(forKey: "questionSummaries") as? Bool ?? true }
        set { d.set(newValue, forKey: "questionSummaries") }
    }
    // The pet in the corner of the screen (Settings, at the bottom): off unless turned on.
    static var pet: Bool {
        get { d.bool(forKey: "pet") }
        set { d.set(newValue, forKey: "pet") }
    }
    // New side chats see the main chat (as background, not shown): on unless turned off.
    static var sideKnowsMain: Bool {
        get { d.object(forKey: "sideKnowsMain") as? Bool ?? true }
        set { d.set(newValue, forKey: "sideKnowsMain") }
    }
    static var haptics: Bool {
        get { d.object(forKey: "haptics") as? Bool ?? true }
        set { d.set(newValue, forKey: "haptics") }
    }
    static var showMenuBarIcon: Bool {
        get { d.object(forKey: "showMenuBarIcon") as? Bool ?? true }
        set { d.set(newValue, forKey: "showMenuBarIcon") }
    }
    static var showInDock: Bool {
        get { d.bool(forKey: "showInDock") }
        set { d.set(newValue, forKey: "showInDock") }
    }
    // Set once Open at Login has been turned on for the first time, so turning it off sticks.
    static var loginItemConfigured: Bool {
        get { d.bool(forKey: "loginItemConfigured") }
        set { d.set(newValue, forKey: "loginItemConfigured") }
    }
    static var claudePath: String {
        get { d.string(forKey: "claudePath") ?? "" }
        set { d.set(newValue, forKey: "claudePath") }
    }
    static var codexPath: String {
        get { d.string(forKey: "codexPath") ?? "" }
        set { d.set(newValue, forKey: "codexPath") }
    }
    // TapChat installed Codex itself (into ~/.local/bin): that copy is used,
    // ahead of an older one from Homebrew, npm or the Codex app.
    static var ownCodex: Bool {
        get { d.bool(forKey: "ownCodex") }
        set { d.set(newValue, forKey: "ownCodex") }
    }
    static var lastChatId: UUID? {
        get { d.string(forKey: "lastChatId").flatMap(UUID.init) }
        set { d.set(newValue?.uuidString, forKey: "lastChatId") }
    }
    // One width for the bar, History and the chat, so nothing jumps sideways.
    static let widthRange: ClosedRange<Double> = 340...900
    // nil until resized: then the default (PanelController.glassWidth).
    static var storedWidth: Double? {
        get { d.object(forKey: "width2") as? Double }
        set { d.set(newValue, forKey: "width2") }
    }
    static var historyHeight: Double {
        get { max(d.object(forKey: "historyHeight") as? Double ?? 330, 200) }
        set { d.set(newValue, forKey: "historyHeight") }
    }
    // nil until resized: then the default (PanelController.placeWindow).
    static var expandedHeight: Double? {
        get { d.object(forKey: "expandedHeight") as? Double }
        set { d.set(newValue, forKey: "expandedHeight") }
    }
    // Bottom-centre of the window; it grows upwards (and sideways) from here.
    static var anchor: CGPoint? {
        get {
            guard let a = d.array(forKey: "anchorCenter") as? [Double], a.count == 2 else { return nil }
            return CGPoint(x: a[0], y: a[1])
        }
        set { d.set(newValue.map { [$0.x, $0.y] }, forKey: "anchorCenter") }
    }
    static func usage(_ p: Provider) -> Usage? {
        d.data(forKey: "usage.\(p.rawValue)").flatMap { try? JSONDecoder().decode(Usage.self, from: $0) }
    }
    static func setUsage(_ u: Usage) {
        d.set(try? JSONEncoder().encode(u), forKey: "usage.\(u.provider.rawValue)")
    }
}

// Saved chats: one folder each, plus an index for the history list.
final class ChatStore {
    static let shared = ChatStore(root: Paths.support, temporaryURL: Paths.temporary)
    let chatsURL: URL
    private let indexURL: URL
    private(set) var index: [ChatSummary] = []

    // Tests pass a private root. Only the live store cleans up temporary
    // attachments, and only folders with a chat identifier.
    init(root: URL, temporaryURL: URL? = nil) {
        chatsURL = root.appendingPathComponent("chats", isDirectory: true)
        indexURL = root.appendingPathComponent("index.json")
        try? FileManager.default.createDirectory(at: chatsURL, withIntermediateDirectories: true)
        rebuildIndex()
        if let temporaryURL {
            let fm = FileManager.default
            for name in (try? fm.contentsOfDirectory(atPath: temporaryURL.path)) ?? [] where UUID(uuidString: name) != nil {
                try? fm.removeItem(at: temporaryURL.appendingPathComponent(name))
            }
        }
    }

    // chat.json is authoritative. A crash can leave the index missing,
    // duplicated or older than a successful rename. Decode only unlisted
    // or newer files, preserving unreadable entries for later recovery.
    private func rebuildIndex() {
        let fm = FileManager.default
        let data = try? Data(contentsOf: indexURL)
        let stored = data.flatMap { try? JSONDecoder().decode([ChatSummary].self, from: $0) }
        let indexDate = (try? indexURL.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
        let listed = Dictionary((stored ?? []).map { ($0.id, $0) }, uniquingKeysWith: {
            $0.updatedAt >= $1.updatedAt ? $0 : $1
        })
        guard let names = try? fm.contentsOfDirectory(atPath: chatsURL.path) else {
            index = listed.values.sorted { $0.updatedAt > $1.updatedAt }
            return
        }
        var rebuilt = [UUID: ChatSummary]()
        for name in names {
            guard let id = UUID(uuidString: name), rebuilt[id] == nil else { continue }
            // One metadata lookup per chat. Foundation URL resource queries
            // create many temporary objects before the app can show its menu.
            let folder = chatsURL.path + "/" + name
            let path = folder + "/chat.json"
            var info = stat()
            guard lstat(path, &info) == 0 else {
                if errno == ENOENT {
                    // Only remove empty folders. Attachments can belong to a draft.
                    _ = rmdir(folder)
                } else {
                    rebuilt[id] = listed[id]
                }
                continue
            }
            rebuilt[id] = listed[id]
            guard info.st_mode & S_IFMT == S_IFREG else { continue }
            let modified = Date(timeIntervalSince1970: Double(info.st_mtimespec.tv_sec)
                                + Double(info.st_mtimespec.tv_nsec) / 1_000_000_000)
            guard listed[id] == nil || modified > indexDate,
                  let bytes = try? Data(contentsOf: URL(fileURLWithPath: path)),
                  let chat = try? JSONDecoder().decode(Chat.self, from: bytes),
                  chat.id == id, !chat.messages.isEmpty else { continue }
            rebuilt[id] = ChatSummary(id: id, title: chat.title, updatedAt: chat.updatedAt, parentId: chat.parentId)
        }
        // Keep the order of equal timestamps stable across restarts.
        let orderedIDs = (stored ?? []).map(\.id) + Array(rebuilt.keys)
        index = orderedIDs.compactMap { rebuilt.removeValue(forKey: $0) }.sorted { $0.updatedAt > $1.updatedAt }
        if index != stored, data != nil || !index.isEmpty { writeIndex() }
    }

    // Its file is there (whether or not it can be read).
    func exists(_ id: UUID) -> Bool {
        FileManager.default.fileExists(atPath: chatsURL.appendingPathComponent(id.uuidString).appendingPathComponent("chat.json").path)
    }

    // The last few chats opened or saved, decoded: going back to one skips
    // reading and decoding its file.
    private var recent: [(id: UUID, chat: Chat)] = []

    private func remember(_ chat: Chat) {
        recent.removeAll { $0.id == chat.id }
        recent.insert((chat.id, chat), at: 0)
        if recent.count > 4 { recent.removeLast() }
    }

    // `keep: false` for one-off reads (search), which shouldn't push out the
    // chats actually being opened.
    func load(_ id: UUID, keep: Bool = true) -> Chat? {
        if let hit = recent.first(where: { $0.id == id }) { return hit.chat }
        if let pending = pendingWrites[id] { return pending.chat }
        let url = chatsURL.appendingPathComponent(id.uuidString).appendingPathComponent("chat.json")
        guard let data = try? Data(contentsOf: url), let chat = try? JSONDecoder().decode(Chat.self, from: data), chat.id == id else { return nil }
        if keep { remember(chat) }
        return chat
    }

    // Keep the latest snapshot available even when several fast saves evict
    // a chat from the four-entry cache before the writer reaches it.
    private var pendingWrites: [UUID: (token: UUID, chat: Chat)] = [:]

    func save(_ chat: Chat) {
        guard !chat.isTemporary, !chat.messages.isEmpty else { return }
        let id = chat.id, token = UUID()
        pendingWrites[id] = (token, chat)
        writer.async { self.persist(chat, token: token) }
        remember(chat)
        historySearch.invalidate(chat.id)
        index.removeAll { $0.id == chat.id }
        let updated = ChatSummary(id: chat.id, title: chat.title, updatedAt: chat.updatedAt, parentId: chat.parentId)
        let position = index.firstIndex { $0.updatedAt <= updated.updatedAt } ?? index.endIndex
        index.insert(updated, at: position)
        writeIndex()
    }

    // History search: every term (or "quoted phrase") must appear in the
    // title or the messages, ignoring case and accents. Title hits first.
    struct Hit: Identifiable, Hashable {
        var summary: ChatSummary
        var snippet: String?
        var terms: [String] = []
        var id: UUID { summary.id }
    }
    let historySearch = HistorySearch()

    func releaseSearchCache() {
        historySearch.clear()
        // The visible chat is owned by ChatModel. Pending saves have their
        // own snapshots, so closed, recently visited chats can be evicted.
        recent.removeAll()
    }

    func searchSnapshot() -> HistorySearch.Scan {
        var live = pendingWrites.mapValues(\.chat)
        for item in recent where live[item.id] == nil { live[item.id] = item.chat }
        return historySearch.snapshot(index: index, directory: chatsURL, live: live)
    }

    // Debug hooks and tests only. HistoryList uses a cancellable scan.
    func search(_ query: String) -> [Hit] {
        (try? searchSnapshot().results(query)) ?? []
    }

    static func snippet(_ raw: String, term: String) -> String? {
        // Folding can expand one character into several (ß → ss), so the
        // folded offset isn't necessarily an index into the source.
        guard let range = raw.range(of: term, options: [.caseInsensitive, .diacriticInsensitive]) else { return nil }
        let start = raw.index(range.lowerBound, offsetBy: -30, limitedBy: raw.startIndex) ?? raw.startIndex
        let end = raw.index(range.upperBound, offsetBy: 50, limitedBy: raw.endIndex) ?? raw.endIndex
        let s = raw[start..<end].replacingOccurrences(of: "\n", with: " ")
        return (start > raw.startIndex ? "…" : "") + s + (end < raw.endIndex ? "…" : "")
    }

    @discardableResult
    func delete(_ id: UUID) -> Bool {
        // Never let a queued write or a later retry restore a deleted chat.
        let folder = chatsURL.appendingPathComponent(id.uuidString)
        do {
            try writer.sync {
                do { try FileManager.default.removeItem(at: folder) }
                catch let error as CocoaError where error.code == .fileNoSuchFile { }
                failedWrites[id] = nil
            }
        } catch {
            // Keep the row and draft when deletion fails.
            return false
        }
        forget(id)
        return true
    }

    // Pruning a missing transcript must never delete its attachments.
    func forget(_ id: UUID) {
        historySearch.invalidate(id)
        pendingWrites[id] = nil
        recent.removeAll { $0.id == id }
        index.removeAll { $0.id == id }
        writeIndex()
    }

    private let writer = DispatchQueue(label: "TapChat.store", qos: .utility)
    // Accessed on writer only. Retain just the newest failed snapshot per
    // chat. New writes supersede old failures, including pending retries.
    private var failedWrites: [UUID: (token: UUID, chat: Chat)] = [:]
    private var deferredIndex: [ChatSummary]?

    private func persist(_ chat: Chat, token: UUID) {
        let id = chat.id
        let folder = chatsURL.appendingPathComponent(id.uuidString)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try JSONEncoder().encode(chat).write(to: folder.appendingPathComponent("chat.json"), options: .atomic)
            failedWrites[id] = nil
            DispatchQueue.main.async { [weak self] in
                if self?.pendingWrites[id]?.token == token { self?.pendingWrites[id] = nil }
            }
        } catch {
            failedWrites[id] = (token, chat)
            failed(error)
        }
    }

    private func writeIndex() {
        let snapshot = index
        writer.async {
            self.deferredIndex = snapshot
            self.commitIndex()
        }
    }

    private func commitIndex() {
        // Never publish metadata newer than the transcripts on disk.
        guard failedWrites.isEmpty, let snapshot = deferredIndex else { return }
        do {
            try JSONEncoder().encode(snapshot).write(to: indexURL, options: .atomic)
            deferredIndex = nil
        } catch { failed(error) }
    }

    private func retryFailures() {
        for pending in failedWrites.values { persist(pending.chat, token: pending.token) }
        commitIndex()
    }

    func retryFailedWrites() {
        writer.async { self.retryFailures() }
    }

    // A save that failed (the disk full, say): said once a minute at most,
    // instead of chats quietly not being kept.
    var onSaveFailure: ((String) -> Void)?
    private var lastFailure: Date = .distantPast
    private func failed(_ error: Error) {
        DispatchQueue.main.async { [self] in
            guard onSaveFailure != nil else { return }
            log("save failed: \(error)")
            guard Date().timeIntervalSince(lastFailure) > 60 else { return }
            lastFailure = Date()
            onSaveFailure?(error.localizedDescription)
        }
    }

    // Waits for writes still in progress (before quitting).
    @discardableResult
    func flush() -> Bool {
        writer.sync {
            retryFailures()
            return failedWrites.isEmpty && deferredIndex == nil
        }
    }
}

// Shared by main and side chats. Never infer account access from a cached model.
@Observable final class ProviderAccess {
    static let shared = ProviderAccess()
    private(set) var ready: Set<Provider>?
    private var checked = Date.distantPast
    private var checking = false
    private var callbacks: [(Set<Provider>) -> Void] = []
    private var rejected = Set<Provider>()
    private var recheckRequested = false
    func simulate(_ providers: Set<Provider>) {
        guard CommandLine.arguments.contains("--debug-hooks") else { return }
        ready = providers
        checked = Date()
    }
    func invalidate(_ p: Provider) {
        rejected.insert(p)
        ready?.remove(p)
    }
    func usable(_ p: Provider) -> Bool {
        ready?.contains(p) == true && -checked.timeIntervalSinceNow < 300
    }
    func check(force: Bool, done: @escaping (Set<Provider>) -> Void) {
        if !force, let ready, -checked.timeIntervalSinceNow < 180 { done(ready); return }
        callbacks.append(done)
        if checking {
            // A completed sign-in can race a check started before the browser opened.
            if force { recheckRequested = true }
            return
        }
        if force { rejected.removeAll() }
        probe()
    }

    private func probe() {
        checking = true
        let group = DispatchGroup()
        var found = Set<Provider>()
        for provider in [Provider.claude, .codex] {
            group.enter()
            DispatchQueue.global(qos: .utility).async {
                let available = SetupModel.check(provider) == .ready
                DispatchQueue.main.async {
                    if available { found.insert(provider) }
                    group.leave()
                }
            }
        }
        group.notify(queue: .main) {
            if self.recheckRequested {
                self.recheckRequested = false
                self.rejected.removeAll()
                self.probe()
                return
            }
            self.checked = Date()
            self.checking = false
            let active = found.subtracting(self.rejected)
            self.ready = active
            let replies = self.callbacks
            self.callbacks = []
            for reply in replies { reply(active) }
        }
    }
}

// A success on one account must not suppress retries on another. A
// backwards clock adjustment should not pin a stale catalog indefinitely.
struct CatalogFreshness {
    var success: [Provider: Date] = [:]
    private var attempts: [Provider: Date] = [:]

    mutating func begin(_ provider: Provider, force: Bool, now: Date = Date()) -> Bool {
        if !force {
            if let date = success[provider], (0..<21600).contains(now.timeIntervalSince(date)) { return false }
            if let date = attempts[provider], (0..<120).contains(now.timeIntervalSince(date)) { return false }
        }
        attempts[provider] = now
        return true
    }
}

@Observable
final class ModelCatalog {
    static let shared = ModelCatalog()
    private let url = Paths.support.appendingPathComponent("models.json")
    private(set) var models: [ModelOption]
    @ObservationIgnored private var freshness = CatalogFreshness()

    static let fallback: [ModelOption] = [
        ModelOption(value: "haiku", title: "Haiku", efforts: claudeEfforts),
        ModelOption(value: "sonnet", title: "Sonnet", efforts: claudeEfforts),
        ModelOption(value: "opus", title: "Opus", efforts: claudeEfforts),
        ModelOption(value: "codex:default", title: "Codex Default", efforts: ["low", "medium", "high", "xhigh"]),
    ]

    // Why Claude's fast mode is off for this account (extra usage not
    // turned on, say); nil when it can be used.
    private(set) var claudeFastOff: String?

    // Accept older caches for display, then verify each provider on first use.
    private struct Saved: Codable {
        var fetchedAt: Date
        var models: [ModelOption]
        var version: Int?
        var claudeFastOff: String?
        var successes: [Provider: Date]?
    }

    private func saveCatalog() {
        let snapshot = Saved(fetchedAt: freshness.success.values.min() ?? .distantPast,
                             models: models, version: 3, claudeFastOff: claudeFastOff,
                             successes: freshness.success)
        if let data = try? JSONEncoder().encode(snapshot) { try? data.write(to: url, options: .atomic) }
    }

    private init() {
        if let data = try? Data(contentsOf: url), let saved = try? JSONDecoder().decode(Saved.self, from: data) {
            models = saved.models
            if saved.version == 3 { freshness.success = saved.successes ?? [:] }
            claudeFastOff = saved.claudeFastOff
        } else {
            models = Self.fallback
        }
    }

    func option(_ value: String) -> ModelOption? { models.first { $0.value == value } }

    func claudeFastUnavailable(_ why: String) {
        guard claudeFastOff != why else { return }
        claudeFastOff = why
        saveCatalog()
    }

    // With the provider when the title alone doesn't say it ("Codex (default model)").
    func fullTitle(_ value: String) -> String {
        if value == codexPrefix + "default" { return "Codex (default model)" }
        let t = title(value)
        let p = providerOf(value)
        return t.localizedCaseInsensitiveContains(p.name) || (p == .codex && t.lowercased().hasPrefix("gpt")) ? t : "\(p.name) \(t)"
    }

    func title(_ value: String) -> String {
        if value == codexPrefix + "default", option(value) == nil { return "Codex Default" }
        return option(value)?.name ?? (value.hasPrefix(codexPrefix) ? String(value.dropFirst(codexPrefix.count)).replacingOccurrences(of: "-", with: " ") : value.capitalized)
    }

    @ObservationIgnored private var waiting: [Provider: [(Bool) -> Void]] = [:]

    func refreshIfStale(_ connected: Set<Provider>) {
        for p in connected { fetch(p, force: false) { _ in } }
    }

    func refresh(completion: (([Provider]) -> Void)? = nil) {
        var refreshed = Set<Provider>()
        let group = DispatchGroup()
        for p in [Provider.claude, .codex] {
            group.enter()
            fetch(p, force: true) { success in
                if success { refreshed.insert(p) }
                group.leave()
            }
        }
        if let completion {
            group.notify(queue: .main) { completion([Provider.claude, .codex].filter(refreshed.contains)) }
        }
    }

    private func fetch(_ provider: Provider, force: Bool, done: @escaping (Bool) -> Void) {
        if waiting[provider] != nil {
            waiting[provider]?.append(done)
            return
        }
        guard freshness.begin(provider, force: force) else { done(false); return }
        waiting[provider] = [done]
        let finish: ([ModelOption]?) -> Void = { [self] options in
            if let options {
                let other = models.filter { $0.provider != provider }
                let merged = provider == .claude ? options + other : other + options
                if models != merged { models = merged }
                freshness.success[provider] = Date()
                saveCatalog()
            }
            let callbacks = waiting.removeValue(forKey: provider) ?? []
            callbacks.forEach { $0(options != nil) }
        }
        if provider == .claude { fetchClaudeModels(finish) }
        else { fetchCodexModels(finish) }
    }

    // The model list Claude Code returns to `initialize`, as in the Agent SDK.
    private func fetchClaudeModels(_ done: @escaping ([ModelOption]?) -> Void) {
        guard let bin = ClaudeRunner.shared.binary else { return done(nil) }
        let p = LineProcess(executable: bin, arguments: [
            "-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
            "--tools", "", "--strict-mcp-config", "--setting-sources", "", "--no-session-persistence",
            // Fast mode asked for: the reply says whether this account can have it.
            "--settings", #"{"fastMode":true}"#,
        ], directory: Paths.work)
        var finished = false
        let finish = { (m: [ModelOption]?) in
            guard !finished else { return }
            finished = true
            p.kill()
            done(m)
        }
        p.onLine = { line in
            guard let e = jsonObject(line), e["type"] as? String == "control_response" else { return }
            let response = (e["response"] as? [String: Any])?["response"] as? [String: Any]
            let list = response?["models"] as? [[String: Any]] ?? []
            // Off with a reason: not for this account (an answer can find that
            // too). On: offered again (extra usage turned on since, say).
            let state = response?["fast_mode_state"] as? String
            let reason = response?["fast_mode_disabled_reason"] as? String
            if state == "on" { self.claudeFastOff = nil } else if let reason { self.claudeFastOff = reason }
            var seen = Set<String>()
            let models: [ModelOption] = list.compactMap { m in
                guard let value = m["value"] as? String, value != "default" else { return nil }
                let resolved = (m["resolvedModel"] as? String) ?? value
                guard seen.insert(resolved).inserted else { return nil }
                return ModelOption(value: value, title: (m["displayName"] as? String) ?? value,
                                   efforts: (m["supportedEffortLevels"] as? [String]) ?? claudeEfforts,
                                   fastTier: m["supportsFastMode"] as? Bool == true ? "fast" : nil)
            }
            finish(models.isEmpty ? nil : models)
        }
        p.onExit = { _, _ in finish(nil) }
        do { try p.start() } catch { return finish(nil) }
        p.writeJSON(["type": "control_request", "request_id": "models", "request": ["subtype": "initialize"]])
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { finish(nil) }
    }

    private func fetchCodexModels(_ done: @escaping ([ModelOption]?) -> Void) {
        guard let bin = CodexRunner.shared.binary else { return done(nil) }
        var finished = false
        let finish: ([ModelOption]?) -> Void = { models in
            guard !finished else { return }
            finished = true
            done(models)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { finish(nil) }
        DispatchQueue.global(qos: .utility).async {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: bin)
            p.arguments = ["debug", "models"]
            p.environment = childEnvironment()
            p.currentDirectoryURL = Paths.work
            let out = Pipe()
            p.standardOutput = out
            p.standardError = FileHandle.nullDevice
            var models: [ModelOption]?
            if (try? p.run()) != nil {
                let timeout = DispatchWorkItem { if p.isRunning { p.terminate() } }
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 20, execute: timeout)
                let data = out.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                timeout.cancel()
                let list = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["models"] as? [[String: Any]] ?? []
                var seen = Set<String>()
                models = list.compactMap { m in
                    guard let slug = m["slug"] as? String, !slug.isEmpty, m["visibility"] as? String == "list",
                          seen.insert(slug).inserted else { return nil }
                    let efforts = (m["supported_reasoning_levels"] as? [[String: Any]] ?? []).compactMap { $0["effort"] as? String }
                    let fast = (m["service_tiers"] as? [[String: Any]] ?? []).first { ($0["name"] as? String)?.lowercased() == "fast" }?["id"] as? String
                    return ModelOption(value: codexPrefix + slug, title: (m["display_name"] as? String) ?? slug,
                                       efforts: efforts, defaultEffort: m["default_reasoning_level"] as? String, fastTier: fast)
                }
                if models?.isEmpty == true { models = nil }
            }
            DispatchQueue.main.async { finish(models) }
        }
    }
}
