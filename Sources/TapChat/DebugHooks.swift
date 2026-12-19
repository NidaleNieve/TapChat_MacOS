import AppKit
import ServiceManagement
import SwiftUI

// Only with `--debug-hooks` at launch: lets a script drive the window and
// save a picture of it, for testing layout without Screen Recording access.
//   notification "local.tapchat.debug", object: "show" | "hide" | "new" |
//   "history" | "send:<text>" | "type:<text>" | "snap:<path.png>" | "edit-last" | "fork-last"
enum DebugHooks {
    static func install(_ delegate: AppDelegate) {
        guard CommandLine.arguments.contains("--debug-hooks") else { return }
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("local.tapchat.debug"), object: nil, queue: .main
        ) { note in
            guard let command = note.object as? String else { return }
            let model = delegate.model
            let (verb, arg) = command.firstIndex(of: ":").map {
                (String(command[..<$0]), String(command[command.index(after: $0)...]))
            } ?? (command, "")
            switch verb {
            case "show": delegate.panel.show()
            case "hide": delegate.panel.hide()
            case "toggle": delegate.panel.toggle()
            case "toggle-history": delegate.panel.toggleHistory()
            case "open-first": if let first = model.history.first { model.open(first.id) }
            case "open": if let id = UUID(uuidString: arg) { model.open(id) }
            case "attach": model.attach(urls: arg.split(separator: "|").map { URL(fileURLWithPath: String($0)) })
            case "quit": NSApp.terminate(nil)
            case "new": model.newChat()
            case "temp": model.newChat(temporary: true)
            case "history": model.toggleHistory()
            case "type": model.draft = arg
            case "send": model.draft = arg; model.send()
            case "model": model.select(model: arg)
            case "edit-last": model.editLast()
            case "fork-last": if let m = model.chat.messages.last { model.fork(at: m.id) }
            case "snap": snapshot(delegate.panel.panel, to: arg)
            // The pet: "pet:act:<kind>" | "pet:screens" | "pet:wake"; its state; a picture of it.
            case "pet": delegate.pet?.debug(arg)
            case "pet-state": try? (delegate.pet?.debugState ?? "no pet").write(toFile: arg, atomically: true, encoding: .utf8)
            case "pet-snap": if let w = delegate.pet?.window { snapshot(w, to: arg) }
            case "appearance": Settings.appearance = AppAppearance(rawValue: arg) ?? .system; Settings.appearance.apply()
            // Chat colors: "color=blue", "solid=1", "code=0", "text=1".
            case "style":
                let kv = arg.split(separator: "=").map(String.init)
                guard kv.count == 2 else { break }
                switch kv[0] {
                case "color": ChatStyle.shared.color = ChatColor(rawValue: kv[1]) ?? .gray
                case "solid": ChatStyle.shared.solid = kv[1] == "1"
                case "code": ChatStyle.shared.codeColors = kv[1] == "1"
                case "text": ChatStyle.shared.colorfulText = kv[1] == "1"
                case "bg": ChatStyle.shared.background = ChatBackground(rawValue: kv[1]) ?? .standard
                case "contrast": ChatStyle.shared.moreContrast = kv[1] == "1"
                default: break
                }
            // The side chat: opened and asked "<text>"; its model; its state.
            case "side-send":
                delegate.openSideChat("")
                if let m = delegate.side?.model { m.draft = arg; m.send() }
            case "snap-side": if let w = delegate.side?.panel { snapshot(w, to: arg) }
            case "side-model": delegate.side?.model.select(model: arg)
            case "side-knows": delegate.side?.model.knowsMain = arg == "1"
            case "side-state":
                let m = delegate.side?.model
                let s = "messages=\(m?.chat.messages.count ?? -1) running=\(m?.isRunning ?? false) knowsMain=\(m?.knowsMain ?? false) temporary=\(m?.chat.isTemporary ?? false) last=\(m?.chat.messages.last.map { "\($0.role): \($0.text.prefix(300)) err=\($0.error ?? "-")" } ?? "-")"
                try? s.write(toFile: arg, atomically: true, encoding: .utf8)
            case "settings-probe":
                guard let w = delegate.settingsWindow else { break }
                func walk(_ v: NSView, _ d: Int) -> String {
                    let name = String(describing: type(of: v))
                    let extra = (v as? NSSegmentedControl).map { c in " segments=" + (0..<c.segmentCount).map { c.label(forSegment: $0) ?? "?" }.joined(separator: ",") } ?? ""
                    return String(repeating: " ", count: d) + name + " \(Int(v.frame.width))x\(Int(v.frame.height))" + extra + "\n" + (d < 9 ? v.subviews.map { walk($0, d + 1) }.joined() : "")
                }
                var r = "toolbar=\(w.toolbar?.items.map { "\($0.label)" } ?? []) style=\(w.toolbarStyle.rawValue)\n"
                if let frame = w.contentView?.superview { r += walk(frame, 0) }
                try? r.write(toFile: arg, atomically: true, encoding: .utf8)
            case "settings-tab": UserDefaults.standard.set(arg, forKey: "settingsTab")
            case "offline": Connectivity.debugOffline = arg == "on" ? true : arg == "off" ? false : nil
            case "pet-talk": PetTalk.current = PetTalk(rawValue: arg) ?? .normal
            // Customize: the sheet in an invisible window, pictured ("snap-customize:<png>"),
            // and a pet made the way it saves one, saved, checked and picked ("customize-save:<report>").
            case "snap-customize":
                let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 480), styleMask: [.titled], backing: .buffered, defer: false)
                w.alphaValue = 0
                w.ignoresMouseEvents = true
                w.isReleasedWhenClosed = false
                w.appearance = NSAppearance(named: .aqua)
                w.contentViewController = NSHostingController(rootView: PetCustomizeSheet(from: PetLook.selected).background(Color(nsColor: .windowBackgroundColor)))
                w.orderFrontRegardless()
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { snapshot(w, to: arg); w.close() }
            case "customize-save":
                let file = PetCustomizeSheet.makeFile(base: PetLook.file(PetLook.selected), name: "Test Mint", colors: PetLook.defaultColors,
                                                      body: NSColor(srgbRed: 0.56, green: 0.87, blue: 0.75, alpha: 1), top: .white,
                                                      eyes: NSColor(srgbRed: 0.1, green: 0.2, blue: 0.3, alpha: 1), cheekColor: .systemPink,
                                                      width: 1.1, height: 0.9, belly: false, shine: true, topKind: "catEars", eyeStyle: "big",
                                                      cheeks: true, activity: 2)
                let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
                var report = ""
                switch PetLook.save(try! enc.encode(file), over: PetLook.selected.isEmpty ? nil : PetLook.selected) {
                case .success(let id):
                    PetLook.selected = id
                    let l = PetLook.current
                    report = "saved=\(id) name=\(l.name) top=\(l.top) eyes=\(l.eyes) width=\(l.width) activity=\(l.activity) belly=\(l.belly) colors=\(l.colors.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ",")) lines=\(l.lines.count) library=\(PetLook.library().map(\.name))"
                case .failure(let e): report = "failed: \(e.problems)"
                }
                try? report.write(toFile: arg, atomically: true, encoding: .utf8)
            // An approval waiting (or none): "on" | "off".
            case "fake-approval":
                model.approval = arg == "on" ? Approval(kind: .edit, title: "Edit notes.txt", detail: "~/notes.txt", respond: { _ in }) : nil
            case "bench-mem":
                var r: [String: Any] = [:]
                r["footprintMB"] = Bench.footprintMB()
                r["cpuSeconds"] = Bench.cpuSeconds()
                Bench.write(r, to: arg)
            // For looking at a long chat: saves one with <n> exchanges (open it
            // with open-first), and deletes the open chat.
            case "make-chat": ChatStore.shared.save(Bench.chat(exchanges: Int(arg) ?? 50)); model.history = ChatStore.shared.index
            case "delete-open": model.delete(model.chat.id)
            // A short, neutral chat for screenshots.
            case "make-demo-chat":
                var c = Chat()
                c.title = "Packing for a weekend hike"
                c.messages = [Message(role: .user, text: "What should I pack for a two-day hike in autumn?"),
                              Message(role: .assistant, text: """
                    Pack light, but plan for **cold mornings** and rain.

                    - **Layers:** a base layer, a fleece and a waterproof shell
                    - **Food:** two lunches, snacks, and a hot dinner
                    - **Water:** 2 litres, plus a filter
                    - **Safety:** headlamp, map, small first-aid kit

                    Check the forecast the night before and tell someone your route.
                    """, model: "sonnet", durationMs: 2800)]
                ChatStore.shared.save(c)
                model.history = ChatStore.shared.index
            // A chat with code, headings, links and a quote, for looking at colors.
            case "make-code-chat":
                var c = Chat()
                c.title = "Sorting a list"
                c.messages = [Message(role: .user, text: "How do I sort a list of names in Python, ignoring case?"),
                              Message(role: .assistant, text: """
                    ## Sorting without case

                    Use `sorted()` with a **key**, so "alice" and "Bob" sort together:

                    ```python
                    # Sort names, ignoring upper and lower case
                    names = ["bob", "Alice", "carol", 42]
                    def clean(xs: list) -> list[str]:
                        return [x for x in xs if isinstance(x, str)]
                    result = sorted(clean(names), key=str.lower, reverse=False)
                    print(f"Sorted {len(result)} names: {result}")
                    ```

                    > Tip: `str.casefold` handles more languages than `str.lower`.

                    In Swift it's similar:

                    ```swift
                    let names = ["bob", "Alice", "carol"]
                    let sorted = names.sorted { $0.lowercased() < $1.lowercased() } // 3 names
                    ```

                    See the [Python docs](https://docs.python.org/3/howto/sorting.html) for more.
                    """, model: "sonnet", durationMs: 2400),
                              Message(role: .user, text: "Thanks! And for numbers?"),
                              Message(role: .assistant, text: "Numbers sort as they are: `sorted([3, 1, 2])` gives `[1, 2, 3]`.", model: "sonnet")]
                ChatStore.shared.save(c)
                model.history = ChatStore.shared.index
            // A chat with a wide table, for looking at table layout.
            case "make-table-chat":
                var c = Chat()
                c.title = "Table test"
                c.messages = [Message(role: .user, text: "Compare them"),
                              Message(role: .assistant, text: """
                    **Three ways to travel**

                    | | `train()` | `flight(direct: Bool)` |
                    |---|---|---|
                    | **Time** | About five hours door to door | Two hours, plus getting to the airport |
                    | **Cost** | A flexible ticket, booked a week ahead | Cheaper early, much more the same week |
                    | **Luggage** | As much as you can carry | One cabin bag, `checked` bags cost extra |

                    After the table, a closing paragraph.
                    """, model: "sonnet")]
                ChatStore.shared.save(c)
                model.history = ChatStore.shared.index
            case "retitle": model.retitleNow()
            // What setup's sign-in check sees, raw.
            case "setup-check":
                DispatchQueue.global().async {
                    var r = ""
                    for (p, bin) in [(Provider.claude, ClaudeRunner.shared.binary), (.codex, CodexRunner.shared.binary)] {
                        let args = p == .claude ? ["auth", "status", "--json"] : ["login", "status"]
                        let out = bin.flatMap { SetupModel.run($0, args, timeout: 15) }
                        r += "\(p.name): bin=\(bin ?? "none") state=\(SetupModel.check(p)) exit=\(out?.0 ?? -1)\n\(out?.1 ?? "no output")\n---\n"
                    }
                    try? r.write(toFile: arg, atomically: true, encoding: .utf8)
                }
            // The setup window: shown, and a picture of it after its checks.
            case "snap-setup":
                delegate.showSetup()
                DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                    if let w = delegate.setupWindow?.window { snapshot(w, to: arg); w.close() }
                }
            // A quick drag to the left on the window's background, released
            // while moving: reports the window's x before, at release and after.
            case "test-flick":
                let w = delegate.panel.panel
                func views(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(views) }
                guard let mover = views(w.contentView ?? NSView()).first(where: { $0 is MoveArea.MoveView }) else { break }
                let p0 = mover.convert(NSPoint(x: mover.bounds.midX, y: mover.bounds.maxY - 6), to: nil)
                let t0 = ProcessInfo.processInfo.systemUptime
                func ev(_ type: NSEvent.EventType, _ dx: CGFloat, _ dt: Double) -> NSEvent? {
                    NSEvent.mouseEvent(with: type, location: NSPoint(x: p0.x + dx, y: p0.y), modifierFlags: [], timestamp: t0 + dt,
                                       windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
                }
                // 10 steps of 20 pt, 16 ms apart: 1,250 pt/s to the left. The
                // window moves with each, so each point is relative to where it started.
                for k in 1...10 { if let e = ev(.leftMouseDragged, -20 * CGFloat(k), 0.016 * Double(k)) { NSApp.postEvent(e, atStart: false) } }
                if let e = ev(.leftMouseUp, -200, 0.17) { NSApp.postEvent(e, atStart: false) }
                let before = w.frame.minX
                MoveArea.MoveView.simulated = true
                if let down = ev(.leftMouseDown, 0, 0) { mover.mouseDown(with: down) }
                MoveArea.MoveView.simulated = false
                let atRelease = w.frame.minX
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    try? "before=\(before) release=\(atRelease) after=\(w.frame.minX)".write(toFile: arg, atomically: true, encoding: .utf8)
                }
            // Drag-selects across the middle of the chat with synthesized mouse
            // events and reports what holds the selection.
            // "x|y|clicks|path": clicks there (a double, triple… click is that
            // many clicks), logging every scroll of the chat with who did it.
            case "click-probe":
                let parts = arg.split(separator: "|").map(String.init)
                let w = delegate.panel.panel
                guard parts.count == 4, let root = w.contentView else { break }
                func scrollViews(_ v: NSView) -> [NSScrollView] { (v as? NSScrollView).map { [$0] } ?? [] + v.subviews.flatMap(scrollViews) }
                guard let sv = scrollViews(root).max(by: { $0.documentView?.frame.height ?? 0 < $1.documentView?.frame.height ?? 0 }) else { break }
                var log = "start y=\(sv.contentView.bounds.origin.y) doc=\(sv.documentView?.frame.height ?? 0)\n"
                sv.contentView.postsBoundsChangedNotifications = true
                let token = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: sv.contentView, queue: nil) { _ in
                    log += "y=\(sv.contentView.bounds.origin.y)\n" + Thread.callStackSymbols.dropFirst(2).prefix(28).joined(separator: "\n") + "\n---\n"
                }
                let h = root.bounds.height
                let x = CGFloat(Double(parts[0]) ?? 150), y = h - CGFloat(Double(parts[1]) ?? 300)
                // Queued, so the text view's own mouse loop (from the first
                // mouse down) reads the rest as a real click sequence would.
                for c in 1...(Int(parts[2]) ?? 1) {
                    for t in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                        if let e = NSEvent.mouseEvent(with: t, location: NSPoint(x: x, y: y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                      windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: c, pressure: 1) { NSApp.postEvent(e, atStart: false) }
                    }
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                    NotificationCenter.default.removeObserver(token)
                    log += "end y=\(sv.contentView.bounds.origin.y)\n"
                    try? log.write(toFile: parts[3], atomically: true, encoding: .utf8)
                }
            case "onboarding": delegate.showOnboarding()
            case "onboarding-tried": delegate.onboarding?.shortcutUsed()
            case "snap-onboarding": if let w = delegate.onboarding?.window { snapshot(w, to: arg) }
            case "snap-confetti": if let w = ConfettiWindow.current { snapshot(w, to: arg) }
            case "connected": ProviderAccess.shared.simulate(Set(arg.split(separator: ",").compactMap { Provider(rawValue: String($0)) }))
            case "settings": delegate.showSettings()
            case "snap-settings": if let w = delegate.settingsWindow { snapshot(w, to: arg) }
            case "settings-scroll":
                func views(_ v: NSView) -> [NSScrollView] { (v as? NSScrollView).map { [$0] } ?? [] + v.subviews.flatMap(views) }
                if let root = delegate.settingsWindow?.contentView, let sv = views(root).first {
                    sv.contentView.scroll(to: NSPoint(x: 0, y: CGFloat(Double(arg) ?? 0)))
                    sv.reflectScrolledClipView(sv.contentView)
                }
            case "update-tools": ToolUpdates.update()
            case "refresh-models": ModelCatalog.shared.refresh()
            case "fast": Settings.showSpeed = true; model.fast = arg == "1"
            case "snap-setup-window": if let w = delegate.setupWindow?.window { snapshot(w, to: arg) }
            case "setup-done": delegate.setupWindow?.finish()
            case "onboarding-back": delegate.onboarding?.back()
            case "scroll-by":
                func scrollViews(_ v: NSView) -> [NSScrollView] { (v as? NSScrollView).map { [$0] } ?? [] + v.subviews.flatMap(scrollViews) }
                if let root = delegate.panel.panel.contentView,
                   let sv = scrollViews(root).max(by: { $0.documentView?.frame.height ?? 0 < $1.documentView?.frame.height ?? 0 }) {
                    sv.contentView.scroll(to: NSPoint(x: 0, y: sv.contentView.bounds.origin.y + CGFloat(Double(arg) ?? 0)))
                    sv.reflectScrolledClipView(sv.contentView)
                }
            case "probe-select":
                let w = delegate.panel.panel
                let h = w.contentView?.bounds.height ?? 400
                func ev(_ t: NSEvent.EventType, _ x: CGFloat) -> NSEvent? {
                    NSEvent.mouseEvent(with: t, location: NSPoint(x: x, y: h - (Double(arg.split(separator: "|").first ?? "190") ?? 190)), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                       windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
                }
                if let e = ev(.leftMouseDown, 90) { w.sendEvent(e) }
                for x in stride(from: 100, through: 300, by: 20) { if let e = ev(.leftMouseDragged, CGFloat(x)) { w.sendEvent(e) } }
                if let e = ev(.leftMouseUp, 300) { w.sendEvent(e) }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    var r = "firstResponder=\(w.firstResponder.map { String(describing: type(of: $0)) } ?? "none")\n"
                    var chain = w.firstResponder
                    while let c = chain { r += "  chain: \(type(of: c))\n"; chain = c.nextResponder; if r.count > 2000 { break } }
                    if let tv = w.firstResponder as? NSTextView {
                        r += "NSTextView selected: \((tv.string as NSString).substring(with: tv.selectedRange()))\n"
                    }
                    if let client = w.firstResponder as? NSTextInputClient {
                        let range = client.selectedRange()
                        r += "NSTextInputClient range=\(range)\n"
                        var actual = NSRange()
                        if range.length > 0, let s = client.attributedSubstring(forProposedRange: range, actualRange: &actual) { r += "selected text: \(s.string)\n" }
                    }
                    let sel = NSSelectorFromString("selectedText")
                    r += "responds selectedText=\(w.firstResponder?.responds(to: sel) ?? false)\n"
                    try? r.write(toFile: String(arg.split(separator: "|").last ?? ""), atomically: true, encoding: .utf8)
                }
            // Shows the import menu for a moment and reports what AppKit did with it.
            // arg: "<result path>" or "regular|<result path>" (as a Dock app).
            case "probe-import":
                let parts = arg.split(separator: "|").map(String.init)
                let out = parts.last ?? "/dev/null"
                if parts.contains("regular") { NSApp.setActivationPolicy(.regular) }
                delegate.panel.show()
                NSApp.activate(ignoringOtherApps: true)
                let window = delegate.panel.panel
                window.makeKeyAndOrderFront(nil)
                // Once active and key, as when you click +.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                    let probe = ImportAnchor.RequestView(frame: NSRect(x: 60, y: 60, width: 20, height: 20))
                    window.contentView?.addSubview(probe)
                    ImportAnchor.RequestView.asked = []
                    if parts.contains("register") { ImportAnchor.registerTypes() }
                    let menu = NSMenu()
                    menu.addItem(ImportAnchor.deviceItem())
                    var report = "policy=\(NSApp.activationPolicy().rawValue) active=\(NSApp.isActive) key=\(window.isKeyWindow)\n"
                    // Opens the device submenu with the arrow keys, as you would,
                    // so its actions (Take Photo…) get enabled or not.
                    func key(_ code: UInt16, _ ch: Int) {
                        let s = String(UnicodeScalar(ch)!)
                        if let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                    windowNumber: 0, context: nil, characters: s, charactersIgnoringModifiers: s, isARepeat: false, keyCode: code) {
                            NSApp.postEvent(e, atStart: false)
                        }
                    }
                    RunLoop.main.add(Timer(timeInterval: 0.6, repeats: false) { _ in key(125, NSDownArrowFunctionKey); key(124, NSRightArrowFunctionKey) }, forMode: .common)
                    let t = Timer(timeInterval: 1.8, repeats: false) { _ in
                        func dump(_ m: NSMenu, _ indent: String) {
                            for i in m.items {
                                report += "\(indent)\(i.isSeparatorItem ? "---" : i.title) enabled=\(i.isEnabled) id=\(i.identifier?.rawValue ?? "-")\n"
                                if let sub = i.submenu { dump(sub, indent + "  ") }
                            }
                        }
                        dump(menu, "")
                        menu.cancelTracking()
                    }
                    RunLoop.main.add(t, forMode: .common)
                    probe.present(menu)
                    let images = ImportAnchor.RequestView.asked.filter { !$0.contains("rtf") && !$0.contains("RTF") && !$0.contains("plain-text") && !$0.contains("NSString") && !$0.contains("Rich Text") }
                    report += "asked about non-text: \(images.isEmpty ? "nothing" : images.joined(separator: ", "))\n"
                    probe.removeFromSuperview()
                    try? report.write(toFile: out, atomically: true, encoding: .utf8)
                }
            // Whether the window offers to take an iPhone import (what greys the menu item out or not).
            case "check-import":
                let w = delegate.panel.panel
                let chain = (w.firstResponder?.validRequestor(forSendType: nil, returnType: .png) != nil, w.validRequestor(forSendType: nil, returnType: .png) != nil)
                try? "firstResponder=\(w.firstResponder.map { String(describing: type(of: $0)) } ?? "none") takes=\(chain.0) window takes=\(chain.1) key=\(w.isKeyWindow)".write(toFile: arg, atomically: true, encoding: .utf8)
            // A slow fake answer in the open chat: <n> seconds of waiting, then text.
            case "highlight-last":
                if let i = model.chat.messages.indices.last { model.chat.messages[i].highlights = [arg] }
            case "fake-reply":
                if let m = model.chat.messages.last { model.replies.append(ReplyNote(quote: arg, note: "test", source: m.id)) }
            case "goto-reply": if let r = model.replies.last { model.goTo(r) }
            case "fake-math":
                model.simulateAnswer(#"""
                The statement is
                \[
                \neg\exists x\,(P(x)\land Q(x)).
                \]
                Read inside out: \(P(x)\land Q(x)\) means both; and $\forall x(\neg P(x)\lor\neg Q(x))$ is the same. It costs $5 and $10.

                $$\sum_{i=1}^{n} i = \frac{n(n+1)}{2}$$
                - Roots: \(x = \frac{-b \pm \sqrt{b^2-4ac}}{2a}\)
                \[ r_1(\cos\alpha + i\sin\alpha)\cdot r_2(\cos\beta + i\sin\beta) = r_1r_2\bigl(\cos(\alpha+\beta) + i\sin(\alpha+\beta)\bigr) \]
                Unknown: \(\overbrace{a+b}\cdot 2\).
                In this expression, **\(i\) isn't 4**. Then add them: \(60+36+4=\boxed{100}\).
                \[
                \binom{6}{4}=\frac{6!}{4!\,2!}=\dfrac{6\cdot5}{2\cdot1}=\boxed{15}.
                \]
                """#, chunk: 6, every: 0.016, likeSend: true) {}
            // A failed answer, through the real error path: "usage", "signin",
            // "missing", "offline", "stopped" or anything else (a plain error).
            case "fake-error":
                let kind: RunError.Kind = switch arg {
                case "usage": .usageLimit
                case "signin": .notLoggedIn
                case "missing": .notInstalled
                case "stopped": .cancelled
                default: .other
                }
                let message = switch arg {
                case "offline": "API Error: getaddrinfo ENOTFOUND api.anthropic.com"
                case "missing": "Claude Code CLI not found. Install it, or set its path in Settings."
                case "stopped": "Stopped."
                default: "Something went wrong (test)."
                }
                model.simulateAnswer("", chunk: 1, every: 0.6, likeSend: true, error: RunError(kind: kind, message: message)) {}
            case "fake-answer": model.simulateAnswer("Here is a short **fake** answer, streamed in.", chunk: 4, every: Double(arg) ?? 3) {}
            // Like sending a question: a long answer streams in over a few seconds.
            case "fake-send": model.simulateAnswer(Bench.answer(3) + "\n\n" + Bench.answer(5), chunk: 6, every: 0.04, likeSend: true) {}
            case "bench-chat": benchChat(delegate, arg)
            case "bench-stream": benchStream(delegate, arg)
            // One long code block streamed in: "<chars>|<out.json>".
            case "bench-code":
                let parts = arg.split(separator: "|", maxSplits: 1).map(String.init)
                let chars = Int(parts[0]) ?? 12000, out = parts.count > 1 ? parts[1] : "/dev/null"
                var code = ""
                var k = 0
                while code.count < chars {
                    code += "def step_\(k)(items: list[str], limit=\(k * 3)) -> dict:\n    # keep the first few, counted\n    seen = {\"name\": 'x', \"n\": \(k)}\n    for i, item in enumerate(items):\n        if i > limit: break\n        seen[item] = len(item) + 0x1F\n    return seen\n\n"
                    k += 1
                }
                let text = "Here it is:\n\n```python\n" + code + "```\n"
                let model = delegate.model, window = delegate.panel.panel
                delegate.panel.show()
                model.newChat(temporary: true)
                Bench.settle(window)
                let cpu0 = Bench.cpuSeconds(), t0 = DispatchTime.now().uptimeNanoseconds
                model.simulateAnswer(text, chunk: 25, every: 0.025) {
                    let wall: Double = Bench.ms(t0) / 1000
                    let cpu: Double = Bench.cpuSeconds() - cpu0
                    model.newChat()
                    Bench.write(["chars": text.count, "wallSeconds": wall, "cpuSeconds": cpu], to: out)
                }
            case "bench-attach": benchAttach(delegate, arg)
            case "search":
                let parts = arg.split(separator: "|", maxSplits: 1).map(String.init)
                let out = ChatStore.shared.search(parts.count > 1 ? parts[1] : "").map { "\($0.summary.title) — \($0.snippet ?? "(title)")" }
                try? out.joined(separator: "\n").write(toFile: parts[0], atomically: true, encoding: .utf8)
            case "state":
                let s = "layout=\(model.layout) messages=\(model.chat.messages.count) running=\(model.isRunning) temp=\(model.chat.isTemporary) frame=\(delegate.panel.panel.frame) glass=\(model.glassHeight) canvas=\(model.canvasHeight) through=\(delegate.panel.panel.ignoresMouseEvents) effort=\(model.effort) reveal=\(model.revealId != nil) bar=\(model.barHeight) focus=\(delegate.panel.panel.firstResponder.map { String(describing: type(of: $0)) } ?? "none") login=\(SMAppService.mainApp.status.rawValue) visible=\(delegate.panel.panel.isVisible) history=\(model.showingHistory) draft=\(model.draft.debugDescription) editing=\(model.edits.count) chat=\(model.chat.id.uuidString.prefix(8)) hotkeyProblem=\(model.hotkeyProblem ?? "none") banner=\(model.banner ?? "-") warns=\(model.bannerWarns) attachments=\(model.draftAttachments.map { "\($0.kind):\($0.path)" }) historyCount=\(model.history.count) status=\(model.status ?? "-") last=\(model.chat.messages.last.map { "\($0.role):\($0.text.prefix(80)) err=\($0.error ?? "-")" } ?? "-")"
                try? s.write(toFile: arg, atomically: true, encoding: .utf8)
            default: break
            }
        }
    }

    static func snapshot(_ window: NSWindow, to path: String) {
        guard let view = window.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }

    // MARK: Benchmarks (scripts/bench.sh)

    private static func parse(_ arg: String) -> (Int, String) {
        let parts = arg.split(separator: "|", maxSplits: 1).map(String.init)
        return (Int(parts[0]) ?? 0, parts.count > 1 ? parts[1] : "/dev/null")
    }

    // Opening a long saved chat from History (cold, then warm), then
    // scrolling through it very fast.
    static func benchChat(_ d: AppDelegate, _ arg: String) {
        let (n, out) = parse(arg)
        let model = d.model, window = d.panel.panel
        d.panel.show()
        model.newChat()
        Bench.settle(window)
        let chat = Bench.chat(exchanges: n)
        ChatStore.shared.save(chat)
        // Clicking it in History: from the click to the chat's first frame.
        // The first time, nothing about it is in memory yet.
        var opens: [Double] = []
        for _ in 0..<6 {
            model.newChat()
            model.toggleHistory()
            Bench.settle(window, seconds: 0.6)
            let t = DispatchTime.now().uptimeNanoseconds
            model.open(chat.id)
            Bench.render(window)
            opens.append(Bench.ms(t))
        }
        Bench.settle(window, seconds: 0.6)
        // A frame with nothing changed: the floor under every timing here.
        var idle: [Double] = []
        for _ in 0..<20 {
            let t = DispatchTime.now().uptimeNanoseconds
            window.contentView?.needsDisplay = true
            Bench.render(window)
            idle.append(Bench.ms(t))
        }
        // A fast fling to the top and back: the scroll view moves 600 pt per
        // frame (about 36,000 pt/s at 60 Hz), so rows keep coming into view.
        var steps: [Double] = []
        if let scroll = Bench.chatScrollView(in: window) {
            let height = scroll.documentView?.frame.height ?? 0
            let visible = scroll.contentView.bounds.height
            let flipped = scroll.documentView?.isFlipped ?? true
            let bottom = max(0, height - visible)
            // Top-to-bottom offsets in the document's own coordinates.
            func y(_ fromTop: CGFloat) -> CGFloat { flipped ? fromTop : bottom - fromTop }
            let up: [CGFloat] = Array(stride(from: bottom, through: 0, by: -600)) + [0]
            let down: [CGFloat] = Array(stride(from: 0, through: bottom, by: 600)) + [bottom]
            for offset in up + down {
                let t = DispatchTime.now().uptimeNanoseconds
                scroll.contentView.scroll(to: NSPoint(x: 0, y: y(offset)))
                scroll.reflectScrolledClipView(scroll.contentView)
                Bench.render(window)
                steps.append(Bench.ms(t))
            }
        }
        let mem: Double = Bench.footprintMB()
        model.delete(chat.id)
        model.newChat()
        Bench.render(window)
        var r: [String: Any] = [:]
        r["messages"] = n * 2
        r["openColdMs"] = opens[0]
        r["openWarm"] = Bench.stats(Array(opens.dropFirst()))
        r["idleFrameMs"] = Bench.stats(idle)
        r["scrollStepMs"] = Bench.stats(steps)
        r["footprintWithChatMB"] = mem
        Bench.write(r, to: out)
    }

    // A long answer streamed in (no CLI): CPU used by TapChat while it appears.
    // arg: "<chars>|<result.json>", or "<chars>x<exchanges>|<result.json>" to
    // stream at the end of a chat that already has that many exchanges.
    static func benchStream(_ d: AppDelegate, _ arg: String) {
        let (spec, out) = { () -> (String, String) in
            let parts = arg.split(separator: "|", maxSplits: 1).map(String.init)
            return (parts[0], parts.count > 1 ? parts[1] : "/dev/null")
        }()
        let numbers = spec.split(separator: "x").compactMap { Int($0) }
        let chars = numbers.first ?? 0, earlier = numbers.count > 1 ? numbers[1] : 0
        let model = d.model, window = d.panel.panel
        d.panel.show()
        model.newChat(temporary: true)
        if earlier > 0 { model.chat.messages = Bench.chat(exchanges: earlier).messages }
        Bench.settle(window)
        var text = ""
        var i = 0
        while text.count < chars { text += Bench.answer(i) + "\n\n"; i += 1 }
        let cpu0 = Bench.cpuSeconds(), t0 = DispatchTime.now().uptimeNanoseconds
        var peak = Bench.footprintMB()
        let sampler = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { _ in peak = max(peak, Bench.footprintMB()) }
        // ~1000 characters a second, in network-sized chunks: a fast model.
        model.simulateAnswer(text, chunk: 25, every: 0.025) {
            sampler.invalidate()
            let wall: Double = Bench.ms(t0) / 1000
            let cpu: Double = Bench.cpuSeconds() - cpu0
            let percent: Double = cpu / wall * 100
            model.newChat()
            var r: [String: Any] = [:]
            r["chars"] = text.count
            r["earlierMessages"] = earlier * 2
            r["wallSeconds"] = wall
            r["cpuSeconds"] = cpu
            r["cpuPercent"] = percent
            r["peakFootprintMB"] = peak
            Bench.write(r, to: out)
        }
    }

    // Adding screenshots to the composer, then removing them one at a time.
    // arg: "<folder of images>|<result.json>" (scripts/bench.sh makes the
    // images outside the app, so making them costs the app no memory).
    static func benchAttach(_ d: AppDelegate, _ arg: String) {
        let parts = arg.split(separator: "|", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return }
        let out = parts[1]
        let model = d.model, window = d.panel.panel
        d.panel.show()
        model.newChat(temporary: true)
        Bench.settle(window)
        let src = URL(fileURLWithPath: parts[0])
        let urls = ((try? FileManager.default.contentsOfDirectory(at: src, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "png" }.sorted { $0.path < $1.path }
        // Each step in its own autorelease pool, as when the run loop runs
        // between them in real use.
        let before = Bench.footprintMB()
        let t0 = DispatchTime.now().uptimeNanoseconds
        autoreleasepool {
            model.attach(urls: urls)
            Bench.render(window)
        }
        let addMs = Bench.ms(t0)
        let withImages = Bench.footprintMB()
        var removes: [Double] = []
        while let first = model.draftAttachments.first {
            let t = DispatchTime.now().uptimeNanoseconds
            autoreleasepool {
                model.draftAttachments.removeAll { $0.id == first.id }
                Bench.render(window)
            }
            removes.append(Bench.ms(t))
        }
        let after = Bench.footprintMB()
        model.newChat()
        var r: [String: Any] = [:]
        r["images"] = urls.count
        r["addAllMs"] = addMs
        r["removeMs"] = Bench.stats(removes)
        r["footprintBeforeMB"] = before
        r["footprintWithImagesMB"] = withImages
        r["footprintAfterRemovingMB"] = after
        Bench.write(r, to: out)
    }
}
