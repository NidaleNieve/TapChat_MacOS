import AppKit
import Observation
import SwiftUI

enum Layout { case bar, history, expanded }

// A message being edited: its text and attachments as changed so far.
struct MessageEdit: Codable, Equatable {
    var text: String
    var attachments: [Attachment] = []
    var replies: [ReplyNote]?
}

// What's typed but not sent in a chat, including half-finished edits.
struct Draft: Codable {
    var text = ""
    var attachments: [Attachment] = []
    // Replies (quote and note) going with the next message.
    var replies: [ReplyNote]?
    var replyNote: String?
    // Drafts from before: one quote.
    var quote: String?
    // The messages being edited (any number at once).
    var edits: [UUID: MessageEdit]?
    // Drafts saved before several edits were possible: one edit.
    var editingId: UUID?
    var editText = ""
    var editAttachments: [Attachment] = []

    // A temporary draft lives in the open composer only, never in the
    // dictionary flushed to disk when the app hides or quits.
    static func snapshot(for chat: Chat, side: Bool, text: String, files: [Attachment], replies: [ReplyNote],
                         note: String, edits: [UUID: MessageEdit]) -> Draft? {
        guard !chat.isTemporary, !side else { return nil }
        return Draft(text: text, attachments: files, replies: replies.isEmpty ? nil : replies,
                     replyNote: note.isEmpty ? nil : note, edits: edits.isEmpty ? nil : edits)
    }

    var allEdits: [UUID: MessageEdit] {
        edits ?? editingId.map { [$0: MessageEdit(text: editText, attachments: editAttachments)] } ?? [:]
    }
    var allReplies: [ReplyNote] { replies ?? quote.map { [ReplyNote(quote: $0, note: "")] } ?? [] }
    var isEmpty: Bool { text.isEmpty && attachments.isEmpty && allEdits.isEmpty && allReplies.isEmpty && (replyNote ?? "").isEmpty }
}

// Debounced by ChatModel. If launch couldn't read the archive, retry that
// read before replacing it. Only local changes win over recovered drafts.
struct DraftArchive {
    private let url: URL?
    private var entries: [UUID: Draft] = [:]
    private var changed = Set<UUID>()
    private var needsRead = false
    var isDirty: Bool { !changed.isEmpty }

    init(url: URL?) {
        self.url = url
        guard let url else { return }
        do { entries = try Self.read(url) }
        catch { needsRead = true }
    }

    private static func read(_ url: URL) throws -> [UUID: Draft] {
        do { return try JSONDecoder().decode([UUID: Draft].self, from: Data(contentsOf: url)) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return [:] }
    }

    subscript(id: UUID) -> Draft? {
        get { entries[id] }
        set {
            guard url != nil else { return }
            entries[id] = newValue
            changed.insert(id)
        }
    }

    mutating func flush() throws {
        guard let url, isDirty else { return }
        if needsRead {
            let recovered = try Self.read(url)
            for (id, draft) in recovered where !changed.contains(id) { entries[id] = draft }
            needsRead = false
        }
        try JSONEncoder().encode(entries).write(to: url, options: .atomic)
        changed.removeAll()
    }
}

// One instance belongs to a single provider attempt. The event closure
// follows the request through detach/reattach, including approval decisions.
struct ReplyFallback {
    private var canRetry: Bool

    init(fellBack: Bool, canEdit: Bool) {
        // A writable request may already have changed a file without emitting
        // any text. Never replay it automatically on another provider.
        canRetry = !fellBack && !canEdit
    }

    mutating func observe(_ event: RunEvent) {
        switch event {
        case .approval: canRetry = false
        case .text(let text) where !text.isEmpty: canRetry = false
        default: break
        }
    }

    func permits(_ result: RunResult) -> Bool {
        canRetry && result.error?.kind == .usageLimit && result.text.isEmpty
    }

    static func preservingPartial(_ result: RunResult, streamed: String) -> RunResult {
        guard result.error != nil, result.text.isEmpty, !streamed.isEmpty else { return result }
        var partial = result
        partial.text = streamed
        return partial
    }
}

// Coalesce simultaneous automatic and Settings checks from both panels.
final class UsageChecks {
    private var waiting: [Provider: [(Usage?) -> Void]] = [:]
    func request(_ provider: Provider, receive: @escaping (Usage?) -> Void,
                 start: (@escaping (Usage?) -> Void) -> Void) {
        waiting[provider, default: []].append(receive)
        guard waiting[provider]?.count == 1 else { return }
        start { [weak self] value in
            let listeners = self?.waiting.removeValue(forKey: provider) ?? []
            for listener in listeners { listener(value) }
        }
    }
}

// Identity and decisions belong to the running answer, even if the user
// changes the model picker before approving a request.
@Observable final class ActiveReply {
    var id: UUID?
    var info: (model: String, fellBack: Bool)?
    var provider: Provider? { info.map { providerOf($0.model) } }
    @ObservationIgnored var handle: RunHandle?
    var approval: Approval?
    var queue: [Approval] = []

    func cancel() {
        // A provider can finish synchronously from cancel(). Retire this
        // answer before invoking callbacks so they cannot start queued work
        // or clear the handle of a newer answer.
        let oldHandle = handle
        let unanswered = [approval].compactMap { $0 } + queue
        id = nil
        info = nil
        handle = nil
        approval = nil
        queue = []
        oldHandle?.cancel()
        unanswered.forEach { $0.respond(.deny) }
    }
}

@Observable
final class ChatModel {
    var chat = Chat()
    var draft = "" { didSet { draftChanged() } }
    var draftAttachments: [Attachment] = [] { didSet { draftChanged() } }
    // Replies to parts of messages (Reply on selected text), sent with the
    // next message, each a quote and a note; shown above the composer.
    var replies: [ReplyNote] = [] { didSet { draftChanged() } }
    // Text selected in a message: the Reply · Highlight bar shows. `above`:
    // where the bar's bottom goes (over the selection's first line, or by the
    // pointer for a tall selection); `below`: where its top goes when there's
    // no room above. In the window, top-left origin.
    struct Selection: Hashable {
        var text: String
        // The same with formulas as LaTeX, for replies and side-chat quotes.
        var quote: String
        var x: CGFloat
        var above: CGFloat
        var below: CGFloat
        var messageId: UUID?
        var answerHighlight: AnswerHighlight?
        // The pointer let go further down than the first line: the bar goes
        // under it rather than far away at the top.
        var preferBelow = false
    }
    var selection: Selection?
    // Reply being written for a selection: its quote, in a box where the bar was.
    var replyBox: Selection?
    // What's typed in it: kept here, not in the box, so closing it doesn't
    // lose it. Open again (on the same text or other text), it's still there,
    // until it's added (↩) or deleted.
    // Kept when TapChat quits too (main window only; side chats are temporary).
    var replyBoxNote = "" { didSet { draftChanged() } }
    // Bumped to make the window's edge glow for a moment (where it is, in the onboarding).
    var spotlight = 0
    @ObservationIgnored var clearSelection: (() -> Void)?
    // Where the selection bar or reply box is (window, top-left origin):
    // scrolling over them goes to the chat beneath.
    @ObservationIgnored var popupFrames: [String: CGRect] = [:]
    @ObservationIgnored var openSideChat: ((String) -> Void)?
    @ObservationIgnored var toggleSideChat: (() -> Void)?

    // Ask in Side Chat on selected text.
    func askInSideChat() {
        guard let s = selection else { return }
        selection = nil
        clearSelection?()
        openSideChat?(s.quote)
    }
    // Messages being edited, each in its own edit box.
    var edits: [UUID: MessageEdit] = [:] { didSet { draftChanged() } }
    var model = Settings.model
    // Always on: the model searches when it thinks it should.
    let webSearch = true
    // Files are being dragged somewhere: the bar shows a drop area.
    var dropZone = false
    // A brief confirmation in the header ("Forked").
    var banner: String?
    // The banner is a problem, not a confirmation.
    var bannerWarns = false
    // The assistant message being written, and what the model is doing.
    // A stopped partial answer keeps its text and has no error label.
    @ObservationIgnored private(set) var lastStoppedAnswer: UUID?
    private let activeReply = ActiveReply()
    var runningId: UUID? { activeReply.id }
    var status: String?
    static let offlineStatus = "Offline: waiting for the connection…"
    // What the running answer wants to do, waiting for the user (file editing).
    var approval: Approval? {
        get { activeReply.approval }
        set { activeReply.approval = newValue }
    }
    var approvalProvider: Provider { activeReply.provider ?? providerOf(model) }
    // Answers still being written in chats you've left, by chat: they go on,
    // and are saved when done (History shows them with a spinner).
    var background: [UUID: BackgroundRun] = [:]
    // Chats whose background answer ended with a question still queued:
    // answered when opened.
    private var queuedOnReturn: Set<UUID> = []
    var editingEnabled: Bool { Settings.fileEditing }

    func setEditing(_ enabled: Bool) {
        Settings.fileEditing = enabled
        ClaudeRunner.shared.discardSpare()
        CodexRunner.shared.discardSpare()
    }

    func memorySettingsChanged() {
        memoryPending.removeAll()
        MemoryStore.shared.invalidateLearning()
    }

    // The answer shown so far: it catches up with the CLI's text at an even pace.
    var revealId: UUID?
    var revealed = ""
    // The answer that just finished: its buttons show for a moment, then fade.
    var justFinished: UUID?
    @ObservationIgnored private var justFinishedClear: DispatchWorkItem?
    var fadeTail = 0
    var showingHistory = false
    // The window is on screen (animations pause while it isn't).
    var shown = false
    var history: [ChatSummary] = ChatStore.shared.index
    var usage: [Provider: Usage] = [:]
    var models: [ModelOption] { ModelCatalog.shared.models }
    var connected: Set<Provider>? { ProviderAccess.shared.ready }

    func checkConnected(_ done: ((Set<Provider>) -> Void)? = nil) {
        checkProviders(force: true, done: done)
    }

    func refreshConnectionsIfNeeded() {
        checkProviders(force: false) { ready in
            ModelCatalog.shared.refreshIfStale(ready)
        }
    }

    // Passive account checks respect the user's choice. Completing setup
    // explicitly selects the newly connected provider in AppDelegate.
    static func replacementProvider(for selected: Provider, ready: Set<Provider>, automatic: Bool, running: Bool) -> Provider? {
        guard automatic, !running, !ready.contains(selected), ready.contains(selected.other) else { return nil }
        return selected.other
    }

