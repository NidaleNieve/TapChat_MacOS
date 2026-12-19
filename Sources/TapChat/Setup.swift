import AppKit
import CryptoKit
import SwiftUI

// First run (and Settings → Set Up…): install and sign in to Claude Code or
// Codex without a terminal. Choose either account. ChatGPT uses Codex on this Mac. Styled like Fandy's
// setup window: a heading, a few short rows, two buttons.

enum SetupState: Equatable {
    // installing: how far the download is (0-1), nil while finishing up.
    case checking, notInstalled, installing(Double?), signedOut, signingIn, ready
    case failed(String)

    var isBusy: Bool {
        if case .installing = self { return true }
        return self == .signingIn
    }
}

// CLI output can split the browser URL anywhere, even within a UTF-8 character.
final class LoginLinkBuffer {
    private var bytes = Data()
    func append(_ chunk: Data) -> URL? {
        bytes.append(chunk)
        if bytes.count > 32768 { bytes = Data(bytes.suffix(32768)) }
        let text = String(decoding: bytes, as: UTF8.self)
        for part in text.split(whereSeparator: { $0.isWhitespace || $0 == "\u{1B}" }) {
            guard part.endIndex != text.endIndex || chunk.isEmpty,
                  let start = part.range(of: "https://")?.lowerBound,
                  let url = URL(string: String(part[start...])), let host = url.host?.lowercased(),
                  url.user == nil, url.password == nil,
                  ["openai.com", "chatgpt.com", "claude.ai", "anthropic.com"].contains(where: { host == $0 || host.hasSuffix("." + $0) })
            else { continue }
            return url
        }
        return nil
    }
}

// Refocusing Setup must recheck account access. Checking for a newer
// release can wait briefly unless the tool changed in the meantime.
struct SetupReleaseChecks {
    private var last: [Provider: (revision: Int, time: TimeInterval)] = [:]
    private var active: [Provider: Int] = [:]

    mutating func begin(_ provider: Provider, revision: Int, at time: TimeInterval) -> Bool {
        guard active[provider] != revision else { return false }
        if let check = last[provider], check.revision == revision, time - check.time < 300 { return false }
        active[provider] = revision
        return true
    }

    mutating func finish(_ provider: Provider, revision: Int, at time: TimeInterval) {
        guard active[provider] == revision else { return }
        active[provider] = nil
        last[provider] = (revision, time)
    }
}

@Observable
final class SetupModel {
    var claude: SetupState = .checking
    var codex: SetupState = .checking
    var anyReady: Bool { claude == .ready || codex == .ready }
    // The sign-in page each CLI printed, for Open Page if the browser didn't open.
    var links: [Provider: URL] = [:]
    private(set) var browserFailed = Set<Provider>()

    func openPage(_ provider: Provider, using launch: (URL) -> Bool = { NSWorkspace.shared.open($0) }) {
        guard state(provider) == .signingIn, let link = links[provider] else { return }
        if launch(link) { browserFailed.remove(provider) }
        else { browserFailed.insert(provider) }
    }
    // Installed but older than the newest release: its newest version.
    var updates: [Provider: String] = [:]
    var updating: Set<Provider> = []
    @ObservationIgnored private var login: [Provider: Process] = [:]
    @ObservationIgnored private var revision: [Provider: Int] = [:]
    @ObservationIgnored private var checking: [Provider: Int] = [:]
    @ObservationIgnored private var releaseChecks = SetupReleaseChecks()
    @ObservationIgnored private var probing: Set<Provider> = []
    @ObservationIgnored private var poll: Timer?

    func state(_ p: Provider) -> SetupState { p == .claude ? claude : codex }
    // Signing in started (true) or ended (false): the window steps back
    // for the browser, then comes forward again.
    @ObservationIgnored var onSigningIn: ((Bool) -> Void)?
    var signingIn: Bool { claude == .signingIn || codex == .signingIn }

