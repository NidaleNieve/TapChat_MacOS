import AppKit
import Carbon.HIToolbox
import ServiceManagement
import SwiftUI

// Keeps the SIGTERM handler alive.
nonisolated(unsafe) var terminationSource: DispatchSourceSignal?

@main
enum Main {
    static func main() {
        if let i = CommandLine.arguments.firstIndex(of: "--selftest") {
            selfTest(Array(CommandLine.arguments[(i + 1)...]))
            return
        }
        if let i = CommandLine.arguments.firstIndex(of: "--check-pet") {
            let code = MainActor.assumeIsolated { PetCheck.run(Array(CommandLine.arguments[(i + 1)...])) }
            exit(code)
        }
        if let i = CommandLine.arguments.firstIndex(of: "--render-pet"), i + 1 < CommandLine.arguments.count {
            _ = MainActor.assumeIsolated { PetRender.run(CommandLine.arguments[i + 1]) }
            return
        }
        // Writing to a CLI that already exited must not end the app.
        signal(SIGPIPE, SIG_IGN)
        // A plain kill (SIGTERM, as from pkill or a logout) quits as Quit
        // would, so an answer under way and the drafts are saved. Costs
        // nothing until a signal comes.
        signal(SIGTERM, SIG_IGN)
        let term = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        term.setEventHandler { NSApp.terminate(nil) }
        term.resume()
        terminationSource = term
        Migration.run()
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let model = ChatModel()
    var panel: PanelController!
    // The side chat's window, made on first use; open until dismissed.
    var side: PanelController?
    var sideOpen = false
    var statusItem: NSStatusItem!
    // Setup: until Claude or Codex is installed and signed in, the shortcut opens it instead.
    var setupWindow: SetupWindowController?
    var providerReady = true
    private var checkOnFirstOpen = false
    var settingsWindow: NSWindow?
    var onboarding: OnboardingWindowController?
    var pet: PetController?
    // The onboarding closes by itself once TapChat has been hidden (and it
    // with it) for 3 minutes; showing TapChat again calls that off.
    private var onboardingTimeout: DispatchWorkItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        Settings.appearance.apply()
        Paths.tidyWorkspaces()
        _ = UpdateController.shared
        panel = PanelController(model: model)
        model.openSettings = { [weak self] in self?.showSettings() }
        model.openSetup = { [weak self] in self?.showSetup() }
        Connectivity.start()
        model.openSideChat = { [weak self] text in self?.openSideChat(text) }
        model.toggleSideChat = { [weak self] in self?.toggleSideChat() }
        // The onboarding's arrow follows the glass as it opens into a chat or shrinks to the bar.
        model.onGlassChange = { [weak self] in self?.onboarding?.updateArrow() }
        model.onCloseButton = { [weak self] in self?.closeMainChat() }
        panel.onHide = { [weak self] keepingSide in
            guard let self else { return }
            self.onboardingTimeout?.cancel()
            guard !keepingSide else { return }
            self.side?.conceal()
            guard self.onboarding != nil else { return }
            let close = DispatchWorkItem { [weak self] in
                guard let self, !self.panel.isVisible else { return }
                self.onboarding?.close()
            }
            self.onboardingTimeout = close
            DispatchQueue.main.asyncAfter(deadline: .now() + 180, execute: close)
        }
        panel.onShow = { [weak self] in
            if self?.checkOnFirstOpen == true {
                self?.checkOnFirstOpen = false
                self?.checkStartupProviders()
            }
            self?.onboardingTimeout?.cancel()
            guard let self, self.sideOpen, let side = self.side else { return }
            side.reveal()
            self.panel.panel.makeKey()
        }
        // The in-window shortcuts: only while TapChat is in front.
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self else { return e }
            // The side chat opened or closed: from the main window or the side chat.
            if ShortcutKind.sideChat.matches(e), self.panel.isKeyWindow || self.side?.panel.isKeyWindow == true {
                self.toggleSideChat()
                return nil
            }
            guard self.panel.isKeyWindow else { return e }
            if ShortcutKind.newChat.matches(e) { self.newChat(); return nil }
            if ShortcutKind.temporaryChat.matches(e) { self.newTemporaryChat(); return nil }
            if ShortcutKind.history.matches(e) { self.toggleHistory(); return nil }
            // ⌘F: find in the open chat; ⌘G / ⇧⌘G: next and previous match.
            let flags = e.modifierFlags.intersection([.command, .option, .control, .shift])
            if self.model.layout == .expanded, !self.model.showingHistory, !self.model.chat.messages.isEmpty {
                if flags == .command, Int(e.keyCode) == kVK_ANSI_F { self.model.openFind(); return nil }
                if self.model.findQuery != nil, Int(e.keyCode) == kVK_ANSI_G, flags == .command || flags == [.command, .shift] {
                    self.model.findStep(flags.contains(.shift) ? -1 : 1)
                    return nil
                }
            }
            return e
        }
        HotKeys.shared.actions[ShortcutKind.open.rawValue] = { [weak self] in
            // A menu open: it closes too. Just after one closed on the shortcut: already handled.
            guard Date() >= OpenMenu.ignoreShortcutUntil else { return }
            OpenMenu.current?.cancelTracking()
            guard let self else { return }
            // Settings left open behind other apps doesn't come along.
            if !NSApp.isActive, self.panel.isVisible == false {
                self.settingsWindow?.orderOut(nil)
                self.pet?.setInSettings(false)
            }
            // Trying it in the onboarding: the first press opens the bar (or
            // leaves it open, on a replay) and never hides it or the
            // onboarding; the bar glows so it's easy to find. Then as usual.
            if let o = self.onboarding, o.waitingForShortcut, self.providerReady,
               self.side?.panel.isVisible != true {
                if !self.panel.isVisible { self.panel.show() }
                o.shortcutUsed()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { self.model.spotlight += 1 }
                return
            }
            if !self.hideChatWindows() { self.openPanel() }
        }
        // First run, or both providers gone: setup.
        // First launch ever (nothing set up yet): setup, then the onboarding,
        // even with Claude or Codex already signed in.
        let startInSetup = !Settings.loginItemConfigured || CommandLine.arguments.contains("--setup")
        let openAtLaunch = model.hotkeyProblem != nil || ProcessInfo.processInfo.systemUptime > 180
        // Setup already checks both providers. On first launch let it
        // own the probes and show its window without waiting for a CLI.
        if startInSetup {
            providerReady = false
        } else {
            // No CLI login subprocesses at a quiet login. The first panel
            // shares its provider probe with didShow and the model picker.
            checkOnFirstOpen = !openAtLaunch
            if openAtLaunch { checkStartupProviders() }
            ToolUpdates.scheduleAfterLaunch()
        }
        OpenMenu.onShortcut = { [weak self] in _ = self?.hideChatWindows() }
        if Settings.showInDock { NSApp.setActivationPolicy(.regular) }
        buildMainMenu()
        buildStatusItem()
        DebugHooks.install(self)
        setUpLoginItem()
        if Settings.pet { setPet(true) }
        // Opened by hand (Spotlight, Launchpad, Finder): show the window. At
        // login it stays out of the way until the shortcut.
        if startInSetup { showSetup() }
        else if openAtLaunch { panel.show() }
    }

    private func checkStartupProviders() {
        ProviderAccess.shared.check(force: false) { [weak self] ready in
            guard let self else { return }
            self.providerReady = !ready.isEmpty
            if ready.isEmpty { self.showSetup() }
        }
    }

    // Open at Login is on unless turned off in Settings.
    private func setUpLoginItem() {
        guard !Settings.loginItemConfigured else { return }
        Settings.loginItemConfigured = true
        do {
            try SMAppService.mainApp.register()
            log("login item registered status=\(SMAppService.mainApp.status.rawValue)")
        } catch {
            log("login item failed: \(error)")
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        model.saveForQuit()
        side?.model.saveForQuit()
        model.writeDrafts()
        ChatStore.shared.flush()
    }

    // Opening the app while it runs (Spotlight, Finder, Launchpad) opens Settings.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings()
        return false
    }

    // The pet: shown or put away (Settings).
    func setPet(_ on: Bool) {
        if on, let pet { pet.comeBackIfAway(); return }
        if on, pet == nil {
            pet = PetController(model: model, panel: panel, toggleChat: { [weak self] petFrame in
                guard let self else { return }
                if self.providerReady { self.panel.toggle(avoiding: petFrame) } else { self.showSetup() }
            }, sideVisible: { [weak self] in self?.side?.panel.isVisible == true },
            turnOff: { [weak self] in
                Settings.pet = false
                self?.setPet(false)
            })
        } else if !on {
            pet?.close()
            pet = nil
        }
    }

    func applyHotkey() {
        let open = ShortcutKind.open.current
        if HotKeys.shared.register(.open, open) {
            model.hotkeyProblem = nil
        } else {
            model.hotkeyProblem = "\(open?.label ?? "The shortcut") is used by another app (ChatGPT, Raycast or Spotlight?). Free it there, or record another shortcut in Settings."
        }
        statusItem?.menu?.items.first?.title = open.map { "Open TapChat (\($0.label))" } ?? "Open TapChat"
    }

    func setShowMenuBarIcon(_ on: Bool) {
        Settings.showMenuBarIcon = on
        statusItem.isVisible = on
    }

    func setShowInDock(_ on: Bool) {
        Settings.showInDock = on
        NSApp.setActivationPolicy(on ? .regular : .accessory)
        // Changing it makes macOS take TapChat out of the front: back to
        // where the change was made (Settings, or the onboarding).
        let window = NSApp.keyWindow ?? settingsWindow
        DispatchQueue.main.async {
            NSApp.activate(ignoringOtherApps: true)
            window?.makeKeyAndOrderFront(nil)
        }
    }

    private func buildStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = MenuBarIcon.image
        let menu = NSMenu()
        menu.addItem(withTitle: "Open TapChat", action: #selector(openPanel), keyEquivalent: "").target = self
        menu.addItem(withTitle: "New Chat", action: #selector(newChat), keyEquivalent: "").target = self
        menu.addItem(withTitle: "New Temporary Chat", action: #selector(newTemporaryChat), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Settings…", action: #selector(showSettings), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Check for Updates…", action: #selector(checkForUpdates), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit TapChat", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        statusItem.menu = menu
        statusItem.isVisible = Settings.showMenuBarIcon
        applyHotkey()
    }

    // An accessory app shows no menu bar, but these key equivalents (and the
    // Edit menu's copy/paste/undo) only work through a main menu.
    private func buildMainMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Settings…", action: #selector(showSettings), keyEquivalent: "").target = self
        appMenu.addItem(withTitle: "Close Window", action: #selector(closePanel), keyEquivalent: "w").target = self
        appMenu.addItem(withTitle: "Quit TapChat", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)

        let chatItem = NSMenuItem()
        let chatMenu = NSMenu(title: "Chat")
        // Their shortcuts are TapChat's own (Settings), handled by the key monitor.
        chatMenu.addItem(withTitle: "New Chat", action: #selector(newChat), keyEquivalent: "").target = self
        chatMenu.addItem(withTitle: "Temporary Chat", action: #selector(newTemporaryChat), keyEquivalent: "").target = self
        chatMenu.addItem(withTitle: "History", action: #selector(toggleHistory), keyEquivalent: "").target = self
        chatMenu.addItem(withTitle: "Stop", action: #selector(stop), keyEquivalent: ".").target = self
        // Continuity Camera only takes over an Import from iPhone item that's
        // in the main menu when it's set; one made later for a pop-up menu is
        // never filled in and stays greyed out. "+" shows a copy of this one;
        // this one is hidden (macOS retitles it "<<Import From Device -
        // unlocalized>>" here, which would show with Show in Dock on).
        let device = NSMenuItem(title: "Import from iPhone", action: nil, keyEquivalent: "")
        device.identifier = NSMenuItem.importFromDeviceIdentifier
        chatMenu.addItem(device)
        device.isHidden = true
        ImportAnchor.mainMenuItem = device
        chatItem.submenu = chatMenu
        main.addItem(chatItem)

        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)
        NSApp.mainMenu = main
    }

    @objc func checkForUpdates() { UpdateController.shared.check() }

    @objc func openPanel() { if providerReady { panel.show() } else { showSetup() } }

    // The setup window. Done: the chat opens, on a model of a ready provider.
    @objc func showSetup() { showSetup(thenOnboarding: !Settings.onboarded) }

    // `thenOnboarding`: Next leads on to the onboarding in the same window
    // (first run, and Replay Onboarding).
    func showSetup(thenOnboarding: Bool) {
        if setupWindow == nil {
            let w = SetupWindowController()
            w.onDone = { [weak self, weak w] in
                guard let self, let setup = w?.setup else { return }
                self.providerReady = true
                let ready: Provider = setup.claude == .ready ? .claude : .codex
                if setup.state(providerOf(self.model.model)) != .ready {
                    self.model.select(model: Settings.fallback(ready))
                }
                ModelCatalog.shared.refresh()
                self.model.checkConnected()
                // A CLI installed before may be old (old models): updated now.
                ToolUpdates.update()
                // The first time: how to open it (they try the shortcut
                // themselves), in this same window (setup's Next).
                if w?.continues != true { self.panel.show() } else {
                    self.showOnboarding(in: w?.window)
                    // Its window is the onboarding's now: a new setup next
                    // time, unless Back brings this one back (kept until then).
                    let kept = w
                    self.setupWindow = nil
                    self.onboarding?.onBack = { [weak self] in
                        guard let self, let w = kept else { return }
                        w.handedOn = false
                        self.setupWindow = w
                        self.onboarding = nil
                        w.setup.refresh()
                    }
                }
            }
            setupWindow = w
        }
        // Next instead of Done when the onboarding follows.
        setupWindow?.continues = thenOnboarding
        setupWindow?.present()
    }

    // `window`: setup's, which becomes the onboarding (resized, not reopened).
    func showOnboarding(in window: NSWindow? = nil) {
        if onboarding == nil {
            let o = OnboardingWindowController(reusing: window)
            o.onMenuBarChange = { [weak self] on in self?.setShowMenuBarIcon(on) }
            o.onShortcutChange = { [weak self] in self?.applyHotkey() }
            o.onClose = { [weak self] in self?.onboarding = nil }
            o.barFrame = { [weak self] in
                guard let self, self.panel.isVisible else { return nil }
                return self.panel.barFrame
            }
            onboarding = o
        }
        onboarding?.present()
    }

    // Ask in Side Chat: a temporary chat beside the main one, its composer
    // holding the selected text and a new line, ready to type; not sent.
    func openSideChat(_ text: String) {
        if side == nil {
            let m = ChatModel(side: true)
            m.openSettings = { [weak self] in self?.showSettings() }
            m.openSetup = { [weak self] in self?.showSetup() }
            m.mainMessages = { [weak self] in
                guard let main = self?.model else { return [] }
                return main.chat.messages.filter { $0.id != main.runningId }
            }
            let s = PanelController(model: m, parent: panel)
            s.onDismiss = { [weak self] in self?.sideOpen = false }
            side = s
        }
        guard let side else { return }
        // In place at once: no shrinking from the last side chat, no text moving.
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t) {
            side.model.newChat()
            side.model.knowsMain = Settings.sideKnowsMain
            side.model.draft = text.isEmpty ? "" : text + "\n"
        }
        sideOpen = true
        side.show()
        side.model.focusToken += 1
    }
    // The side chat button and shortcut: closes the side chat when it's
    // open; otherwise opens it as it was left (or a new, empty one).
    func toggleSideChat() {
        if let side, side.panel.isVisible {
            side.hide()
        } else if let side {
            sideOpen = true
            side.show()
            side.model.focusToken += 1
        } else {
            openSideChat("")
        }
    }

    private func closeMainChat() {
        let sideWindow = side?.panel
        let keepingSide = sideWindow?.isVisible == true
        panel.hide(keepingSide: keepingSide)
        if keepingSide { sideWindow?.makeKey() }
    }

    private func hideChatWindows() -> Bool {
        if panel.isVisible {
            panel.hide()
        } else if let side, side.panel.isVisible {
            side.conceal()
            NSApp.hide(nil)
        } else {
            return false
        }
        return true
    }

    @objc func closePanel() {
        if settingsWindow?.isKeyWindow == true {
            settingsWindow?.close()
        } else if let side, side.panel.isKeyWindow {
            side.hide()
        } else {
            panel.hide()
        }
    }
    @objc func newChat() { model.newChat(); panel.show() }
    // ⇧⌘N: temporary chat on, or back off.
    @objc func newTemporaryChat() { model.toggleTemporary(); panel.show() }
    @objc func toggleHistory() { model.toggleHistory() }
    @objc func stop() { model.stop() }

    @objc func showSettings() {
        // A hidden login launch needs neither provider's model list.
        // The first chat or Settings window refreshes it if necessary.
        // Hidden for a while: opening Settings brings the pet back.
        pet?.comeBackIfAway()
        pet?.settingsOpened()
        if settingsWindow == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 420),
                             styleMask: [.titled, .closable], backing: .buffered, defer: false)
            w.title = "TapChat Settings"
            w.delegate = self
            w.isReleasedWhenClosed = false
            w.level = .floating + 1
            w.contentViewController = NSHostingController(rootView: SettingsView(model: model, onHotkeyChange: { [weak self] in
                self?.applyHotkey()
            }, onDockChange: { [weak self] on in self?.setShowInDock(on) },
               onMenuBarChange: { [weak self] on in self?.setShowMenuBarIcon(on) },
               onSetup: { [weak self] in self?.showSetup() },
               onPetChange: { [weak self] on in
                   self?.setPet(on)
                   self?.updatePetPreview()
               },
               onPetTabChange: { [weak self] in self?.updatePetPreview() },
               onSettingsShown: { [weak self] in self?.pet?.comeBackIfAway() },
               onOnboarding: { [weak self] in
                   // Settings floats above it: out of the way first. The
                   // whole thing again: setup, then the onboarding.
                   self?.settingsWindow?.close()
                   self?.showSetup(thenOnboarding: true)
               }))
            w.center()
            settingsWindow = w
        }
        // Signed in or out elsewhere since: Settings shows what's connected,
        // with current usage.
        model.checkConnected { [weak self] ready in
            ModelCatalog.shared.refreshIfStale(ready)
            self?.model.refreshUsage()
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
        updatePetPreview()
    }

    private func updatePetPreview() {
        let onPetTab = UserDefaults.standard.string(forKey: "settingsTab") == "pet"
        pet?.setInSettings(onPetTab && settingsWindow?.isVisible == true)
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === settingsWindow else { return }
        pet?.setInSettings(false)
        // Closing Settings can release the hosting tree, including previews.
        // The selected tab and preference values live outside the window.
        settingsWindow = nil
    }
}

extension AppAppearance {
    func apply() {
        switch self {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }
}

struct SettingsView: View {
    @Bindable var model: ChatModel
    var onHotkeyChange: () -> Void
    var onDockChange: (Bool) -> Void
    var onMenuBarChange: (Bool) -> Void
    var onSetup: () -> Void = {}
    var onPetChange: (Bool) -> Void = { _ in }
    var onPetTabChange: () -> Void = {}
    var onSettingsShown: () -> Void = {}
    var onOnboarding: () -> Void = {}
    @State private var showInDock = Settings.showInDock
    @State private var showMenuBarIcon = Settings.showMenuBarIcon
    @State private var haptics = Settings.haptics
    @State private var hapticLevel = Double(Settings.hapticStrength.rawValue)
    @State private var extraEfforts = Settings.showExtraEfforts
    @State private var showSpeed = Settings.showSpeed
    @State private var memoryOn = Settings.memory
    @State private var shareContext = Settings.shareContext
    @State private var autoMemory = Settings.autoMemory
    @State private var fileEditing = Settings.fileEditing
    @State private var confirmEditing = false
    @State private var petOn = Settings.pet
    @State private var petLook = PetLook.selected
    @State private var petLibrary: [(id: String, name: String)] = []
    @State private var creatingPet = false
    @State private var deletingDesign = false
    @State private var designError = false
    @State private var petEditor: PetEditor?
    @State private var petSwitch: Task<Void, Never>?
    @State private var departure: Date?
    @State private var petFarewell: Date?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var refreshingModels = false
    @State private var modelRefreshStatus: String?

    private struct PetEditor: Identifiable {
        let id = UUID()
        let from: String
        var creating = false
    }
    @State private var sideKnowsMain = Settings.sideKnowsMain
    @State private var petEnergy = PetEnergy.current
    @State private var petMovement = PetMovement.current
    @State private var previewLook = PetLook.current
    @State private var petReaction = PetPreviewReaction()
    @State private var petPace = PetPace.current
    @State private var questionRail = Settings.questionRail
    @State private var questionSummaries = Settings.questionSummaries
    @State private var showMemories = false
    @State private var toolsStatus: [String] = []
    @State private var checkingTools = false
    @State private var appearance = Settings.appearance
    @State private var loginStatus = SMAppService.mainApp.status
    @State private var fallbackClaude = Settings.fallbackClaude
    @State private var fallbackCodex = Settings.fallbackCodex
    @State private var autoFallback = Settings.autoFallback
    @State private var newChatAfter = Settings.newChatAfter
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var claudePath = Settings.claudePath
    @State private var codexPath = Settings.codexPath

    // A reading from an ended window says nothing about now: checking, or none.
    private func usageText(_ p: Provider) -> String {
        guard let u = model.usage[p], u.isCurrent else {
            return p == .claude && model.checkingClaudeUsage ? "Checking…" : "No current reading"
        }
        return u.summary
    }

    // A tool's path: found by itself unless one is chosen here.
    private func toolRow(_ name: String, path: Binding<String>, found: String?, save: @escaping (String) -> Void) -> some View {
        LabeledContent(name) {
            HStack(spacing: 8) {
                Text(path.wrappedValue.isEmpty ? (found ?? "Not found") : path.wrappedValue)
                    .font(.caption.monospaced()).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
                    .help(path.wrappedValue.isEmpty ? "Found automatically" : "Chosen by you")
                Button("Choose…") {
                    let open = NSOpenPanel()
                    open.message = "Choose the \(name) command-line tool"
                    open.canChooseDirectories = false
                    open.showsHiddenFiles = true
                    open.directoryURL = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".local/bin")
                    if open.runModal() == .OK, let url = open.url {
                        path.wrappedValue = url.path
                        save(url.path)
                    }
                }
                .controlSize(.small)
                if !path.wrappedValue.isEmpty {
                    Button("Automatic") { path.wrappedValue = ""; save("") }.controlSize(.small)
                }
            }
        }
    }

    // A pet file, checked; what's wrong with it, if anything, in an alert.
    private func importPet() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.message = "Choose a pet file (.json)"
        panel.prompt = "Import"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        switch PetLook.importFile(url) {
        case .success(let id):
            petLibrary = PetLook.library()
            petLook = id
        case .failure(let error):
            let alert = NSAlert()
            alert.messageText = "That pet can't be imported"
            alert.informativeText = error.problems.map { "• " + $0 }.joined(separator: "\n")
                + "\n\nGive these to the AI that made it to fix, or check it with:\n\"" + (Bundle.main.executablePath ?? "TapChat") + "\" --check-pet <file>"
            alert.runModal()
        }
    }

    // Settings in tabs, each short (it had become one long list): General,
    // Appearance, Chat, Pet, Privacy and Advanced. The last tab shown opens again.
    @AppStorage("settingsTab") private var tab = "general"
    private static let tabs: [(id: String, title: String, icon: String)] = [
        ("general", "General", "gearshape"), ("appearance", "Appearance", "paintbrush"),
        ("chat", "Chat", "bubble.left.and.text.bubble.right"), ("pet", "Pet", "pawprint"),
        ("privacy", "Privacy", "hand.raised"),
        ("advanced", "Advanced", "wrench.and.screwdriver"),
    ]

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 2) {
                ForEach(Self.tabs, id: \.id) { item in
                    let selected = tab == item.id
                    Button { tab = item.id } label: {
                        VStack(spacing: 2) {
                            Image(systemName: item.icon).font(.system(size: 13))
                            Text(item.title).font(.system(size: 10, weight: selected ? .semibold : .medium))
                        }
                        .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                        .frame(width: 70, height: 36)
                        .background(RoundedRectangle(cornerRadius: 7)
                            .fill(Color.primary.opacity(selected ? 0.08 : 0)))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity)
            .background(Color(nsColor: .windowBackgroundColor))
            Divider()
            switch tab {
            case "appearance": appearanceTab
            case "chat": chatTab
            case "pet": petTab
            case "privacy": privacyTab
            case "advanced": advanced
            default: general
            }
        }
        .onChange(of: tab) { onPetTabChange() }
        .onReceive(NotificationCenter.default.publisher(for: PetLook.changed)) { _ in
            let next = PetLook.current
            petSwitch?.cancel()
            guard next != previewLook else {
                petFarewell = nil
                return
            }
            let departure = petFarewell ?? Date()
            petFarewell = departure
            petSwitch = Task { @MainActor in
                try? await Task.sleep(for: .seconds(max(0, 0.65 + departure.timeIntervalSinceNow)))
                guard !Task.isCancelled else { return }
                previewLook = next
                petFarewell = nil
                petReaction = .init(.welcome)
            }
        }
        .sheet(isPresented: $showMemories) { MemoriesSheet() }
        .sheet(isPresented: $creatingPet) { CreatePetSheet() }
        .sheet(item: $petEditor) { editor in
            PetCustomizeSheet(from: editor.from, creating: editor.creating) { id in
                petLibrary = PetLook.library()
                // Saved over the one in use: shown again (the pet notices).
                if petLook == id { PetLook.selected = id } else { petLook = id }
            }
        }
        // Always at the bottom, under the scrolling settings.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                Divider()
                HStack {
                    Text("TapChat runs in the background so the shortcut always works.")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                    Spacer()
                    Button("Quit TapChat") { NSApp.terminate(nil) }
                }
                .padding(.horizontal, 20).padding(.vertical, 12)
            }
            // Solid: the settings scrolling under it don't show through.
            .background(Color(nsColor: .windowBackgroundColor))
        }
        // Hidden for a while: opening Settings brings the pet back (whichever tab is shown).
        .onAppear { petOn = Settings.pet; if petOn { onSettingsShown(); petLibrary = PetLook.library() } }
        // A fixed height: each tab scrolls instead of growing past the screen.
        .frame(width: 500, height: 560)
    }

    // MARK: Tabs

    private var general: some View {
        Form {
            Section("Shortcuts") {
                LabeledContent("Open TapChat") {
                    ShortcutRecorder(kind: .open) { onHotkeyChange() }
                }
                ForEach([ShortcutKind.newChat, .temporaryChat, .sideChat, .history], id: \.self) { kind in
                    LabeledContent(kind.title) { ShortcutRecorder(kind: kind) { onHotkeyChange() } }
                }
                if let problem = model.hotkeyProblem {
                    Text(problem).font(.caption).foregroundStyle(.orange)
                }
            }
            Section("Window") {
                Picker("Open a new chat after", selection: $newChatAfter) {
                    Text("Never (keep the last chat)").tag(0)
                    Text("10 minutes").tag(10)
                    Text("1 hour").tag(60)
                    Text("8 hours").tag(480)
                }
                .onChange(of: newChatAfter) { Settings.newChatAfter = newChatAfter }
                Toggle("Open at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) {
                        do {
                            if launchAtLogin { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                        } catch {
                            launchAtLogin = SMAppService.mainApp.status == .enabled
                        }
                        loginStatus = SMAppService.mainApp.status
                    }
                if loginStatus == .requiresApproval {
                    HStack {
                        Text("macOS needs your OK in Login Items.").font(.caption).foregroundStyle(.orange)
                        Button("Open Login Items") { SMAppService.openSystemSettingsLoginItems() }.controlSize(.small)
                    }
                }
                Toggle("Show in Dock", isOn: $showInDock)
                    .onChange(of: showInDock) { onDockChange(showInDock) }
                Toggle("Show in menu bar", isOn: $showMenuBarIcon)
                    .onChange(of: showMenuBarIcon) { onMenuBarChange(showMenuBarIcon) }
                if !showMenuBarIcon {
                    Text("To open Settings, hold Option (\(Image(systemName: "option"))) in the model menu.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            UpdateSettings()
        }
        .formStyle(.grouped)
    }

    private var appearanceTab: some View {
        Form {
            Section("Mode") {
                Picker("Appearance", selection: $appearance) {
                    ForEach(AppAppearance.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .onChange(of: appearance) { Settings.appearance = appearance; appearance.apply() }
            }
            Section("Feel") {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Show navigation dots")
                        Text("Dots that appear on the right of long chats to navigate between prompts.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Toggle("Show navigation dots", isOn: $questionRail).labelsHidden().toggleStyle(.switch)
                }
                .onChange(of: questionRail) { Settings.questionRail = questionRail; model.questionRail = questionRail }
                if questionRail {
                    // A sub-option of the dots: set in under them.
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Summarize long prompts")
                            Text("Hovering a dot shows a short summary instead of the whole prompt.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        .padding(.leading, 18)
                        Spacer()
                        Toggle("Summarize long prompts", isOn: $questionSummaries).labelsHidden().toggleStyle(.switch)
                    }
                    .onChange(of: questionSummaries) { Settings.questionSummaries = questionSummaries; model.questionSummaries = questionSummaries }
                }
                Toggle("Haptic feedback while answering", isOn: $haptics)
                    .onChange(of: haptics) { Settings.haptics = haptics }
                if haptics {
                    // A sub-option of haptics: set in under it.
                    HStack(spacing: 8) {
                        Text("Intensity").padding(.leading, 18)
                        Spacer()
                        // A fixed width the row can't squeeze, labels close to its ends.
                        HStack(spacing: 6) {
                            Text("Light").font(.caption).foregroundStyle(.secondary)
                            Slider(value: $hapticLevel, in: 0...2, step: 1).labelsHidden().frame(width: 110)
                            Text("Strong").font(.caption).foregroundStyle(.secondary)
                        }
                        .fixedSize()
                    }
                    .onChange(of: hapticLevel) { Settings.hapticStrength = HapticStrength(rawValue: Int(hapticLevel)) ?? .medium }
                }
            }
            ChatBackgroundSettings()
            ChatColorSettings()
        }
        .formStyle(.grouped)
    }

    private var chatTab: some View {
        Form {
            Section("Reasoning") {
                Toggle("Show Extra High, Max and Ultra reasoning", isOn: $extraEfforts)
                    .onChange(of: extraEfforts) { Settings.showExtraEfforts = extraEfforts; model.warmUp() }
                Toggle("Show Fast speed in the reasoning menu", isOn: $showSpeed)
                    .onChange(of: showSpeed) { Settings.showSpeed = showSpeed; model.warmUp() }
            }
            Section("Side chats") {
                Toggle(isOn: $sideKnowsMain) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Share main chat context with side chats")
                        Text("Questions in side chats are answered with the main chat in mind.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .onChange(of: sideKnowsMain) { Settings.sideKnowsMain = sideKnowsMain }
            }
            // Both connected: what happens when one runs out. One: its usage,
            // and connecting the other.
            let shown = [Provider.claude, .codex].filter { model.connected?.contains($0) == true }
            Section(shown.count == 2 ? "When a provider hits its usage limit" : "Usage") {
                if shown.count == 2 {
                    Toggle("Switch to the other provider automatically", isOn: $autoFallback)
                        .onChange(of: autoFallback) { Settings.autoFallback = autoFallback }
                    Picker("Claude is out: use", selection: $fallbackCodex) {
                        Text("Last used").tag(lastUsedModel)
                        Divider()
                        ForEach(model.models.filter { $0.provider == .codex }) { Text($0.name).tag($0.value) }
                        if fallbackCodex != lastUsedModel, !model.models.contains(where: { $0.value == fallbackCodex }) { Text(ModelCatalog.shared.title(fallbackCodex)).tag(fallbackCodex) }
                    }
                    .onChange(of: fallbackCodex) { Settings.fallbackCodex = fallbackCodex }
                    Picker("Codex is out: use", selection: $fallbackClaude) {
                        Text("Last used").tag(lastUsedModel)
                        Divider()
                        ForEach(model.models.filter { $0.provider == .claude }) { Text($0.name).tag($0.value) }
                        if fallbackClaude != lastUsedModel, !model.models.contains(where: { $0.value == fallbackClaude }) { Text(ModelCatalog.shared.title(fallbackClaude)).tag(fallbackClaude) }
                    }
                    .onChange(of: fallbackClaude) { Settings.fallbackClaude = fallbackClaude }
                }
                ForEach(shown, id: \.self) { p in
                    // Plain text, not a control: nothing to click.
                    HStack {
                        Text("\(p.name) usage")
                        Spacer()
                        Text(usageText(p))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .allowsHitTesting(false)
                }
                if shown.count == 1, let missing = [Provider.claude, .codex].first(where: { !shown.contains($0) }) {
                    HStack {
                        Text("Switch to \(missing.name) when \(shown[0].name) runs out").foregroundStyle(.secondary)
                        Spacer()
                        Button("Connect \(missing.name)…", action: onSetup)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private var privacyTab: some View {
        Form {
            Section {
                Picker("File editing", selection: Binding(get: { fileEditing }, set: { enabled in
                    if enabled { confirmEditing = true }
                    else { fileEditing = false; model.setEditing(false) }
                })) {
                    Text("Off").tag(false)
                    Text("All Chats").tag(true)
                }
                .pickerStyle(.segmented)
                .alert("Enable editing in all chats?", isPresented: $confirmEditing) {
                    Button("Cancel", role: .cancel) {}
                    Button("Enable for All Chats") {
                        fileEditing = true
                        model.setEditing(true)
                    }
                } message: {
                    Text("Providers can run commands and change files in their workspace without asking. Review requests for wider access carefully. Changes may be permanent.")
                }
            } footer: {
                Text(fileEditing ? "All chats, including side chats and future chats, can edit files." : "Chats can read attachments you add.")
            }
            Section {
                Toggle("Use saved preferences", isOn: $memoryOn)
                    .onChange(of: memoryOn) {
                        Settings.autoMemory = autoMemory
                        Settings.memory = memoryOn
                        model.memorySettingsChanged()
                    }
                if memoryOn {
                    Toggle("Learn from chats automatically", isOn: $autoMemory)
                        .onChange(of: autoMemory) {
                            Settings.autoMemory = autoMemory
                            model.memorySettingsChanged()
                        }
                }
                LabeledContent("Saved preferences") {
                    Text("\(MemoryStore.shared.items.count)").foregroundStyle(.secondary)
                    Button("Manage…") { showMemories = true }
                }
            } header: { Text("Memory") }
            Section {
                Toggle("Share time and approximate location", isOn: $shareContext)
                    .onChange(of: shareContext) { Settings.shareContext = shareContext }
            } header: { Text("Context") } footer: {
                Text("Includes your Mac’s time, time zone and region.")
            }
        }
        .formStyle(.grouped)
    }

    private var petTab: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                if petOn || departure != nil {
                    PetPreview(look: previewLook, reaction: petReaction, energy: petEnergy.factor,
                               pace: petPace.factor, active: petEditor == nil && !creatingPet, farewell: petFarewell, departure: departure)
                        .frame(width: 130, height: 108)
                        .clipped()
                        .allowsHitTesting(petOn)
                }
                VStack(alignment: .leading, spacing: 5) {
                    Text(petOn ? previewLook.name : "Desktop pet").font(.headline).lineLimit(1)

                }
                Spacer(minLength: 0)
                Toggle("Show pet", isOn: $petOn).toggleStyle(.switch).fixedSize()
                    .onChange(of: petOn) {
                        Settings.pet = petOn
                        onPetChange(petOn)
                        if petOn {
                            departure = nil
                            petLibrary = PetLook.library()
                            petReaction = .init(reduceMotion ? .welcome : .enter)
                        } else if !reduceMotion {
                            departure = Date()
                        }
                    }
            }
            .padding(.horizontal, 20)
            .frame(minHeight: 108)
            .task(id: departure) {
                guard let start = departure else { return }
                do { try await Task.sleep(for: .seconds(max(0, 1.15 + start.timeIntervalSinceNow))) }
                catch { return }
                if departure == start { departure = nil }
            }
            .background(Color(nsColor: .windowBackgroundColor))
            Divider()
            if petOn {
                Form {
                    Section {
                        HStack(spacing: 8) {
                            Picker("Pet design", selection: $petLook) {
                                Text("Sprout (default)").tag("")
                                ForEach(petLibrary, id: \.id) { Text($0.name).tag($0.id) }
                            }
                            .onChange(of: petLook) { PetLook.selected = petLook }
                            Button("Customize…") { petEditor = PetEditor(from: petLook) }
                            if !petLook.isEmpty {
                                Button(role: .destructive) { deletingDesign = true } label: {
                                    Image(systemName: "trash")
                                }
                                .help("Delete this design…")
                                .accessibilityLabel("Delete pet design")
                            }
                        }
                        .alert("Delete “\(petLibrary.first { $0.id == petLook }?.name ?? "this design")”?", isPresented: $deletingDesign) {
                            Button("Delete Design", role: .destructive) {
                                do {
                                    try PetLook.remove(petLook)
                                    petLook = ""
                                    petLibrary = PetLook.library()
                                } catch { designError = true }
                            }
                            Button("Cancel", role: .cancel) {}
                        } message: {
                            Text("This moves the saved design to the Trash and switches back to Sprout.")
                        }
                        .alert("Couldn’t move the design to the Trash", isPresented: $designError) {
                            Button("OK") {}
                        }
                        LabeledContent("Add a design") {
                            Button("Import…") { importPet() }
                            Menu("Create…") {
                                Button("Design a Pet…") { petEditor = PetEditor(from: "", creating: true) }
                                Button("Create with AI…") { creatingPet = true }
                            }.fixedSize()
                        }
                    }
                Section("Behavior") {
                    Picker("Activity frequency", selection: $petPace) {
                        ForEach(PetPace.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .onChange(of: petPace) { old, new in
                        PetPace.current = new
                        petReaction = .init(new.factor > old.factor ? .perk : .settle)
                    }
                    Picker("Movement", selection: $petMovement) {
                        ForEach(PetMovement.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .onChange(of: petMovement) { old, new in
                        PetMovement.current = new
                        petReaction = .init(new.radius > old.radius ? .perk : .settle)
                    }
                    Picker("Liveliness", selection: $petEnergy) {
                        ForEach(PetEnergy.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .onChange(of: petEnergy) { old, new in
                        PetEnergy.current = new
                        petReaction = .init(new.factor > old.factor ? .perk : .settle)
                    }
                }
                }
                .formStyle(.grouped)
            } else {
                Spacer()
            }
        }
        .onAppear {
            petOn = Settings.pet
            petLook = PetLook.selected
            previewLook = PetLook.current
            petReaction = .init(.welcome)
            petLibrary = PetLook.library()
        }
    }

    private var advanced: some View {
        Form {
            Section("Command-line tools") {
                // Only for connected providers (the other is connected through setup).
                if model.connected?.contains(.claude) ?? true {
                    toolRow("Claude", path: $claudePath, found: ClaudeRunner.shared.binary) { Settings.claudePath = $0 }
                }
                if model.connected?.contains(.codex) ?? true {
                    toolRow("Codex", path: $codexPath, found: CodexRunner.shared.binary) { Settings.codexPath = $0 }
                }
                HStack {
                    Button("Set Up…", action: onSetup).fixedSize()
                    Button(refreshingModels ? "Checking…" : "Refresh Models") {
                        model.checkConnected()
                        refreshingModels = true
                        modelRefreshStatus = nil
                        ModelCatalog.shared.refresh { providers in
                            refreshingModels = false
                            modelRefreshStatus = providers.isEmpty ? "Couldn’t refresh models."
                                : "Refreshed " + providers.map(\.name).joined(separator: " and ") + " models."
                        }
                    }
                    .fixedSize()
                    .disabled(refreshingModels)
                    Spacer()
                    Button("Check for Updates") {
                        checkingTools = true
                        toolsStatus = ["Checking…"]
                        ToolUpdates.update(force: true, progress: { toolsStatus = [$0] },
                                           report: { toolsStatus = $0; checkingTools = false })
                    }
                    .fixedSize()
                    .disabled(checkingTools)
                }
                if refreshingModels || modelRefreshStatus != nil {
                    HStack(spacing: 6) {
                        Spacer()
                        if refreshingModels { ProgressView().controlSize(.mini) }
                        Text(modelRefreshStatus ?? "Checking models…")
                    }
                    .font(.caption).foregroundStyle(.secondary)
                }
                // What the check is doing, then what it did (stays until Settings closes).
                if !toolsStatus.isEmpty {
                    HStack(alignment: .top, spacing: 6) {
                        if checkingTools { ProgressView().controlSize(.mini) }
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(toolsStatus, id: \.self) { Text($0) }
                        }
                    }
                    .font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("Other") {
                // Plain rows (not LabeledContent or a labelled Toggle, which line
                // the control up with the first line): the control centred on both lines.
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Onboarding")
                        Text("Go through setup and the introduction again.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Replay Onboarding", action: onOnboarding)
                }
            }
        }
        .formStyle(.grouped)
    }
}

// Settings → Edit…: what TapChat remembers, each line removable.
struct MemoriesSheet: View {
    @Environment(\.dismiss) private var dismiss
    private var memory: MemoryStore { MemoryStore.shared }
    @State private var draft = ""
    @State private var original: String?
    @State private var clear = false
    @FocusState private var focused: Bool

    private var valid: Bool {
        guard let note = MemoryStore.cleaned(draft) else { return false }
        return !memory.items.contains(note) && (original != nil || memory.items.count < MemoryStore.maxItems)
    }

    private func reset() { draft = ""; original = nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Saved preferences").font(.headline)
            Text(memory.enabled ? "These preferences are included in your prompts. Avoid sensitive details." :
                 "Memory is off. You can still manage the notes saved on this Mac.")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                TextField("For example, use metric units", text: $draft, axis: .vertical)
                    .lineLimit(1...3).textFieldStyle(.roundedBorder).focused($focused)
                if original != nil || !draft.isEmpty { Button("Cancel") { reset() } }
                Button(original == nil ? "Add" : "Save") {
                    if memory.saveNote(draft, replacing: original) { reset() }
                }.disabled(!valid)
            }
            if draft.count > 300 {
                Text("Use 300 characters or fewer.").font(.caption).foregroundStyle(.secondary)
            } else if original == nil && memory.items.count >= MemoryStore.maxItems {
                Text("Remove a preference to add another.").font(.caption).foregroundStyle(.secondary)
            } else if let note = MemoryStore.cleaned(draft), note != original, memory.items.contains(note) {
                Text("Already saved.").font(.caption).foregroundStyle(.secondary)
            }
            List {
                ForEach(memory.items, id: \.self) { item in
                    HStack(alignment: .firstTextBaseline) {
                        Text(item).textSelection(.enabled)
                        Spacer()
                        Button { original = item; draft = item; focused = true } label: {
                            Image(systemName: "pencil")
                        }.help("Edit preference").accessibilityLabel("Edit preference")
                        Button { memory.remove(item); if original == item { reset() } } label: {
                            Image(systemName: "trash")
                        }.help("Forget preference").accessibilityLabel("Forget preference")
                    }.buttonStyle(.borderless).padding(.vertical, 4)
                }
            }
            .listStyle(.bordered(alternatesRowBackgrounds: false))
            .overlay {
                if memory.items.isEmpty { Text("No saved preferences").foregroundStyle(.secondary) }
            }
            HStack {
                Button("Clear All…") { clear = true }.disabled(memory.items.isEmpty)
                    .alert("Forget all saved preferences?", isPresented: $clear) {
                        Button("Clear All", role: .destructive) { memory.clear(); reset() }
                        Button("Cancel", role: .cancel) {}
                    } message: { Text("This leaves your chats intact.") }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction).disabled(!draft.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 448, height: 370)
    }
}

// Create Pet with AI: describe the pet, copy a prompt that makes it, then
// import the file the AI gives back.
struct CreatePetSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var description = ""
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Create Pet with AI").font(.headline)
            Text("Describe your pet: what it is, its colors, what's on its head, and how it talks.")
                .font(.callout).foregroundStyle(.secondary)
            TextEditor(text: $description)
                .font(.body)
                .frame(height: 110)
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
                .overlay(alignment: .topLeading) {
                    if description.isEmpty {
                        Text("A sleepy blue cloud with a little rainbow, who talks softly…")
                            .foregroundStyle(.tertiary).padding(.horizontal, 11).padding(.vertical, 6)
                            .allowsHitTesting(false)
                    }
                }
            VStack(alignment: .leading, spacing: 4) {
                Text("1. Copy the prompt and paste it into Claude, ChatGPT or another AI.")
                Text("2. Save the .json file it gives you.")
                Text("3. Click + → Import Pet File… and choose it.")
            }
            .font(.callout).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(copied ? "Copied" : "Copy Prompt") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(PetLook.prompt(describing: description), forType: .string)
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { dismiss() }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 420)
    }
}