    private func checkProviders(force: Bool, done: ((Set<Provider>) -> Void)?) {
        ProviderAccess.shared.check(force: force) { [weak self] ready in
            if let self, let p = Self.replacementProvider(for: providerOf(self.model), ready: ready,
                                                         automatic: Settings.autoFallback, running: self.isRunning) {
                self.select(model: self.availableModel(p))
            }
            done?(ready)
        }
    }

    private func availableModel(_ p: Provider) -> String {
        let configured = Settings.fallback(p)
        let choices = models.filter { $0.provider == p }
        if choices.contains(where: { $0.value == configured }) { return configured }
        return ModelOption.featured(choices).first?.value ?? choices.first?.value ?? configured
    }
    var hotkeyProblem: String?
    // Heights as laid out: the composer, the glass, and the canvas it lives in.
    var barHeight: CGFloat = 44
    var glassHeight: CGFloat = 44 { didSet { if glassHeight != oldValue { onGlassChange?() } } }
    // The glass grew or shrank inside its window (the window itself stays put).
    @ObservationIgnored var onGlassChange: (() -> Void)?
    var canvasHeight: CGFloat = 560
    // Bumped to put the cursor in the composer.
    var focusToken = 0

    @ObservationIgnored var onWidthResize: ((ResizePhase) -> Void)?
    @ObservationIgnored var onLayoutChange: (() -> Void)?
    @ObservationIgnored var onHide: (() -> Void)?
    @ObservationIgnored var onCloseButton: (() -> Void)?
    @ObservationIgnored var openSettings: (() -> Void)?
    // Setup (sign in, install a tool): from an answer that failed for want of it.
    @ObservationIgnored var openSetup: (() -> Void)?
    // Side chats: whether this one sends the main chat along as background
    // (Settings → Chat sets it for new side chats), and the main chat's
    // messages so far (set by the app).
    var knowsMain = Settings.sideKnowsMain
    @ObservationIgnored var mainMessages: (() -> [Message])?
    @ObservationIgnored var onDropped: (() -> Void)?
    @ObservationIgnored private var bannerClear: DispatchWorkItem?
    // New text wakes the reveal (see wakeReveal).
    @ObservationIgnored private var latestText = "" { didSet { wakeReveal() } }
    @ObservationIgnored private var revealTimer: Timer?
    @ObservationIgnored private var cursor = RevealCursor()
    @ObservationIgnored private var lastHaptic = Date.distantPast
    @ObservationIgnored private var hapticGap: TimeInterval = 0.12
    @ObservationIgnored private var hiddenAt: Date?
    @ObservationIgnored private var drafts: DraftArchive
    @ObservationIgnored private var loadingDraft = false
    @ObservationIgnored private var connectivityObserver: NSObjectProtocol?
    @ObservationIgnored private var draftSave: Timer?
    @ObservationIgnored private var windowVisible = false
    @ObservationIgnored private var spareDiscard: DispatchWorkItem?
    @ObservationIgnored private var wasWriting = false
    private static let usageChecks = UsageChecks()
    // A Claude usage check running (Settings shows "Checking…").
    private(set) var checkingClaudeUsage = false
    @ObservationIgnored private var usageCheck: DispatchWorkItem?
    // Chats with answers memory hasn't read yet, and the run that reads them.
    @ObservationIgnored private var memoryPending: [UUID: Int] = [:]
    @ObservationIgnored private var memoryLearn: DispatchWorkItem?
    @ObservationIgnored private var learning = false
    private static let draftsURL = Paths.support.appendingPathComponent("drafts.json")

    // A side chat (Ask in Side Chat): a temporary chat in a window of its
    // own, never saved; it leaves the main chat's settings, drafts, caches
    // and History alone.
    let isSide: Bool

    init(side: Bool = false) {
        isSide = side
        drafts = DraftArchive(url: side ? nil : Self.draftsURL)
        for p in [Provider.claude, .codex] { usage[p] = Settings.usage(p) }
        // The connection lost while an answer is coming: said, instead of a
        // silent wait while the tool retries (it ends on its own if it never comes back).
        connectivityObserver = NotificationCenter.default.addObserver(forName: Connectivity.changed, object: nil, queue: .main) { [weak self] _ in
            guard let self, self.isRunning else { return }
            if Connectivity.offline { self.status = Self.offlineStatus } else if self.status == Self.offlineStatus { self.status = nil }
        }
        if !side {
            ChatStore.shared.onSaveFailure = { [weak self] why in
                // (The system's own words, often confusing, go to the log.)
                _ = why
                self?.flash("Couldn't save chats to disk. Check it has free space.", warning: true)
            }
        }
        if side {
            var c = Chat()
            c.isTemporary = true
            chat = c
            // Its own model and reasoning, from the last side chat.
            if let m = Settings.sideModel { model = m }
            if let e = Settings.sideEffort { effort = e }
            return
        }
        if let id = Settings.lastChatId, let saved = ChatStore.shared.load(id) {
            chat = saved
        } else {
            chat = Self.blankChat()
        }
        loadDraft()
        // Older builds stored one global note. Keep it with the restored chat.
        if let legacy = UserDefaults.standard.string(forKey: "replyBoxNote"), replyBoxNote.isEmpty {
            replyBoxNote = legacy
            writeDrafts()
            if !drafts.isDirty { UserDefaults.standard.removeObject(forKey: "replyBoxNote") }
        }
        // New memory: the CLIs started ahead have the old instructions. Only
        // the main window's model does this (side chats share the runners).
        if !isSide {
            MemoryStore.shared.onChange = { [weak self] in
                ClaudeRunner.shared.discardSpare()
                CodexRunner.shared.discardSpare()
                self?.warmUp()
            }
        }
    }

    deinit {
        if let connectivityObserver { NotificationCenter.default.removeObserver(connectivityObserver) }
        draftSave?.invalidate()
        revealTimer?.invalidate()
    }

    // The unsent new chat keeps one id until it's sent, so its draft (and
    // the attachments in its folder) survive switching away and quitting.
    private static func blankChat() -> Chat {
        var c = Chat()
        // A crash can leave the unsent identifier pointing at a committed
        // transcript. Never overwrite it when the next message is sent.
        let reserved = Settings.newChatId
        if ChatStore.shared.exists(reserved) { Settings.newChatId = c.id }
        else { c.id = reserved }
        return c
    }

    var layout: Layout {
        if !chat.messages.isEmpty { return .expanded }
        return showingHistory ? .history : .bar
    }

    var isRunning: Bool { runningId != nil }
    var modelTitle: String {
        if let connected, !connected.contains(providerOf(model)) { return "Choose model" }
        return ModelCatalog.shared.title(model)
    }
    var option: ModelOption? { models.first { $0.value == model } }

    // The level a run uses. Codex has no level without reasoning: Instant
    // runs as Low there. Extra High, Max and Ultra only when shown in
    // Settings, and only as high as the model goes (else its highest).
    var effectiveEffort: String {
        if providerOf(model) == .codex && effort == "instant" { return "low" }
        guard extraEfforts.contains(effort) else { return effort }
        let supported = option?.efforts ?? []
        if supported.contains(effort) { return effort }
        return extraEfforts.last { supported.contains($0) && extraEfforts.firstIndex(of: $0)! < extraEfforts.firstIndex(of: effort)! } ?? "high"
    }

    // Fast speed, when shown in Settings and the model (and for Claude, the
    // account) has it.
    var fast = Settings.fast {
        didSet { Settings.fast = fast; warmUp() }
    }
    var fastTier: String? {
        guard fast, let tier = option?.fastTier else { return nil }
        if providerOf(model) == .claude, ModelCatalog.shared.claudeFastOff != nil { return nil }
        return tier
    }
    var fastAvailable: Bool {
        option?.fastTier != nil && (providerOf(model) == .codex || ModelCatalog.shared.claudeFastOff == nil)
    }

    // Kept across chats and restarts.
    var effort = Settings.effort {
        didSet {
            if isSide { Settings.sideEffort = effort } else { Settings.effort = effort }
            warmUp()
        }
    }

    // Usage worth a quiet note: 90% of a 5-hour window, or a reached limit.
    // Only for the selected model's provider.
    var usageNotes: [Usage] {
        [providerOf(model)].compactMap { usage[$0] }.filter(\.isHigh)
    }

    // MARK: Drafts

    private func draftChanged() {
        guard !loadingDraft else { return }
        updateSpare()
        guard let d = Draft.snapshot(for: chat, side: isSide, text: draft, files: draftAttachments,
                                     replies: replies, note: replyBoxNote, edits: edits) else { return }
        drafts[chat.id] = d.isEmpty ? nil : d
        // One movable deadline per typing burst. Hiding, switching chats
        // and quitting still flush synchronously.
        let deadline = Date(timeIntervalSinceNow: 0.4)
        if let draftSave {
            draftSave.fireDate = deadline
        } else {
            let timer = Timer(fire: deadline, interval: 0, repeats: false) { [weak self] _ in self?.writeDrafts() }
            draftSave = timer
            RunLoop.main.add(timer, forMode: .common)
        }
    }

    func writeDrafts() {
        draftSave?.invalidate()
        draftSave = nil
        guard !isSide, drafts.isDirty else { return }
        do { try drafts.flush() }
        catch {
            flash("Drafts are only in memory. TapChat will retry when you edit or close the window.", warning: true)
        }
    }

    private func loadDraft() {
        loadingDraft = true
        let d = drafts[chat.id] ?? Draft()
        replyBoxNote = d.replyNote ?? ""
        draft = d.text
        replies = d.allReplies
        draftAttachments = d.attachments.filter { FileManager.default.fileExists(atPath: $0.path) }
        edits = d.allEdits.filter { e in chat.messages.contains { $0.id == e.key } }
        loadingDraft = false
    }

    // Every change of chat goes through here: the old chat's draft stays saved.
    private func switchTo(_ next: Chat) {
        // A kept chat still answering goes on in the background; a temporary
        // or side chat's answer stops (they aren't kept).
        if isRunning, !chat.isTemporary, !isSide, next.id != chat.id { detach() } else { stop(answerQueued: false) }
        endReveal()
        findQuery = nil
        findJump = nil
        findIndex = 0
        flash = nil
        flashOff = false
        selection = nil
        closeReplyBox()
        writeDrafts()
        discardTemporary()
        // Undoing a file added to the chat left behind would change this one.
        undoManager?.removeAllActions(withTarget: self)
        chat = next
        // Back to a chat still answering in the background: it picks up live.
        if let bg = background.removeValue(forKey: next.id) { reattach(bg) }
        // Its answers get parsed in the background, ready before they scroll into view.
        MarkdownCache.shared.prepare(next.messages)
        loadDraft()
        updateSpare()
        focusToken += 1
        onLayoutChange?()
    }