    private func set(_ p: Provider, _ s: SetupState) {
        if s != .signingIn { browserFailed.remove(p) }
        let was = signingIn
        if p == .claude { claude = s } else { codex = s }
        if was && !signingIn {
            poll?.invalidate()
            poll = nil
        }
        if signingIn != was { onSigningIn?(signingIn) }
    }

    // MARK: Status

    func refresh() {
        for p in [Provider.claude, .codex] {
            let token = revision[p, default: 0]
            guard !state(p).isBusy, !updating.contains(p), checking[p] != token else { continue }
            checking[p] = token
            DispatchQueue.global(qos: .userInitiated).async {
                let state = Self.check(p)
                DispatchQueue.main.async {
                    guard self.checking[p] == token else { return }
                    self.checking[p] = nil
                    guard self.revision[p, default: 0] == token else { return }
                    self.set(p, state)
                    if state == .ready || state == .signedOut {
                        self.checkRelease(p, revision: token)
                    } else {
                        self.updates[p] = nil
                    }
                }
            }
        }
    }

    private func checkRelease(_ p: Provider, revision token: Int) {
        guard releaseChecks.begin(p, revision: token, at: ProcessInfo.processInfo.systemUptime) else { return }
        DispatchQueue.global(qos: .utility).async {
            let update = ToolUpdates.installed(p).flatMap { current in
                ToolUpdates.latest(p).flatMap { ToolUpdates.newer($0, than: current) ? $0 : nil }
            }
            DispatchQueue.main.async {
                self.releaseChecks.finish(p, revision: token, at: ProcessInfo.processInfo.systemUptime)
                if self.revision[p, default: 0] == token { self.updates[p] = update }
            }
        }
    }

    // Installed? Signed in? (The CLIs' own status commands.)
    static func check(_ p: Provider) -> SetupState {
        guard let bin = p == .claude ? ClaudeRunner.shared.binary : CodexRunner.shared.binary else { return .notInstalled }
        let args = p == .claude ? ["auth", "status", "--json"] : ["login", "status"]
        guard let (code, out) = run(bin, args, timeout: 15, statusOnly: true) else { return .signedOut }
        return status(p, code: code, output: out)
    }

    static func status(_ provider: Provider, code: Int32, output: String) -> SetupState {
        guard code == 0 else { return .signedOut }
        let text = output.trimmingCharacters(in: .whitespacesAndNewlines)
        if provider == .claude {
            // A localized proxy/deprecation warning may precede the JSON object.
            guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start <= end else { return .signedOut }
            let json = (try? JSONSerialization.jsonObject(with: Data(text[start...end].utf8))) as? [String: Any]
            return claudeReady(json) ? .ready : .signedOut
        }
        let lines = text.lowercased().split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        guard !lines.contains(where: { $0.contains("not logged in") || $0.contains("logged out") }) else { return .signedOut }
        return lines.contains(where: { $0 == "logged in" || $0.hasPrefix("logged in ") }) ? .ready : .signedOut
    }

    static func claudeReady(_ status: [String: Any]?) -> Bool {
        guard let status, status["loggedIn"] as? Bool == true else { return false }
        let plan = (status["subscriptionType"] as? String)?.lowercased() ?? ""
        if ["free", "expired", "inactive", "none", "cancelled", "canceled"].contains(plan) { return false }
        // API-key and external billing accounts need no Claude subscription.
        return status["authMethod"] as? String != "claude.ai" || !plan.isEmpty
    }

    func update(_ p: Provider) {
        guard !updating.contains(p), !state(p).isBusy else { return }
        revision[p, default: 0] += 1
        let token = revision[p, default: 0]
        updating.insert(p)
        DispatchQueue.global(qos: .userInitiated).async {
            let changed = ToolUpdates.mutationQueue(for: p).sync { ToolUpdates.updateNow(p) }
            DispatchQueue.main.async {
                self.updating.remove(p)
                if changed {
                    if p == .codex { CodexRunner.shared.discardSpare() } else { ClaudeRunner.shared.discardSpare() }
                    self.updates[p] = nil
                    ModelCatalog.shared.refresh()
                }
                guard self.revision[p] == token else { return }
                self.refresh()
            }
        }
    }

    // MARK: Install

    func install(_ p: Provider) {
        guard !state(p).isBusy else { return }
        revision[p, default: 0] += 1
        let token = revision[p, default: 0]
        set(p, .installing(0))
        let progress: (Double?) -> Void = { [weak self] f in
            DispatchQueue.main.async {
                guard let self, self.revision[p] == token, case .installing = self.state(p) else { return }
                self.set(p, .installing(f))
            }
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let error = ToolUpdates.mutationQueue(for: p).sync {
                p == .claude ? Self.installClaude(progress) : Self.installCodex(progress)
            }
            let result = error.map(SetupState.failed) ?? Self.check(p)
            DispatchQueue.main.async {
                guard self.revision[p] == token else { return }
                self.set(p, result)
                if p == .codex && result == .signedOut { self.signIn(p) }
            }
        }
    }

    private static var isIntel: Bool {
        run("/usr/bin/uname", ["-m"], timeout: 5)?.1.trimmingCharacters(in: .whitespacesAndNewlines) == "x86_64"
    }

    // Downloads a file, reporting how far it is; blocks until done.
    private static func download(_ url: URL, to dest: URL, progress: @escaping (Double?) -> Void) -> Bool {
        var ok = false
        let done = DispatchSemaphore(value: 0)
        let task = URLSession.shared.downloadTask(with: url) { file, response, _ in
            if let file, (response as? HTTPURLResponse)?.statusCode == 200 {
                try? FileManager.default.removeItem(at: dest)
                ok = (try? FileManager.default.moveItem(at: file, to: dest)) != nil
            }
            done.signal()
        }
        let watch = task.progress.observe(\.fractionCompleted) { p, _ in progress(p.fractionCompleted) }
        task.resume()
        let completed = done.wait(timeout: .now() + 300) == .success
        watch.invalidate()
        guard completed else { task.cancel(); return false }
        return ok
    }