    // MARK: Window

    func didShow() {
        if let hiddenAt, Settings.newChatAfter > 0, !isRunning,
           Date().timeIntervalSince(hiddenAt) > Double(Settings.newChatAfter * 60), !chat.messages.isEmpty {
            newChat()
        }
        resumeDisplay()
        memoryLearn?.cancel()
        memoryLearn = nil
        focusToken += 1
        refreshConnectionsIfNeeded()
        warmUp()
        // A quick look skips usage checks. Active answers supply usage directly.
        usageCheck?.cancel()
        let check = DispatchWorkItem { [weak self] in
            guard let self, self.windowVisible else { return }
            self.usageCheck = nil
            self.checkUsage()
        }
        usageCheck = check
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: check)
    }

    // Settings opened: its figures brought up to date (as above).
    func refreshUsage() { checkUsage(evenWhileWriting: true) }

    private func checkUsage(claude: Bool = true, codex: Bool = true, evenWhileWriting: Bool = false) {
        // Claude reports usage only with a reply: when its figures are over
        // 5 minutes old and a Claude model is selected, one tiny Haiku request
        // (a few hundred tokens) brings them up to date. Not while answering:
        // the answer brings them.
        // With another provider selected too, when its reading is from a
        // window that has ended or over an hour old (Settings and the
        // fallback rely on it), as long as Claude is connected.
        refreshSharedUsage()
        let reading = usage[.claude]
        let age = -(reading?.checkedAt ?? .distantPast).timeIntervalSinceNow
        let stale = providerOf(model) == .claude ? age > 300 : (reading?.isCurrent != true || age > 3600)
        if claude, !writing || evenWhileWriting, stale, !isRunning, ClaudeRunner.shared.binary != nil,
           ProviderAccess.shared.usable(.claude), !checkingClaudeUsage {
            checkingClaudeUsage = true
            let req = RunRequest(model: "haiku", effort: "instant", webSearch: false, history: [],
                                 question: Message(role: .user, text: "Reply with just: ok"), background: true)
            Self.usageChecks.request(.claude, receive: { [weak self] reading in
                self?.checkingClaudeUsage = false
                if let reading { self?.record(reading) }
            }) { done in
                var latest: Usage?
                _ = ClaudeRunner.shared.run(req, onEvent: { e in
                    if case .usage(let u) = e { latest = u }
                }) { result in
                    if result.error?.kind == .notLoggedIn { ProviderAccess.shared.invalidate(.claude) }
                    done(latest)
                }
            }
        }
        // Codex's usage costs nothing to ask for: rechecked at most once a
        // minute, through the spare when there is one (no extra process).
        if codex, (!isRunning || evenWhileWriting), ProviderAccess.shared.usable(.codex), (usage[.codex]?.checkedAt ?? .distantPast).timeIntervalSinceNow < -60, CodexRunner.shared.binary != nil {
            Self.usageChecks.request(.codex, receive: { [weak self] u in
                if let u { self?.record(u) }
            }) { done in CodexRunner.shared.fetchUsage(done) }
        }
    }

    // Both chats share their providers and rendering caches. Only the last
    // window to disappear schedules cleanup, even if the side chat closes last.
    private static let visibleChats = NSHashTable<ChatModel>.weakObjects()
    private static var cleanup: DispatchWorkItem?

    func resumeDisplay() {
        Self.cleanup?.cancel()
        Self.cleanup = nil
        Self.visibleChats.add(self)
        windowVisible = true
        shown = true
        if revealId != nil, !isRunning { endReveal() } else { wakeReveal() }
    }

    private static func releaseIdleResources() {
        cleanup = nil
        guard visibleChats.allObjects.isEmpty else { return }
        // Running requests have already taken ownership of their processes.
        ClaudeRunner.shared.discardSpare()
        CodexRunner.shared.discardSpare()
        MarkdownCache.shared.removeAll()
        ChatStore.shared.releaseSearchCache()
        ChatStore.shared.retryFailedWrites()
        Thumbnails.removeAll()
        MadeFiles.clearCache()
        clearMathImages()
        malloc_zone_pressure_relief(nil, 0)
    }

    func didHide() {
        windowVisible = false
        shown = false
        sleepReveal()
        spareDiscard?.cancel()
        spareDiscard = nil
        usageCheck?.cancel()
        usageCheck = nil
        Self.visibleChats.remove(self)
        if Self.visibleChats.allObjects.isEmpty {
            MarkdownCache.shared.cancelPreparation()
            Self.cleanup?.cancel()
            let work = DispatchWorkItem { ChatModel.releaseIdleResources() }
            Self.cleanup = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: work)
        }
        if isSide { return }
        hiddenAt = Date()
        showingHistory = false
        writeDrafts()
        // Refresh usage on screen. Closing a chat shouldn't launch a model request.
        ToolUpdates.updateIfDue()
        // Memory: what the chats just had, read once the window has been
        // closed a little while (closed for a moment and back, nothing runs).
        memoryLearn?.cancel()
        memoryLearn = nil
        guard (!memoryPending.isEmpty || isRunning), MemoryStore.shared.canLearn else { return }
        let learn = DispatchWorkItem { [weak self] in
            guard let self, !self.windowVisible, !self.isRunning else { return }
            self.learnFromChats()
        }
        memoryLearn = learn
        DispatchQueue.main.asyncAfter(deadline: .now() + 20, execute: learn)
    }

    // One chat at a time, by the small model, at low priority. Whatever the
    // reply, the chat counts as read (a failed run isn't retried endlessly).
    func learnFromChats() {
        guard MemoryStore.shared.canLearn, !learning, let (id, first) = memoryPending.first else { return }
        memoryPending[id] = nil
        let store = MemoryStore.shared
        guard let saved = chat.id == id ? chat : ChatStore.shared.load(id), !saved.isTemporary else { return learnFromChats() }
        let count = saved.messages.count
        guard count > store.seenCount(id), let transcript = MemoryStore.transcript(saved.messages, from: max(first, store.seenCount(id)))
        else { return learnFromChats() }
        let startVersion = store.version
        let prompt = MemoryStore.prompt(current: store.items, transcript: transcript)
        learning = true
        let started = smallModelRun(prompt) { [weak self] result in
            guard let self else { return }
            self.learning = false
            // Deleting a conversation while the memory request is in flight
            // also discards its pending update.
            guard self.history.contains(where: { $0.id == id }) else {
                if !self.windowVisible { self.learnFromChats() }
                return
            }
            store.markSeen(id, count: count)
            if result.error == nil, let items = MemoryStore.parse(result.text) {
                log("memory updated: \(items.count) items")
                store.apply(items, from: startVersion)
            } else {
                log("memory: no change\(result.error.map { " (\($0.message.prefix(80)))" } ?? "")")
            }
            if !self.windowVisible { self.learnFromChats() }
        }
        if !started { learning = false }
    }


    // A CLI started ahead (a "spare") answers sooner: it's started when the
    // window opens and after each answer, as before. It's a process of
    // 100 MB or more, so while the window sits open with nothing being
    // written for a minute it's stopped, and started again on the first
    // keystroke. Hidden: stopped (didHide).
    func warmUp() {
        guard windowVisible, !isRunning else { return }
        prewarm()
        scheduleSpareDiscard()
    }

    private var writing: Bool { !draft.isEmpty || !draftAttachments.isEmpty || !edits.isEmpty }

    // Only when writing starts or stops, not on every keystroke (a spare
    // that failed would otherwise be started again on each one).
    private func updateSpare() {
        guard writing != wasWriting else { return }
        wasWriting = writing
        guard windowVisible, !isRunning else { return }
        if writing {
            spareDiscard?.cancel()
            spareDiscard = nil
            prewarm()
        } else {
            scheduleSpareDiscard()
        }
    }

    private func scheduleSpareDiscard() {
        spareDiscard?.cancel()
        spareDiscard = nil
        guard !writing else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.spareDiscard = nil
            guard !self.isRunning, !self.writing else { return }
            ClaudeRunner.shared.discardSpare()
            CodexRunner.shared.discardSpare()
        }
        spareDiscard = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 60, execute: work)
    }

    private func prewarm() {
        guard !isRunning, connected?.contains(providerOf(model)) == true else { return }
        // A plain spare can't handle additional read directories or Codex edits.
        let codex = providerOf(model) == .codex
        if (codex && editingEnabled) || draftAttachments.contains(where: \.needsReadDirectory)
            || chat.messages.contains(where: { $0.attachments.contains(where: \.needsReadDirectory) }) {
            ClaudeRunner.shared.discardSpare()
            CodexRunner.shared.discardSpare()
            return
        }
        if !codex {
            CodexRunner.shared.discardSpare()
            ClaudeRunner.shared.prewarm(model: model, effort: effectiveEffort, webSearch: webSearch, fast: fastTier != nil,
                                        work: editingEnabled ? Paths.workspace(for: chat.id) : nil)
        } else {
            ClaudeRunner.shared.discardSpare()
            CodexRunner.shared.prewarm(webSearch: webSearch)
        }
    }

    // MARK: Chats

    func newChat(temporary: Bool = false) {
        var next = Self.blankChat()
        if temporary || isSide {
            next = Chat()
            next.isTemporary = true
        }
        showingHistory = false
        if !isSide { Settings.lastChatId = nil }
        switchTo(next)
    }

    // Typed text comes along when an empty chat turns temporary or back.
    func toggleTemporary() {
        guard !isSide else { return }
        let next: Chat = {
            if chat.isTemporary { return Self.blankChat() }
            var c = Chat()
            c.isTemporary = true
            return c
        }()
        let empty = chat.messages.isEmpty
        let carryText = empty ? draft : ""
        let carryFiles = empty ? adopt(draftAttachments, into: next) : []
        if empty { draft = ""; draftAttachments = [] }
        showingHistory = false
        if !isSide { Settings.lastChatId = nil }
        switchTo(next)
        if draft.isEmpty, !carryText.isEmpty { draft = carryText }
        if !carryFiles.isEmpty { draftAttachments += carryFiles }
    }

    func open(_ id: UUID) {
        guard !isSide else { return }
        // Re-selecting the open row must not stop a live answer and replace
        // the conversation with an older on-disk snapshot.
        if id == chat.id {
            showingHistory = false
            focusToken += 1
            onLayoutChange?()
            return
        }
        guard let saved = ChatStore.shared.load(id) else {
            // Gone from disk: off the list. There but unreadable (damaged, or
            // saved by a newer TapChat): kept as it is, never deleted for it.
            if ChatStore.shared.exists(id) {
                flash("Couldn't read this chat. It's kept on disk.", warning: true)
            } else {
                ChatStore.shared.forget(id)
                history = ChatStore.shared.index
            }
            return
        }
        Settings.lastChatId = id
        showingHistory = false
        switchTo(saved)
        // A question queued while it answered in the background: answered now.
        if queuedOnReturn.remove(id) != nil, !isRunning, chat.messages.last?.role == .user { generate() }
    }

    func delete(_ id: UUID) {
        guard ChatStore.shared.delete(id) else {
            flash("Couldn't delete this chat. It’s still in History.", warning: true)
            return
        }
        background.removeValue(forKey: id)?.cancel()
        if chat.id == id {
            activeReply.cancel()
            status = nil
        }
        queuedOnReturn.remove(id)
        memoryPending[id] = nil
        drafts[id] = nil
        writeDrafts()
        history = ChatStore.shared.index
        if chat.id == id {
            if !isSide { Settings.lastChatId = nil }
            switchTo(Self.blankChat())
        }
    }

    func rename(_ id: UUID, to title: String) {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        if chat.id == id {
            chat.title = t
            chat.titleByUser = true
            save()
        } else if var saved = ChatStore.shared.load(id) {
            saved.title = t
            saved.titleByUser = true
            background[id]?.chat.title = t
            background[id]?.chat.titleByUser = true
            ChatStore.shared.save(saved)
        }
        history = ChatStore.shared.index
    }

    func backToHistory() {
        history = ChatStore.shared.index
        showingHistory = true
        onLayoutChange?()
    }

    func toggleHistory() {
        history = ChatStore.shared.index
        showingHistory.toggle()
        if !showingHistory { focusToken += 1 }
        onLayoutChange?()
    }

    private func discardTemporary() {
        if chat.isTemporary {
            try? FileManager.default.removeItem(at: Paths.folder(for: chat))
        }
    }

    func select(model value: String) {
        model = value
        if isSide { Settings.sideModel = value } else { Settings.model = value }
        warmUp()
    }

    func flash(_ text: String, warning: Bool = false) {
        banner = text
        bannerWarns = warning
        bannerClear?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.banner = nil }
        bannerClear = work
        // A problem stays long enough to read.
        DispatchQueue.main.asyncAfter(deadline: .now() + (warning ? 4.5 : 1.8), execute: work)
        if !warning { Haptics.confirm() }
    }

    // MARK: Attachments

    @MainActor func takeScreenshot(_ mode: ScreenshotCapture.Mode, toEdit: UUID?) {
        let chatID = chat.id
        ScreenshotCapture.shared.take(mode) { [weak self] outcome in
            guard let self else { return }
            switch outcome {
            case let .image(image):
                self.attachScreenshot(image, to: chatID, editing: toEdit)
            case .failed:
                self.flash("Couldn’t take the screenshot. Try again.", warning: true)
            case .permissionRequired:
                ScreenshotPermissionGuide.show()
            case .cancelled:
                break
            }
        }
    }

    @MainActor func attachScreenshot(_ image: CGImage, to chatID: UUID, editing editID: UUID?) {
        guard chat.id == chatID, editID.map({ edits[$0] != nil }) ?? true else {
            flash("The original chat or edit is no longer open.", warning: true)
            return
        }
        let attachmentImage = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
        guard let attachment = Attachments.importImage(attachmentImage, name: "Screenshot", into: Paths.folder(for: chat)) else {
            flash("Couldn’t attach the screenshot. Try again.", warning: true)
            return
        }
        attach([attachment], toEdit: editID)
        focusToken += 1
    }

    // `toEdit`: the message whose edit box gets them; nil: the composer.
    func attach(urls: [URL], toEdit: UUID? = nil) {
        let folder = Paths.folder(for: chat)
        let added = Attachments.importFiles(urls, into: folder)
        attach(added, toEdit: toEdit)
        // Any that couldn't be added (unreadable, gone, no room): said, not just missing.
        let failed = urls.count - added.count
        if failed > 0 {
            flash(failed == 1 && urls.count == 1 ? "Couldn't attach \(urls[0].lastPathComponent)" : "Couldn't attach \(failed) of the files", warning: true)
        }
    }

    func attach(_ list: [Attachment], toEdit: UUID? = nil) {
        let current = attachments(in: toEdit)
        restore(list.filter { a in !current.contains { $0.id == a.id } }.enumerated().map { (current.count + $0.offset, $0.element) }, in: toEdit,
                name: list.count == 1 ? "Add File" : "Add Files")
        onDropped?()
    }

    // Takes attachments off the composer or an edit box (✕); ⌘Z brings them
    // back where they were.
    func remove(_ list: [Attachment], from edit: UUID? = nil) {
        let ids = Set(list.map(\.id))
        let current = attachments(in: edit)
        // Only those still there (an undo can't take one off twice), with their places.
        let removed = current.enumerated().filter { ids.contains($0.element.id) }.map { ($0.offset, $0.element) }
        guard !removed.isEmpty else { return }
        setAttachments(current.filter { !ids.contains($0.id) }, in: edit)
        undoManager?.registerUndo(withTarget: self) { $0.restore(removed, in: edit, name: removed.count == 1 ? "Remove File" : "Remove Files") }
        undoManager?.setActionName(removed.count == 1 ? "Remove File" : "Remove Files")
    }

    // Puts attachments in at their places (in order), skipping any already
    // there; undone by taking those same ones off. Adding and undoing a
    // removal both come here, so ⌘Z and ⇧⌘Z go back and forth cleanly.
    private func restore(_ items: [(Int, Attachment)], in edit: UUID?, name: String) {
        var current = attachments(in: edit)
        let fresh = items.filter { item in !current.contains { $0.id == item.1.id } }.sorted { $0.0 < $1.0 }
        guard !fresh.isEmpty else { return }
        for (i, a) in fresh { current.insert(a, at: min(i, current.count)) }
        setAttachments(current, in: edit)
        let list = fresh.map(\.1)
        // ⌘Z takes them off again (⇧⌘Z puts them back), in the same undo
        // history as the text being typed.
        undoManager?.registerUndo(withTarget: self) { $0.remove(list, from: edit) }
        undoManager?.setActionName(name)
    }

    private func attachments(in edit: UUID?) -> [Attachment] {
        if let id = edit { return edits[id]?.attachments ?? [] }
        return draftAttachments
    }

    private func setAttachments(_ list: [Attachment], in edit: UUID?) {
        if let id = edit { edits[id]?.attachments = list } else { draftAttachments = list }
    }

    // This chat window's undo history, which its text fields use too (not
    // the other window's, with a side chat open).
    private var undoManager: UndoManager? {
        NSApp.windows.first { (($0 as? ChatPanel)?.delegate as? PanelController)?.model === self }?.undoManager
            ?? NSApp.windows.first { $0 is ChatPanel }?.undoManager
    }

    // A photo, scan or sketch from the iPhone (Continuity Camera).
    func importFromDevice(_ pb: NSPasteboard, toEdit: UUID? = nil) -> Bool {
        let list = Attachments.fromDevice(pb, into: Paths.folder(for: chat))
        attach(list, toEdit: toEdit)
        return !list.isEmpty
    }

    func chooseFiles(toEdit: UUID? = nil) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.level = .floating + 1
        let destination = chat.id
        if panel.runModal() == .OK, chat.id == destination, toEdit.map({ edits[$0] != nil }) ?? true {
            attach(urls: panel.urls, toEdit: toEdit)
        }
        focusToken += 1
    }

    // Attachments kept in another chat's folder (a fork, a draft carried
    // over) are copied into this one's, so deleting that chat can't break them.
    private func adopt(_ list: [Attachment], into target: Chat) -> [Attachment] {
        guard !list.isEmpty else { return [] }
        let folder = Paths.folder(for: target)
        return list.map { a in
            // (A file used where it is, outside TapChat's folders, stays there.)
            guard a.kind != .folder, !a.path.hasPrefix(folder.path + "/"),
                  a.path.hasPrefix(Paths.chats.path + "/") || a.path.hasPrefix(Paths.temporary.path + "/") else { return a }
            let dest = folder.appendingPathComponent(a.url.lastPathComponent)
            if !FileManager.default.fileExists(atPath: dest.path) {
                // Not copied (no room, say): it keeps pointing at the original, not at nothing.
                guard (try? FileManager.default.copyItem(at: a.url, to: dest)) != nil else { return a }
            }
            var copy = a
            copy.path = dest.path
            return copy
        }
    }

    // MARK: Sending

    // While an answer is still coming, the message is added at once and
    // answered when that one ends (queued): each request carries the whole
    // conversation, so two at a time would each miss the other's answer.
    func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || !draftAttachments.isEmpty || !replies.isEmpty else { return }
        var user = Message(role: .user, text: text, attachments: adopt(draftAttachments, into: chat))
        user.replies = replies.isEmpty ? nil : replies
        if !draft.isEmpty { draft = "" }
        if !draftAttachments.isEmpty { draftAttachments = [] }
        if !replies.isEmpty { replies = [] }
        replyBox = nil
        if chat.title.isEmpty {
            chat.title = titleFrom(!text.isEmpty ? text : user.replies?.first.map { $0.note.isEmpty ? $0.quote : $0.note } ?? user.attachments.first?.name ?? "Attachment")
        }
        withAnimation(.spring(duration: 0.38, bounce: 0.1)) {
            chat.messages.append(user)
            showingHistory = false
        }
        // Saved at once (one small write): a quit or crash before the answer
        // comes doesn't lose the question. (Mid-answer, the answer's own
        // save, or the one on quit, stores it.)
        if !isRunning { chat.updatedAt = Date(); save() }
        // Outside the spring: Stop and the status fade in on their own.
        if !isRunning { generate() }
        onLayoutChange?()
    }

    // A question sent while an answer was still coming, not answered yet.
    func isQueued(_ id: UUID) -> Bool {
        guard let running = runningId, let r = chat.messages.firstIndex(where: { $0.id == running }),
              let i = chat.messages.firstIndex(where: { $0.id == id }) else { return false }
        return i > r
    }

    // Reply on selected text: a box opens where the bar was, to write the note.
    func startReply() {
        replyBox = selection
        replyBoxOpened = Date()
        selection = nil
    }
    @ObservationIgnored var replyBoxOpened = Date.distantPast

    // A reply clicked: its quote, flashed in the message it's from, which
    // MessagesView scrolls to.
    // Highlight entries starting with this are find matches.
    static let findMarkPrefix = "\u{1}find:"
    private var findMark: String { Self.findMarkPrefix }
    struct Flash: Equatable {
        var id: UUID
        var quote: String
        var blink = false
        var answerHighlight: AnswerHighlight?
        var token = UUID()
    }
    // While a highlight blinks: off.
    var flashOff = false
    var flash: Flash?

    func goTo(_ reply: ReplyNote) {
        guard let id = reply.source, chat.messages.contains(where: { $0.id == id }) else { return }
        let f = Flash(id: id, quote: reply.quote)
        flash = f
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { [weak self] in
            if self?.flash == f { self?.flash = nil }
        }
    }

    // Highlights in a message, a flashing reply quote included.
    func highlights(_ m: Message) -> [String] {
        var h = m.highlights ?? []
        if let flash, flash.id == m.id {
            // A highlight blinks (off and on); a reply's quote lights up.
            if flash.blink {
                if flashOff, flash.answerHighlight == nil { h.removeAll { $0 == flash.quote } }
            } else {
                h.append(flash.quote)
            }
        }
        // Find matches, as they're written in this message (marked in orange).
        if let q = findQuery?.trimmingCharacters(in: .whitespaces), !q.isEmpty {
            h += Set(Self.occurrences(of: q, in: m.text).map { String(m.text[$0]) }).map { findMark + $0 }
        }
        return h
    }

    func answerHighlights(_ message: Message) -> [AnswerHighlight] {
        let marks = message.answerHighlights ?? []
        guard flashOff, let flash, flash.id == message.id, let target = flash.answerHighlight else { return marks }
        return marks.filter { $0 != target }
    }

    // Find in the chat (⌘F): nil while closed. Matches ignore case and
    // accents; each is where it occurs (its message, and how far into it).
    var findQuery: String?
    var findIndex = 0
    var findFocus = 0
    struct FindJump: Equatable { var id: UUID; var at: CGFloat; var token = UUID() }
    var findJump: FindJump?

    var findMatches: [(id: UUID, at: CGFloat)] {
        guard let q = findQuery?.trimmingCharacters(in: .whitespaces), !q.isEmpty else { return [] }
        return chat.messages.flatMap { m in
            Self.matchPositions(of: q, in: m.text).map { (m.id, $0) }
        }
    }

    // Count from the previous hit, not the beginning of the message for
    // every hit. A one-letter query in a long answer then stays linear.
    static func matchPositions(of q: String, in text: String) -> [CGFloat] {
        let matches = occurrences(of: q, in: text)
        guard !matches.isEmpty else { return [] }
        let length = CGFloat(max(1, text.count))
        var position = text.startIndex, offset = 0
        return matches.map { match in
            offset += text.distance(from: position, to: match.lowerBound)
            position = match.lowerBound
            return min(1, CGFloat(offset) / length)
        }
    }

    static func occurrences(of q: String, in text: String) -> [Range<String.Index>] {
        var out: [Range<String.Index>] = []
        var from = text.startIndex
        while from < text.endIndex, let r = text.range(of: q, options: [.caseInsensitive, .diacriticInsensitive], range: from..<text.endIndex) {
            guard r.upperBound > from else { break }
            out.append(r)
            from = r.upperBound
        }
        return out
    }

    func openFind() {
        if findQuery == nil { findQuery = ""; findIndex = 0 }
        findFocus += 1
    }

    func closeFind() {
        findQuery = nil
        findJump = nil
        focusToken += 1
    }

    // To the next (or previous) match, round the end.
    func findStep(_ by: Int) {
        let matches = findMatches
        guard !matches.isEmpty else { return }
        findIndex = ((findIndex + by) % matches.count + matches.count) % matches.count
        findJump = FindJump(id: matches[findIndex].id, at: matches[findIndex].at)
    }

    // The query typed: to its first match.
    func findChanged() {
        findIndex = 0
        findJump = findMatches.first.map { FindJump(id: $0.id, at: $0.at) }
    }

    // The highlights overview: every highlight in the chat, in reading order.
    var allHighlights: [(id: UUID, quote: String, answer: AnswerHighlight?)] {
        chat.messages.flatMap { m in
            let text = m.text as NSString
            let legacy = (m.highlights ?? []).map { (text.range(of: $0).location, $0, nil as AnswerHighlight?) }
            let answers = (m.answerHighlights ?? []).map { ($0.range.lowerBound, $0.quote, Optional($0)) }
            return (legacy + answers).sorted { $0.0 < $1.0 }.map { (m.id, $0.1, $0.2) }
        }
    }

    // A highlight chosen there: scrolled to, and it blinks twice.
    func goToHighlight(_ id: UUID, _ quote: String, answer: AnswerHighlight? = nil) {
        guard chat.messages.contains(where: { $0.id == id }) else { return }
        let f = Flash(id: id, quote: quote, blink: true, answerHighlight: answer)
        flash = f
        flashOff = false
        for (t, off) in [(0.45, true), (0.7, false), (0.95, true), (1.2, false)] {
            DispatchQueue.main.asyncAfter(deadline: .now() + t) { [weak self] in
                guard self?.flash == f else { return }
                self?.flashOff = off
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { [weak self] in
            if self?.flash == f { self?.flash = nil; self?.flashOff = false }
        }
    }

    // The note written: the reply joins the next message (above the composer).
    func addReply() {
        guard let box = replyBox else { return }
        replies.append(ReplyNote(quote: box.quote, note: replyBoxNote.trimmingCharacters(in: .whitespacesAndNewlines), source: box.messageId))
        replyBox = nil
        replyBoxNote = ""
        clearSelection?()
        focusToken += 1
    }

    // The reply box closed any other way (a click elsewhere, Escape, another
    // chat): what's typed stays for the next time it opens.
    func closeReplyBox() {
        replyBox = nil
    }

    // Highlight on selected text: marked in its message, or unmarked when it already is.
    func toggleHighlight() {
        guard let s = selection, let id = s.messageId, let i = chat.messages.firstIndex(where: { $0.id == id }) else { return }
        var message = chat.messages[i]
        var list = message.highlights ?? []
        var answers = message.answerHighlights ?? []
        if isHighlighted(s) {
            // All of it was highlighted: that highlight goes.
            list.removeAll { $0.contains(s.quote) }
            if let selected = s.answerHighlight { answers.removeAll { $0.contains(selected) } }
        } else if let selected = s.answerHighlight {
            answers.removeAll { selected.contains($0) }
            answers.append(selected)
        } else {
            // More than what's highlighted: one highlight over all of it,
            // taking in the smaller ones inside.
            list.removeAll { s.quote.contains($0) }
            list.append(s.quote)
        }
        message.highlights = list.isEmpty ? nil : list
        message.answerHighlights = answers.isEmpty ? nil : answers
        chat.messages[i] = message
        selection = nil
        clearSelection?()
        save()
    }

    func isHighlighted(_ s: Selection) -> Bool {
        guard let id = s.messageId, let m = chat.messages.first(where: { $0.id == id }) else { return false }
        // Only when all of the selection is inside a highlight.
        if let selected = s.answerHighlight,
           (m.answerHighlights ?? []).contains(where: { $0.contains(selected) && $0.quote.contains(selected.quote) }) { return true }
        return (m.highlights ?? []).contains { $0.contains(s.quote) }
    }

    // The message showing `block` (the text of one paragraph, list item,
    // heading or table cell, as drawn): where a selection was made.
    func messageId(showing block: String) -> UUID? {
        for m in chat.messages.reversed() {
            if m.role == .user {
                if m.text == block { return m.id }
            } else if !m.text.isEmpty, markdownGroups(MarkdownCache.shared.blocks(for: m.id, text: m.text)).contains(where: { $0.plain == block }) {
                return m.id
            }
        }
        return nil
    }

    // Answers the last message (a user message).
    private func generate(fellBackFrom: Provider? = nil, queued: [Message] = []) {
        guard let question = chat.messages.last, question.role == .user else { return }
        // The latest usage either window has seen (each saves what it learns):
        // a side chat knows when the main chat found a provider out, and back.
        refreshSharedUsage()
        var runModel = model
        var note: String?
        if let from = fellBackFrom {
            note = fallbackNote(from: from, to: runModel)
        } else if Settings.autoFallback, usage[providerOf(model)]?.isExhausted == true,
                  let fb = fallback(for: providerOf(model)) {
            note = fallbackNote(from: providerOf(model), to: fb)
            runModel = fb
            select(model: fb)
        }
        var answer = Message(role: .assistant, text: "", model: runModel, note: note)
        answer.startedAt = Date()
        chat.messages.append(answer)
        activeReply.id = answer.id
        status = nil
        startReveal(answer.id)
        Settings.noteUsed(runModel)
        var req = RunRequest(model: runModel, effort: effectiveEffort, webSearch: webSearch,
                             history: Array(chat.messages.dropLast(2)), question: question)
        req.fastTier = fastTier
        req.workDir = editingEnabled ? Paths.workspace(for: chat.id) : nil
        if isSide, knowsMain { req.mainChat = mainMessages?() ?? [] }
        // A retry on another provider answers the original question. Follow-ups
        // queued during that request still belong after its new placeholder.
        if !queued.isEmpty { chat.messages.append(contentsOf: queued) }
        let usedFallback = note != nil
        activeReply.info = (runModel, usedFallback)
        let chatId = chat.id
        var retry = ReplyFallback(fellBack: usedFallback, canEdit: req.canEdit)
        let onEvent: (RunEvent) -> Void = { [weak self] event in
            guard let self else { return }
            retry.observe(event)
            // Left for another chat: it goes on in the background.
            if self.runningId != answer.id {
                if let bg = self.background[chatId], bg.answerId == answer.id { self.backgroundEvent(bg, event) }
                return
            }
            switch event {
            case .text(let t): self.latestText = t
            case .status(let s): if self.status != s { self.status = s }
            case .usage(let u): self.record(u)
            case .approval(let a):
                if self.approval != nil {
                    self.activeReply.queue.append(a)
                } else {
                    withAnimation(.smooth(duration: 0.25)) { self.approval = a }
                    self.status = "Waiting for you"
                    Haptics.confirm()
                }
            }
        }
        let completion: (RunResult) -> Void = { [weak self] result in
            self?.finish(answer.id, runModel, result, retryAllowed: retry.permits(result))
        }
        activeReply.handle = runWithEditReview(req, chatID: chatId, onEvent: onEvent, completion: completion) { request, event, done in
            providerOf(runModel) == .claude
                ? ClaudeRunner.shared.run(request, onEvent: event, completion: done)
                : CodexRunner.shared.run(request, onEvent: event, completion: done)
        }
    }

    // MARK: Smooth text

    private func startReveal(_ id: UUID) {
        Haptics.cancelDone()
        sleepReveal()
        revealId = id
        revealed = ""
        cursor = RevealCursor()
        fadeTail = 0
        latestText = ""
    }

    // The reveal timer runs only while there's something to show: it sleeps
    // while waiting for the model (thinking can take a while) and while the
    // window is hidden, and wakes on new text, the end of the answer, or showing.
    private func wakeReveal() {
        guard revealTimer == nil, let id = revealId, shown else { return }
        // No timer while waiting for the first words or after reattaching
        // a fully displayed stream. Completion must always get a final tick.
        if runningId == id, fadeTail == 0, latestText == revealed { return }
        let t = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in self?.revealTick() }
        RunLoop.main.add(t, forMode: .common)
        revealTimer = t
    }

    private func sleepReveal() {
        revealTimer?.invalidate()
        revealTimer = nil
    }

    private func endReveal() {
        revealTimer?.invalidate()
        revealTimer = nil
        revealId = nil
        revealed = ""
        cursor = RevealCursor()
        if !latestText.isEmpty { latestText = "" }
        fadeTail = 0
    }

    // Shows a few more characters per frame: more when it's far behind, so
    // it never lags much, and evenly instead of in network-sized jumps.
    private func revealTick() {
        guard let id = revealId else { return endReveal() }
        let target: String
        if runningId == id {
            target = latestText
        } else if let m = chat.messages.last(where: { $0.id == id }) {
            target = m.text
        } else {
            return endReveal()
        }
        cursor.update(target)
        // Once the answer is complete, the rest appears quickly instead of
        // easing in over a second.
        if cursor.advance(fast: runningId != id) {
            revealed = cursor.shown
            if fadeTail != 30 { fadeTail = 30 }
            // Light ticks at uneven gaps while text appears, some skipped.
            // None once the answer is complete: the final thump comes
            // 0.15 s later, and a tap just before it dampens it (the
            // trackpad can't give a full one so soon after another).
            if runningId == id, Date().timeIntervalSince(lastHaptic) >= hapticGap {
                lastHaptic = Date()
                hapticGap = Haptics.nextGap()
                if !Haptics.shouldSkip() { Haptics.tick() }
            }
        } else if revealed != cursor.shown {
            // A provider can retract a suffix without adding replacement
            // text. There is nothing to advance but the old suffix must go.
            revealed = cursor.shown
            fadeTail = 0
        } else if fadeTail > 0 {
            // Caught up: the last characters finish fading in.
            fadeTail = max(0, fadeTail - (runningId == id ? 2 : 6))
        } else if runningId == id {
            // Caught up, waiting for more: sleep until it comes.
            sleepReveal()
        } else if runningId != id {
            let finished = chat.messages.last { $0.id == id }
            endReveal()
            if finished?.error == nil, !(finished?.text.isEmpty ?? true) {
                // The end, felt and seen: the thump 0.15 s after the
                // last tap, and the message's buttons shown for a moment.
                Haptics.done(after: lastHaptic)
                showFinished(id)
            }
        }
    }

    private func showFinished(_ id: UUID) {
        justFinishedClear?.cancel()
        justFinished = id
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.justFinished == id else { return }
            withAnimation(.easeOut(duration: 0.6)) { self.justFinished = nil }
        }
        justFinishedClear = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4, execute: work)
    }

    // The user's answer to `approval`.
    func answer(_ decision: Approval.Decision, request: UUID) {
        guard let a = approval, a.id == request else { return }
        let next = activeReply.queue.isEmpty ? nil : activeReply.queue.removeFirst()
        withAnimation(.smooth(duration: 0.25)) { approval = next }
        if next == nil { status = decision == .deny ? nil : status == "Waiting for you" ? nil : status }
        a.respond(decision)
    }

    // Remove the failed answer and put its question back at the end for
    // the retry. Follow-ups are restored after the replacement answer.
    static func prepareFallback(_ messages: inout [Message], answerAt i: Int) -> [Message] {
        let queued = Array(messages[(i + 1)...])
        messages.removeSubrange(i...)
        return queued
    }

    private func finish(_ id: UUID, _ runModel: String, _ response: RunResult, retryAllowed: Bool) {
        guard runningId == id || background.values.contains(where: { $0.answerId == id }) else { return }
        let provider = providerOf(runModel)
        if response.error?.kind == .usageLimit {
            // The other window may have hit a limit while this request ran.
            refreshSharedUsage()
            record(.rejection(provider, previous: usage[provider]))
        }
        if response.error?.kind == .notLoggedIn || response.error?.kind == .notInstalled { ProviderAccess.shared.invalidate(provider) }
        if runningId != id, let bg = background.values.first(where: { $0.answerId == id }) {
            return finishBackground(bg, ReplyFallback.preservingPartial(response, streamed: bg.latestText))
        }
        guard runningId == id, let i = chat.messages.firstIndex(where: { $0.id == id }) else { return }
        let result = ReplyFallback.preservingPartial(response, streamed: latestText)
        activeReply.handle = nil
        activeReply.info = nil
        let unanswered = [approval].compactMap { $0 } + activeReply.queue
        approval = nil
        activeReply.queue = []
        // Resolve callbacks only after this answer has been retired. Some
        // runners can call completion synchronously when permission is denied.
        defer { unanswered.forEach { $0.respond(.deny) } }
        if retryAllowed, result.text.isEmpty, Settings.autoFallback,
           let fb = fallback(for: provider) {
            let queued = Self.prepareFallback(&chat.messages, answerAt: i)
            activeReply.id = nil
            select(model: fb)
            generate(fellBackFrom: provider, queued: queued)
            return
        }
        chat.messages[i].text = result.text
        chat.messages[i].durationMs = result.durationMs
        if let e = result.error, e.kind != .cancelled || result.text.isEmpty {
            chat.messages[i].error = errorText(e, provider)
        }
        // The reveal finishes on its own, then shows the message as saved.
        activeReply.id = nil
        status = nil
        chat.updatedAt = Date()
        save()
        wakeReveal()
        if NSApp.isActive { warmUp() }
        if result.error == nil, !result.text.isEmpty {
            nameFromContent()
            if !chat.isTemporary, !isSide, MemoryStore.shared.canLearn, memoryPending[chat.id] == nil {
                memoryPending[chat.id] = max(0, i - 1)
            }
        }
        // A question sent meanwhile is answered now.
        if chat.messages.last?.role == .user { generate() }
    }

    // A title for what the chat is about, written by a small fast model
    // after the first answer and again every 3rd one, as the topic drifts.
    // Cheap: the selected provider's smallest model (Claude Haiku, Codex
    // Luna; the other provider when it's out of usage), without reasoning, tools or web
    // search, given only the current title, up to 8 questions spread over
    // the whole chat (100 characters each) and the start of the latest
    // answer: ~1,200 characters in, a few words back. Not for chats you renamed, forks or temporary chats.
    static let retitleEvery = 3

    private func nameFromContent(force: Bool = false) {
        guard !chat.isTemporary, chat.parentId == nil, chat.titleByUser != true else { return }
        let answers = chat.messages.filter { $0.role == .assistant && $0.error == nil && !$0.text.isEmpty }
        guard let latest = answers.last, force || answers.count % Self.retitleEvery == 1 else { return }
        // Spread over the chat, first and latest included: the title is about
        // the whole conversation, not only where it is now.
        let all = chat.messages.filter { $0.role == .user }
        let picks = all.count <= 8 ? Array(all.indices) : (0..<8).map { $0 * (all.count - 1) / 7 }
        let questions = picks.map { all[$0] }
            .map { "- " + ($0.text.isEmpty ? ($0.attachments.first?.name ?? "Attachment") : String($0.text.prefix(100))) }
        let before = chat.title
        let latestID = latest.id
        let id = chat.id
        let prompt = """
            Title this conversation: 2 to 6 words naming its overall theme or purpose, \
            across all of it, not just its latest part (keep the current title if it still fits). \
            Same language as the questions; no quotes, no final full stop. Reply with the title only.

            Current title: \(before)
            Questions, first to latest:
            \(questions.joined(separator: "\n"))
            Start of the latest answer: \(latest.text.prefix(200))
            """
        let done: (RunResult) -> Void = { [weak self] result in
            guard let self, result.error == nil, let title = Self.cleanTitle(result.text), title != before else { return }
            // Only if nobody renamed it meanwhile.
            if self.chat.id == id {
                guard self.chat.title == before, self.chat.titleByUser != true,
                      self.chat.messages.contains(where: { $0.id == latestID }) else { return }
                self.chat.title = title
                // Mid-answer, that answer's own save stores it (saving now would
                // write the unfinished answer).
                if !self.isRunning { self.save() } else { self.history = ChatStore.shared.index }
            } else if var saved = ChatStore.shared.load(id), saved.title == before, saved.titleByUser != true,
                      saved.messages.contains(where: { $0.id == latestID }) {
                saved.title = title
                self.background[id]?.chat.title = title
                ChatStore.shared.save(saved)
                self.history = ChatStore.shared.index
            }
        }
        smallModelRun(prompt, done)
    }

    // A small background request: the selected model's provider, or the
    // other one when it's out of usage (or not installed, or not
    // connected), its smallest model, without reasoning. False if neither can.
    @discardableResult
    private func smallModelRun(_ prompt: String, _ done: @escaping (RunResult) -> Void) -> Bool {
        refreshSharedUsage()
        let installed = { (p: Provider) in (p == .claude ? ClaudeRunner.shared.binary : CodexRunner.shared.binary) != nil }
        let usable = { (p: Provider) in installed(p) && self.usage[p]?.isExhausted != true && ProviderAccess.shared.usable(p) }
        let selected = providerOf(model)
        guard let provider = usable(selected) ? selected : Settings.autoFallback && usable(selected.other) ? selected.other : nil else { return false }
        let useClaude = provider == .claude
        let codexSmall = models.first { $0.provider == .codex && $0.value.contains("luna") }?.value ?? codexPrefix + "default"
        let req = RunRequest(model: useClaude ? "haiku" : codexSmall, effort: useClaude ? "instant" : "low",
                             webSearch: false, history: [], question: Message(role: .user, text: prompt), background: true)
        // Its usage report is as fresh as any: kept.
        let onEvent: (RunEvent) -> Void = { [weak self] e in if case .usage(let u) = e { self?.record(u) } }
        _ = useClaude
            ? ClaudeRunner.shared.run(req, onEvent: onEvent, completion: done)
            : CodexRunner.shared.run(req, onEvent: onEvent, completion: done)
        return true
    }

    // The question rail and its summaries (mirrors of Settings, so the view updates).
    var questionRail = Settings.questionRail
    var questionSummaries = Settings.questionSummaries
    static let summaryThreshold = 60
    @ObservationIgnored private var summarizing: Set<UUID> = []

    // Long questions without a summary yet get one, all in one small
    // request, each read with the answer before it for context ("explain
    // that again" becomes what "that" is).
    func summarizeQuestions() {
        guard questionRail, questionSummaries, !chat.isTemporary, !isSide else { return }
        let msgs = chat.messages
        var items: [(id: UUID, text: String)] = []
        for (i, m) in msgs.enumerated() where m.role == .user && m.summary == nil && !summarizing.contains(m.id) {
            let text = m.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard text.count > Self.summaryThreshold else { continue }
            let before = msgs[..<i].last { $0.role == .assistant && $0.error == nil }
            items.append((m.id, (before.map { "Context, the answer before it: " + String($0.text.prefix(300)) + "\n" } ?? "")
                + "Question: " + String(text.prefix(1500))))
            if items.count == 20 { break }
        }
        guard !items.isEmpty else { return }
        let list = items.enumerated().map { "\($0.offset + 1).\n\($0.element.text)" }.joined(separator: "\n\n")
        let prompt = "Write a short label for each numbered question below, 3 to 7 words, saying what was asked, "
            + "so it can be recognised in a list. Use the context to make vague questions specific "
            + "(\"explain that again\" names what \"that\" is). Same language as the question; no quotes, "
            + "no final full stop. Reply with one line per question, as \"number: label\", and nothing else.\n\n" + list
        let ids = items.map(\.id)
        let source = Dictionary(msgs.filter { ids.contains($0.id) }.map { ($0.id, $0.text) }, uniquingKeysWith: { a, _ in a })
        let chatId = chat.id
        summarizing.formUnion(ids)
        let done: (RunResult) -> Void = { [weak self] result in
            // A failed request isn't retried until the app restarts.
            guard let self else { return }
            guard self.chat.id == chatId, self.questionRail, self.questionSummaries else {
                self.summarizing.subtract(ids)
                return
            }
            guard result.error == nil else { return }
            var found = false
            for line in result.text.components(separatedBy: .newlines) {
                let parts = line.split(separator: ":", maxSplits: 1)
                guard parts.count == 2, let n = Int(parts[0].trimmingCharacters(in: CharacterSet(charactersIn: " -*.#"))), n > 0, n <= ids.count else { continue }
                let label = parts[1].trimmingCharacters(in: CharacterSet(charactersIn: " \"'“”*.").union(.whitespaces))
                guard !label.isEmpty, label.count <= 80, let i = self.chat.messages.firstIndex(where: { $0.id == ids[n - 1] }) else { continue }
                guard self.chat.messages[i].text == source[ids[n - 1]] else { continue }
                self.chat.messages[i].summary = label
                found = true
            }
            // Mid-answer, that answer's own save stores them.
            if found, !self.isRunning { self.save() }
        }
        if !smallModelRun(prompt, done) { summarizing.subtract(ids) }
    }

    // Retitles the open chat now (debug hook "retitle").
    func retitleNow() { nameFromContent(force: true) }

    // The model's reply as a title: its first line, without quotes, Markdown
    // or a full stop; nil if that leaves nothing sensible.
    static func cleanTitle(_ reply: String) -> String? {
        var t = reply.trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: .newlines).first ?? ""
        if t.lowercased().hasPrefix("title:") { t = String(t.dropFirst(6)) }
        t = t.trimmingCharacters(in: CharacterSet(charactersIn: " \"'“”‘’*#`.").union(.whitespaces))
        guard !t.isEmpty, t.count <= 80 else { return nil }
        return titleFrom(t)
    }

    private func fallbackNote(from: Provider, to model: String) -> String {
        "\(from.name) usage limit reached: switched to \(ModelCatalog.shared.fullTitle(model))"
    }

    private func save() {
        guard !chat.isTemporary else { return }
        ChatStore.shared.save(chat)
        Settings.lastChatId = chat.id
        // Sent: the next new chat gets its own id.
        if chat.id == Settings.newChatId { Settings.newChatId = UUID() }
        history = ChatStore.shared.index
    }

    private func errorText(_ e: RunError, _ p: Provider) -> String {
        switch e.kind {
        case .cancelled: return "Stopped."
        case .notInstalled: return e.message
        case .notLoggedIn:
            return p == .claude ? "Claude Code isn't signed in. In Terminal run `claude`, then `/login`.\n\n\(e.message)"
                : "Codex isn't signed in. In Terminal run `codex login`.\n\n\(e.message)"
        case .usageLimit: return "\(p.name) usage limit reached.\n\n\(e.message)"
        // Most often the network: say so, above the tool's own words.
        case .other: return AnswerProblem.looksOffline(e.message) ? AnswerProblem.offlineHint + "\n\n" + e.message : e.message
        }
    }

    // The fallback model on the other provider, unless it's out too.
    private func fallback(for provider: Provider) -> String? {
        let other = provider.other
        guard usage[other]?.isExhausted != true else { return nil }
        let value = availableModel(other)
        let available = other == .claude ? ClaudeRunner.shared.binary : CodexRunner.shared.binary
        guard available != nil, ProviderAccess.shared.usable(other) else { return nil }
        return value
    }

    private func refreshSharedUsage() {
        for p in [Provider.claude, .codex] {
            let latest = Usage.latest(usage[p], Settings.usage(p))
            if usage[p] != latest { usage[p] = latest }
        }
    }

    func record(_ u: Usage) {
        let p = u.provider
        let previous = Usage.latest(usage[p], Settings.usage(p))
        guard Usage.latest(previous, u) == u else {
            usage[p] = previous
            return
        }
        log("usage \(u.provider.rawValue) 5h=\(Int(u.fiveHourPercent)) resets=\(u.resetsAt.map { "\($0)" } ?? "-") side=\(isSide)")
        if usage[p] != u { usage[p] = u }
        if Settings.usage(p) != u { Settings.setUsage(u) }
    }

    // TapChat quitting mid-answer (an update, a restart): what came so far
    // is kept, marked as cut short, with Retry; the CLI is stopped.
    func saveForQuit() {
        // Answers going on in the background: kept as far as they got.
        let detached = background
        background = [:]
        for bg in detached.values {
            bg.cancel()
            var c = bg.chat
            if let i = c.messages.firstIndex(where: { $0.id == bg.answerId }) {
                c.messages[i].text = bg.latestText
                c.messages[i].error = bg.latestText.isEmpty ? "Interrupted: TapChat quit before the answer came." : nil
                if !bg.latestText.isEmpty { c.messages[i].note = "Cut short: TapChat quit while answering." }
            }
            c.updatedAt = Date()
            ChatStore.shared.save(c)
        }
        defer { discardTemporary() }
        guard let id = runningId else { return }
        activeReply.cancel()
        if let i = chat.messages.firstIndex(where: { $0.id == id }) {
            chat.messages[i].text = latestText
            chat.messages[i].error = latestText.isEmpty ? "Interrupted: TapChat quit before the answer came." : nil
            if !latestText.isEmpty { chat.messages[i].note = "Cut short: TapChat quit while answering." }
            chat.updatedAt = Date()
        }
        save()
    }

    // Frees the window at once, whatever the CLI does next; a late answer is ignored.
    // `answerQueued`: then answer a question sent meanwhile (not when leaving the chat).
    func stop(answerQueued: Bool = true) {
        guard let id = runningId else { return }
        lastStoppedAnswer = id
        activeReply.cancel()
        let text = latestText
        if let i = chat.messages.firstIndex(where: { $0.id == id }) {
            chat.messages[i].text = text
            if text.isEmpty { chat.messages[i].error = "Stopped." }
            chat.updatedAt = Date()
        }
        status = nil
        endReveal()
        save()
        if answerQueued, chat.messages.last?.role == .user { generate() }
    }

    // MARK: Background answers

    // Leaving a chat mid-answer: the run goes on, its chat (as it stands)
    // saved, so History lists it.
    private func detach() {
        guard let id = runningId, let info = activeReply.info else { return stop(answerQueued: false) }
        var c = chat
        if let i = c.messages.firstIndex(where: { $0.id == id }) { c.messages[i].text = latestText }
        c.updatedAt = Date()
        let bg = BackgroundRun(chat: c, answerId: id, runModel: info.model, fellBack: info.fellBack)
        bg.handle = activeReply.handle
        bg.latestText = latestText
        bg.status = status
        bg.approval = approval
        bg.queue = activeReply.queue
        activeReply.queue = []
        background[c.id] = bg
        ChatStore.shared.save(c)
        history = ChatStore.shared.index
        activeReply.handle = nil
        approval = nil
        activeReply.id = nil
        activeReply.info = nil
        status = nil
        endReveal()
    }

    // Back in a chat answering in the background: live again, the text so
    // far shown at once.
    private func reattach(_ bg: BackgroundRun) {
        chat = bg.chat
        activeReply.id = bg.answerId
        activeReply.info = (bg.runModel, bg.fellBack)
        activeReply.handle = bg.handle
        latestText = bg.latestText
        status = bg.status
        approval = bg.approval
        activeReply.queue = bg.queue
        revealId = bg.answerId
        cursor = RevealCursor()
        cursor.jump(to: bg.latestText)
        revealed = bg.latestText
        fadeTail = 0
        wakeReveal()
    }

    private func backgroundEvent(_ bg: BackgroundRun, _ event: RunEvent) {
        switch event {
        case .text(let t): bg.latestText = t
        case .status(let s): bg.status = s
        case .usage(let u): record(u)
        case .approval(let a):
            if bg.approval != nil {
                bg.queue.append(a)
            } else {
                // Waits for the user, shown when the chat is opened.
                bg.approval = a
                bg.status = "Waiting for you"
            }
        }
    }

    // A background answer done: saved into its chat.
    private func finishBackground(_ bg: BackgroundRun, _ result: RunResult) {
        background[bg.chat.id] = nil
        bg.approval?.respond(.deny)
        bg.queue.forEach { $0.respond(.deny) }
        var c = bg.chat
        if let i = c.messages.firstIndex(where: { $0.id == bg.answerId }) {
            c.messages[i].text = result.text
            c.messages[i].durationMs = result.durationMs
            if let e = result.error, e.kind != .cancelled || result.text.isEmpty {
                c.messages[i].error = errorText(e, providerOf(bg.runModel))
            }
        }
        c.updatedAt = Date()
        ChatStore.shared.save(c)
        history = ChatStore.shared.index
        if c.messages.last?.role == .user { queuedOnReturn.insert(c.id) }
    }

    // MARK: Editing, retrying and forking

    // Any number of messages can be edited at once, each in its own box.
    func startEdit(_ id: UUID) {
        guard !isRunning, edits[id] == nil, let m = chat.messages.first(where: { $0.id == id }), m.role == .user else { return }
        let replies = m.replies ?? m.quote.map { [ReplyNote(quote: $0, note: "")] }
        edits[id] = MessageEdit(text: m.text, attachments: m.attachments, replies: replies)
    }

    // Replies going with the next message, or with an edited one (`edit`).
    func replies(for edit: UUID?) -> [ReplyNote] {
        guard let edit else { return replies }
        return edits[edit]?.replies ?? []
    }

    func setNote(_ note: String, of reply: UUID, edit: UUID?) {
        if let edit {
            guard let k = edits[edit]?.replies?.firstIndex(where: { $0.id == reply }) else { return }
            edits[edit]?.replies?[k].note = note
        } else if let k = replies.firstIndex(where: { $0.id == reply }) {
            replies[k].note = note
        }
    }

    func removeReply(_ reply: UUID, edit: UUID?) {
        if let edit { edits[edit]?.replies?.removeAll { $0.id == reply } } else { replies.removeAll { $0.id == reply } }
    }

    func editLast() {
        if let last = chat.messages.last(where: { $0.role == .user }) { startEdit(last.id) }
    }

    func cancelEdit(_ id: UUID) {
        edits[id] = nil
        if edits.isEmpty { focusToken += 1 }
    }

    // Edits of messages no longer shown (replaced by an edit, another
    // version, a retry) go.
    private func dropStaleEdits() {
        let shown = Set(chat.messages.map(\.id))
        if edits.keys.contains(where: { !shown.contains($0) }) { edits = edits.filter { shown.contains($0.key) } }
    }

    // The edited message replaces the original; what came after is answered again.
    func saveEdit(_ id: UUID) {
        guard !isRunning, let e = edits[id], let i = chat.messages.firstIndex(where: { $0.id == id }) else { return }
        let text = e.text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Replies alone are enough, as when sending.
        guard !text.isEmpty || !e.attachments.isEmpty || !(e.replies ?? []).isEmpty else { return }
        // The version being replaced is kept, with everything after it.
        let old = chat.messages[i]
        var all = old.versions ?? []
        all.insert(Self.detached(Array(chat.messages[i...])), at: max(0, min(old.versionIndex ?? all.count, all.count)))
        var edited = old
        edited.text = text
        edited.summary = nil
        summarizing.remove(id)
        if old.text != text { edited.highlights = nil }
        edited.attachments = adopt(e.attachments, into: chat)
        edited.replies = (e.replies ?? []).isEmpty ? nil : e.replies
        edited.quote = nil
        edited.versions = all
        edited.versionIndex = all.count
        chat.messages.replaceSubrange(i..., with: [edited])
        if i == 0, chat.titleByUser != true {
            chat.title = titleFrom(!text.isEmpty ? text : edited.replies?.first.map { $0.note.isEmpty ? $0.quote : $0.note } ?? edited.attachments.first?.name ?? "Attachment")
        }
        edits[id] = nil
        dropStaleEdits()
        focusToken += 1
        // Persist the edit before the provider starts, just as send() does.
        chat.updatedAt = Date()
        save()
        generate()
    }

    // Switching versions changes the messages without anything new: the
    // chat stays scrolled where it is (MessagesView checks this).
    @ObservationIgnored var versionSwitchedAt = Date.distantPast

    // Shows version `k` of an edited question, with what followed it then.
    func showVersion(_ k: Int, of id: UUID) {
        guard !isRunning, let i = chat.messages.firstIndex(where: { $0.id == id }), let versions = chat.messages[i].versions else { return }
        var all = versions
        all.insert(Self.detached(Array(chat.messages[i...])), at: max(0, min(chat.messages[i].versionIndex ?? all.count, all.count)))
        guard all.indices.contains(k), all[k].first?.id == id else { return }
        versionSwitchedAt = Date()
        var chosen = all.remove(at: k)
        chosen[0].versions = all
        chosen[0].versionIndex = k
        chat.messages.replaceSubrange(i..., with: chosen)
        summarizing.remove(id)
        dropStaleEdits()
        save()
    }

    // A version as stored: its first message without the version list.
    private static func detached(_ tail: [Message]) -> [Message] {
        var t = tail
        t[0].versions = nil
        t[0].versionIndex = nil
        return t
    }

    func retry(_ id: UUID) {
        guard !isRunning, let i = chat.messages.firstIndex(where: { $0.id == id }), chat.messages[i].role == .assistant else { return }
        chat.messages.removeSubrange(i...)
        dropStaleEdits()
        generate()
    }

    // A new chat with everything up to this message. From a question, the
    // question goes into the composer to change before sending; from an
    // answer, what's in the composer comes along.
    func fork(at id: UUID) {
        // While an answer is being written: forking switches to the new
        // chat, and the answer goes on in the background (not from the
        // answer being written, or a question still queued).
        if let running = runningId, id == running || isQueued(id) { return }
        guard let i = chat.messages.firstIndex(where: { $0.id == id }) else { return }
        var forked = Chat()
        forked.isTemporary = chat.isTemporary
        // Forks hang under the original chat in History: "Title (Fork 2)".
        let root = chat.parentId ?? chat.id
        forked.parentId = chat.isTemporary ? nil : root
        let m = chat.messages[i]
        let kept = m.role == .user ? Array(chat.messages[..<i]) : Array(chat.messages[...i])
        // Version branches can outlive the original chat too. Copy their
        // attachments before a temporary source is discarded.
        func copyBranch(_ messages: [Message], into target: Chat) -> [Message] {
            messages.map { msg in
                var copy = msg
                copy.attachments = adopt(msg.attachments, into: target)
                copy.versions = msg.versions?.map { copyBranch($0, into: target) }
                return copy
            }
        }
        forked.messages = copyBranch(kept, into: forked)
        let rootTitle = (chat.parentId.flatMap { id in ChatStore.shared.index.first { $0.id == id }?.title } ?? chat.title)
            .replacingOccurrences(of: #" \(Fork \d+\)$"#, with: "", options: .regularExpression)
        let base = rootTitle.isEmpty ? titleFrom(m.text) : rootTitle
        let n = ChatStore.shared.index.filter { $0.parentId == root }.count + 1
        forked.title = "\(base) (Fork \(n))"
        let carried = m.role == .user
            ? (m.text, adopt(m.attachments, into: forked))
            : (draft, adopt(draftAttachments, into: forked))
        let carriedReplies = m.role == .user ? (m.replies ?? m.quote.map { [ReplyNote(quote: $0, note: "")] } ?? []) : replies
        switchTo(forked)
        if !forked.messages.isEmpty { save() }
        draft = carried.0
        draftAttachments = carried.1
        replies = carriedReplies
        flash("Forked as Fork \(n)")
    }

    // MARK: Benchmark

    // An answer streamed by a timer instead of a CLI (DebugHooks / Bench only):
    // the same reveal, rendering and saving path as a real answer.
    // `likeSend`: the question goes in the way send() puts it (animated).
    func simulateAnswer(_ full: String, chunk: Int, every: TimeInterval, likeSend: Bool = false, error: RunError? = nil, done: @escaping () -> Void) {
        if likeSend {
            if chat.title.isEmpty { chat.title = "Fake question" }
            withAnimation(.spring(duration: 0.38, bounce: 0.1)) {
                chat.messages.append(Message(role: .user, text: "Fake question"))
                showingHistory = false
            }
        } else {
            chat.messages.append(Message(role: .user, text: "Benchmark question"))
        }
        let answer = Message(role: .assistant, text: "", model: model)
        chat.messages.append(answer)
        activeReply.id = answer.id
        status = nil
        startReveal(answer.id)
        let chars = Array(full)
        var sent = 0
        Timer.scheduledTimer(withTimeInterval: every, repeats: true) { [weak self] t in
            guard let self else { return t.invalidate() }
            sent = min(chars.count, sent + chunk)
            self.latestText = String(chars[0..<sent])
            guard sent >= chars.count else { return }
            t.invalidate()
            self.finish(answer.id, self.model, RunResult(text: full, error: error, durationMs: 0), retryAllowed: false)
            Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { t2 in
                if self.revealId == nil { t2.invalidate(); done() }
            }
        }
    }
}

// An answer going on in a chat that isn't open (ChatModel.background).
// Observable: History shows when it starts waiting for the user.
@Observable final class BackgroundRun {
    var chat: Chat
    let answerId: UUID
    let runModel: String
    let fellBack: Bool
    var handle: RunHandle?
    var latestText = ""
    var status: String?
    var approval: Approval?
    var queue: [Approval] = []

    // Always remove this run from the lookup table before cancellation.
    func cancel() {
        let oldHandle = handle
        handle = nil
        oldHandle?.cancel()
        approval?.respond(.deny)
        queue.forEach { $0.respond(.deny) }
        approval = nil
        queue = []
    }

    init(chat: Chat, answerId: UUID, runModel: String, fellBack: Bool) {
        self.chat = chat
        self.answerId = answerId
        self.runModel = runModel
        self.fellBack = fellBack
    }
}