    // Anthropic's release, the way their installer gets it: the stable
    // version's build for this Mac, its checksum checked, then the build
    // installs itself (into ~/.local/bin and ~/.local/share/claude).
    static func installClaude(_ progress: @escaping (Double?) -> Void) -> String? {
        let bucket = "https://storage.googleapis.com/claude-code-dist-86c565f3-f756-42ad-8dfa-d59b1c096819/claude-code-releases"
        guard let version = (try? String(contentsOf: URL(string: "\(bucket)/stable")!, encoding: .utf8))?
                .trimmingCharacters(in: .whitespacesAndNewlines), version.wholeMatch(of: #/\d+(?:\.\d+){2}(?:-[\w.-]+)?/#) != nil
        else { return "Couldn't reach Anthropic. Check your connection." }
        let platform = isIntel ? "darwin-x64" : "darwin-arm64"
        guard let data = try? Data(contentsOf: URL(string: "\(bucket)/\(version)/manifest.json")!),
              let manifest = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let build = (manifest["platforms"] as? [String: Any])?[platform] as? [String: Any],
              let checksum = build["checksum"] as? String
        else { return "Couldn't read the Claude release." }
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("TapChat-claude-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        let binary = temp.appendingPathComponent("claude")
        guard download(URL(string: "\(bucket)/\(version)/\(platform)/claude")!, to: binary, progress: progress)
        else { return "Download failed. Check your connection." }
        progress(nil)
        guard sha256(binary) == checksum.lowercased() else { return "The download was damaged. Try again." }
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)
        guard let (code, out) = run(binary.path, ["install"], timeout: 300) else { return "Couldn't finish installing." }
        return code == 0 && ClaudeRunner.shared.binary != nil ? nil : "Install failed. " + lastLine(out)
    }

    private static func sha256(_ file: URL) -> String? {
        guard let h = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? h.close() }
        var hasher = SHA256()
        while let chunk = try? h.read(upToCount: 4 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // OpenAI's release build from GitHub, into ~/.local/bin (no Homebrew or
    // npm needed), with the helper it runs commands through (code mode host):
    // without it Codex can't run anything, not even to read attached folders.
    static func installCodex(_ progress: @escaping (Double?) -> Void) -> String? {
        if let error = installCodexPart("codex", as: "codex", progress) { return error }
        if let error = installCodexHost() { log("Codex helper install failed: \(error)") }
        return nil
    }

    static var codexHostPath: String { NSHomeDirectory() + "/.local/bin/codex-code-mode-host" }

    static func installCodexHost() -> String? {
        installCodexPart("codex-code-mode-host", as: "codex-code-mode-host") { _ in }
    }

    // One of the release's binaries (`asset`), into ~/.local/bin as `dest`.
    private static func installCodexPart(_ asset: String, as destName: String, _ progress: @escaping (Double?) -> Void) -> String? {
        let arch = isIntel ? "x86_64" : "aarch64"
        let url = URL(string: "https://github.com/openai/codex/releases/latest/download/\(asset)-\(arch)-apple-darwin.tar.gz")!
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("TapChat-codex-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        let archive = temp.appendingPathComponent("codex.tar.gz")
        guard download(url, to: archive, progress: progress) else { return "Download failed. Check your connection." }
        progress(nil)
        guard run("/usr/bin/tar", ["-xzf", archive.path, "-C", temp.path], timeout: 120)?.0 == 0 else { return "Couldn't unpack Codex." }
        let files = (try? FileManager.default.contentsOfDirectory(atPath: temp.path)) ?? []
        guard let name = files.first(where: { $0.hasPrefix(asset) && !$0.hasSuffix(".tar.gz") }) else { return "Codex wasn't in the download." }
        let bin = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".local/bin")
        try? FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let dest = bin.appendingPathComponent(destName)
        // Next to it first, then swapped in at once (rename): there's never a
        // moment without Codex (an update while answering stays unnoticed).
        let staged = bin.appendingPathComponent(".codex-\(UUID().uuidString)")
        do {
            try FileManager.default.moveItem(at: temp.appendingPathComponent(name), to: staged)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: staged.path)
            guard rename(staged.path, dest.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
            if destName == "codex" { Settings.ownCodex = true }
        } catch {
            try? FileManager.default.removeItem(at: staged)
            return "Couldn't install Codex: \(error.localizedDescription)"
        }
        return nil
    }

    // MARK: Sign in

    // The CLI's own browser sign-in; ready once its status says so.
    func signIn(_ p: Provider) {
        guard let bin = p == .claude ? ClaudeRunner.shared.binary : CodexRunner.shared.binary else { return }
        guard !state(p).isBusy else { return }
        revision[p, default: 0] += 1
        let process = Process()
        process.executableURL = URL(fileURLWithPath: bin)
        process.arguments = p == .claude ? ["auth", "login"] : ["login"]
        process.environment = childEnvironment()
        process.currentDirectoryURL = Paths.work
        let out = Pipe()
        process.standardOutput = out
        process.standardError = out
        process.standardInput = Pipe()
        // The CLI opens the sign-in page itself (opening it again made that
        // attempt invalid); the link it prints is kept for Open Page.
        let parser = LoginLinkBuffer()
        out.fileHandleForReading.readabilityHandler = { [weak self, weak process] h in
            let data = h.availableData
            if data.isEmpty { h.readabilityHandler = nil }
            DispatchQueue.main.async {
                guard let self, let process, self.login[p] === process, self.links[p] == nil else { return }
                self.links[p] = parser.append(data)
            }
        }
        links[p] = nil
        do { try process.run() } catch { set(p, .failed("Couldn't start sign-in.")); return }
        login[p] = process
        set(p, .signingIn)
        startPolling()
    }

    func cancelSignIn(_ p: Provider) {
        revision[p, default: 0] += 1
        if let proc = login.removeValue(forKey: p), proc.isRunning { proc.terminate() }
        links[p] = nil
        set(p, .signedOut)
    }

    // While signing in: ready once the status says so; back to Sign In if
    // the CLI's sign-in ended without it (or on Cancel).
    private func refreshOne(_ p: Provider) {
        guard let process = login[p], probing.insert(p).inserted else { return }
        let wasRunning = process.isRunning
        DispatchQueue.global(qos: .userInitiated).async {
            let s = Self.check(p)
            DispatchQueue.main.async {
                self.probing.remove(p)
                guard self.login[p] === process, s == .ready || !wasRunning else { return }
                if process.isRunning { process.terminate() }
                self.login[p] = nil
                self.links[p] = nil
                self.set(p, s == .signedOut ? .failed("Sign-in didn’t finish.") : s)
            }
        }
    }

    private func startPolling() {
        guard poll == nil else { return }
        poll = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] t in
            guard let self else { return t.invalidate() }
            let waiting = [Provider.claude, .codex].filter { self.state($0) == .signingIn }
            if waiting.isEmpty { t.invalidate(); self.poll = nil; return }
            waiting.forEach { self.refreshOne($0) }
        }
    }

    func stop() {
        for p in [Provider.codex, .claude] {
            revision[p, default: 0] += 1
            if state(p).isBusy {
                if p == .codex { codex = .checking } else { claude = .checking }
            }
        }
        links.removeAll()
        browserFailed.removeAll()
        login.values.filter(\.isRunning).forEach { $0.terminate() }
        login = [:]
        poll?.invalidate()
        poll = nil
    }

    // MARK: Running a command

    // Exit code and output (stdout and stderr), or nil if it couldn't start or took too long.
    // `background`: at a low CPU priority (updates nobody waits for).
    static func run(_ exe: String, _ args: [String], timeout: TimeInterval, background: Bool = false, statusOnly: Bool = false) -> (Int32, String)? {
        let p = Process()
        if background { p.qualityOfService = .utility }
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        var env = childEnvironment()
        if statusOnly { env["LC_ALL"] = "C"; env["NO_COLOR"] = "1" }
        p.environment = env
        p.currentDirectoryURL = Paths.work
        let out = Pipe()
        p.standardOutput = out
        p.standardError = out
        p.standardInput = FileHandle.nullDevice
        let exited = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in exited.signal() }
        guard (try? p.run()) != nil else { return nil }
        var data = Data()
        let reader = DispatchQueue(label: "TapChat.setup.read")
        let readDone = DispatchSemaphore(value: 0)
        reader.async {
            defer { readDone.signal() }
            let input = out.fileHandleForReading
            while true {
                let chunk = input.availableData
                if chunk.isEmpty { break }
                data.append(chunk)
                // Only status/version and the tail of install output are used.
                if data.count > 512 << 10 { data = Data(data.suffix(256 << 10)) }
            }
        }
        let deadline = DispatchTime.now() + timeout
        guard readDone.wait(timeout: deadline) == .success, exited.wait(timeout: deadline) == .success else {
            if p.isRunning { p.terminate() }
            return nil
        }
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    private static func lastLine(_ s: String) -> String {
        s.split(whereSeparator: \.isNewline).last.map(String.init)?.prefix(160).description ?? ""
    }
}

// The window: shown at launch and on the shortcut until a provider is ready.
final class SetupWindowController: NSWindowController, NSWindowDelegate {
    let setup = SetupModel()
    var onDone: (() -> Void)?
    // The onboarding follows in this window: Next, and the window stays.
    var continues = false { didSet { model.continues = continues } }
    private let model = SetupFlow()

    init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 230),
                              styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = "Set Up TapChat"
        // The title as a header in the window instead (as the onboarding's).
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        // Above everything (the chat and Settings float too).
        window.level = .modalPanel
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        super.init(window: window)
        window.delegate = self
        window.contentView = NSHostingView(rootView: SetupView(setup: setup, flow: model, done: { [weak self] in self?.finish() }))
        // Above everything, except while signing in: the browser's page must
        // be seen. Back in front once it's done.
        setup.onSigningIn = { [weak window] signing in
            guard let window else { return }
            window.level = signing ? .normal : .modalPanel
            if !signing {
                NSApp.activate(ignoringOtherApps: true)
                window.makeKeyAndOrderFront(nil)
            }
        }
        window.center()
    }
    required init?(coder: NSCoder) { fatalError() }

    func present() {
        setup.refresh()
        NSApp.activate(ignoringOtherApps: true)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    func finish() {
        setup.stop()
        if continues, !handedOn {
            handedOn = true
            // Handed on: the onboarding takes this window over.
            window?.delegate = nil
            onDone?()
        } else {
            close()
            onDone?()
        }
    }

    // The onboarding has the window (Back gives it back).
    var handedOn = false

    func windowWillClose(_ notification: Notification) { setup.stop(); window?.level = .modalPanel }
    // Back in front: checked again (a sign-in or sign-out may have happened elsewhere).
    func windowDidBecomeKey(_ notification: Notification) { setup.refresh() }
}

@Observable final class SetupFlow { var continues = false }

struct SetupView: View {
    @Bindable var setup: SetupModel
    let flow: SetupFlow
    let done: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Set Up TapChat").font(.system(size: 20, weight: .bold))
                .frame(maxWidth: .infinity)
                .padding(.bottom, 4)
            Label("Connect an account", systemImage: "person.crop.circle").font(.headline)
            Text("Choose either account. ChatGPT uses Codex on this Mac.").font(.callout).foregroundStyle(.secondary)
            VStack(spacing: 8) {
                row(.claude, "Claude", setup.claude)
                Divider()
                row(.codex, "ChatGPT", setup.codex)
            }
            Spacer(minLength: 0)
            HStack {
                Button("Quit") { NSApp.terminate(nil) }
                Spacer()
                Button(flow.continues ? "Next" : "Done", action: done).keyboardShortcut(.defaultAction).disabled(!setup.anyReady)
            }
        }
        // The title bar's own space is above this already.
        .padding(.horizontal, 20).padding(.bottom, 20).padding(.top, 2)
        .frame(width: 400, height: 230)
    }

    @ViewBuilder
    private func row(_ p: Provider, _ name: String, _ state: SetupState) -> some View {
        HStack(spacing: 8) {
            Text(name).frame(width: 60, alignment: .leading)
            if case .failed(let message) = state {
                Text(message).font(.caption).foregroundStyle(.red).lineLimit(2)
            }
            Spacer()
            switch state {
            case .checking:
                ProgressView().controlSize(.small)
            case .installing(let f):
                if let f {
                    ProgressView(value: f).frame(width: 110)
                    Text("\(Int(f * 100))%").font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 32, alignment: .trailing)
                } else {
                    ProgressView().controlSize(.small)
                    Text("Finishing…").font(.caption).foregroundStyle(.secondary)
                }
            case .notInstalled:
                Button(p == .codex ? "Install Codex & Sign In" : "Install") { setup.install(p) }
            case .signedOut:
                Button(p == .codex ? "Sign in with ChatGPT" : "Sign in with Claude") { setup.signIn(p) }
            case .signingIn:
                if setup.browserFailed.contains(p) {
                    Text("Browser didn’t open").font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("Use your browser").font(.caption).foregroundStyle(.secondary)
                }
                if setup.links[p] != nil {
                    Button(setup.browserFailed.contains(p) ? "Retry" : "Open") { setup.openPage(p) }
                        .accessibilityLabel("Open sign-in page")
                }
                Button("Cancel") { setup.cancelSignIn(p) }
            case .ready where setup.updating.contains(p):
                ProgressView().controlSize(.small)
                Text("Updating…").font(.caption).foregroundStyle(.secondary)
            case .ready:
                if let newest = setup.updates[p] {
                    Button("Update") { setup.update(p) }.help("Version \(newest) is out")
                } else {
                    Label("Ready", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                }
            case .failed:
                Button("Retry") { ClaudeRunner.shared.binary == nil && p == .claude || CodexRunner.shared.binary == nil && p == .codex ? setup.install(p) : setup.signIn(p) }
            }
        }
        .frame(minHeight: 26)
    }
}

// Claude Code and Codex kept current with their own update commands: an old
// CLI lists old models (and lacks newer options). Once a day in the
// background, and right after setup; the model list is fetched again when
// either changed.
enum ToolUpdates {
    // Setup and automatic updates can overlap. Never replace the same tool
    // from two processes at once. These queues are only waited on off-main.
    private static let claudeQueue = DispatchQueue(label: "TapChat.tools.claude")
    private static let codexQueue = DispatchQueue(label: "TapChat.tools.codex")
    static func mutationQueue(for provider: Provider) -> DispatchQueue {
        provider == .claude ? claudeQueue : codexQueue
    }

    private static var running = false

    static var appVersion: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "" }

    // First launch of a new TapChat (an update, or the first install): soon.
    static var newApp: Bool { Settings.toolsUpdatedFor != appVersion }

    static func launchDelay(newBuild: Bool, age: TimeInterval) -> TimeInterval? {
        if newBuild { return 5 }
        return age + 60 >= 86_400 ? 60 : nil
    }

    static func scheduleAfterLaunch() {
        let age = Date().timeIntervalSince(Settings.toolsUpdatedAt)
        guard let delay = launchDelay(newBuild: newApp, age: age) else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            // A manual update or a chat closing may have beaten the timer.
            if newApp { update() } else { updateIfDue() }
        }
    }

    static func updateIfDue() {
        guard Date().timeIntervalSince(Settings.toolsUpdatedAt) > 86_400 else { return }
        update()
    }

    private static func binary(_ p: Provider) -> String? { p == .claude ? ClaudeRunner.shared.binary : CodexRunner.shared.binary }

    // The installed version ("2.1.319"), and the newest one out (Claude's
    // "latest" channel, which its update command follows; Codex's latest
    // GitHub release, from where "latest" leads: …/tag/rust-v0.168.0).
    static func installed(_ p: Provider) -> String? {
        guard let bin = binary(p), let out = SetupModel.run(bin, ["--version"], timeout: 20, background: true)?.1 else { return nil }
        return out.firstMatch(of: #/(\d+(?:\.\d+)+)/#).map { String($0.1) }
    }

    static func latest(_ p: Provider) -> String? {
        if p == .claude {
            let url = URL(string: "https://storage.googleapis.com/claude-code-dist-86c565f3-f756-42ad-8dfa-d59b1c096819/claude-code-releases/latest")!
            return (try? String(contentsOf: url, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var request = URLRequest(url: URL(string: "https://github.com/openai/codex/releases/latest")!, timeoutInterval: 20)
        request.httpMethod = "HEAD"
        var final: URL?
        let wait = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: request) { _, response, _ in final = response?.url; wait.signal() }.resume()
        _ = wait.wait(timeout: .now() + 25)
        guard let tag = final?.lastPathComponent, let m = tag.firstMatch(of: #/(\d+(?:\.\d+)+)$/#) else { return nil }
        return String(m.1)
    }

    static func newer(_ a: String, than b: String) -> Bool {
        a.compare(b, options: .numeric) == .orderedDescending
    }

    // A single update attempt owns its probes. Background checks can skip
    // the network lookup unless the updater actually needs a fallback.
    static func updateVersions(_ p: Provider, chosen: Bool, progress: ((String) -> Void)?,
                               installed: () -> String?, latest: () -> String?,
                               update: () -> Int32?, install: () -> Int32)
        -> (before: String?, after: String?, code: Int32?) {
        let before = installed()
        lazy var release = latest()
        if let progress, let before, let newest = release, newer(newest, than: before) {
            progress("Updating \(p.name) to \(newest)…")
        }
        let code = update()
        lazy var after = installed()
        let stuck = before == nil || code != 0 || (p == .codex && after == before)
        if !chosen, stuck, let newest = release, before.map({ newer(newest, than: $0) }) ?? true {
            let installCode = install()
            return (before, installed(), installCode)
        }
        return (before, after, code)
    }

    // One tool brought up to date (blocking: call it off the main thread).
    @discardableResult
    static func updateNow(_ p: Provider, progress: ((String) -> Void)? = nil,
                          versions: ((String?, String?) -> Void)? = nil) -> Bool {
        guard let bin = binary(p) else { return false }
        let chosen = !(p == .claude ? Settings.claudePath : Settings.codexPath).isEmpty
        let result = updateVersions(p, chosen: chosen, progress: progress,
                                    installed: { installed(p) }, latest: { latest(p) },
                                    update: { SetupModel.run(bin, ["update"], timeout: 300, background: true)?.0 },
                                    install: {
            // Only replace an automatic installation that couldn't update itself.
            let error = p == .codex ? SetupModel.installCodex { _ in } : SetupModel.installClaude { _ in }
            if let error { log("\(p.name) own install failed: \(error)") }
            return error == nil ? 0 : 1
        })
        // TapChat's own Codex from before it fetched the helper: added now.
        if p == .codex, binary(p) == NSHomeDirectory() + "/.local/bin/codex",
           !FileManager.default.fileExists(atPath: SetupModel.codexHostPath) {
            if let error = SetupModel.installCodexHost() { log("Codex helper install failed: \(error)") }
        }
        let before = result.before, after = result.after
        log("\(p.name) update exit=\(result.code ?? -1) \(before ?? "?") -> \(after ?? "?")")
        versions?(before, after)
        return before != after
    }

    // `force`: asked for (Settings): waits for a run already going, then
    // reports. `progress`: what it's doing ("Updating Claude…"). `report`:
    // what happened, one line per tool ("Claude 2.1.319 → 2.1.322").
    static func update(force: Bool = false, progress: ((String) -> Void)? = nil,
                       report: (([String]) -> Void)? = nil, _ done: ((Bool) -> Void)? = nil) {
        if running {
            if force {
                progress?("Waiting for an update in progress…")
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { update(force: true, progress: progress, report: report, done) }
            }
            return
        }
        running = true
        let tools = [Provider.claude, .codex].filter { binary($0) != nil }
        let say: ((String) -> Void)? = progress.map { report in
            { message in DispatchQueue.main.async { report(message) } }
        }
        DispatchQueue.global(qos: .utility).async {
            var changed = false
            var lines: [String] = []
            for p in tools {
                say?("Checking \(p.name)…")
                var line = ""
                let updated = mutationQueue(for: p).sync { updateNow(p, progress: say, versions: { before, after in
                    line = before == after ? "\(p.name) \(after ?? "") is up to date"
                        : before == nil ? "\(p.name) reinstalled: \(after ?? "?")"
                        : "\(p.name) updated: \(before!) → \(after ?? "?")"
                }) }
                if updated { changed = true }
                lines.append(line)
            }
            DispatchQueue.main.async {
                running = false
                Settings.toolsUpdatedAt = Date()
                Settings.toolsUpdatedFor = appVersion
                if changed {
                    // The ready-to-go processes are the old versions: started again when needed.
                    ClaudeRunner.shared.discardSpare()
                    CodexRunner.shared.discardSpare()
                    ModelCatalog.shared.refresh()
                }
                report?(lines)
                done?(changed)
            }
        }
    }
}
