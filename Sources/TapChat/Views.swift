import AppKit
import SwiftUI
import UniformTypeIdentifiers

let windowRadius: CGFloat = 24

private struct ChatGlassBackground: View {
    let shape: RoundedRectangle

    var body: some View {
        shape.fill(ChatStyle.shared.backgroundFill)
            .glassEffect(.regular, in: shape)
            .background(shape.fill(Color.black.opacity(0.001)).shadow(color: .black.opacity(0.28), radius: 16, y: 7))
    }
}

private extension EnvironmentValues {
    @Entry var chatImagesActive = true
}

struct RootView: View {
    @Bindable var model: ChatModel
    var onResize: (ResizeEdge, ResizePhase) -> Void
    @State private var targeted = false
    // The reply box's height as drawn (it grows with its note).
    @State private var replyBoxHeight: CGFloat = 80

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: windowRadius) }

    // The glass's visible height: the bar, or the whole canvas for a chat or History.
    private var visibleHeight: CGFloat {
        model.layout == .bar ? model.barHeight + (model.dropZone ? dropZoneHeight : 0) : model.canvasHeight
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            // The canvas: empty, except while files are dragged (then all of it,
            // margin included, takes the drop).
            Color.white.opacity(model.dropZone ? 0.001 : 0)
            glass
        }
        .environment(\.chatImagesActive, model.shown)
        .frame(height: model.canvasHeight, alignment: .bottom)
        .padding(shadowMargin)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .background(Color.white.opacity(model.dropZone ? 0.001 : 0))
        .ignoresSafeArea()
        .animation(.spring(duration: 0.36, bounce: 0.1), value: model.layout)
        .animation(.spring(duration: 0.3, bounce: 0.08), value: model.dropZone)
        .onAppear { model.glassHeight = visibleHeight }
        .onChange(of: visibleHeight) { _, h in
            model.glassHeight = h
            model.onLayoutChange?()
        }
        .onDrop(of: [.fileURL, .image], isTargeted: $targeted) { providers in
            drop(providers)
            return true
        }
        .overlayPreferenceValue(SideContextHintKey.self) { hint in
            if let hint {
                GeometryReader { geometry in
                    hint.bubble(in: geometry, glassTop: geometry.size.height - shadowMargin - visibleHeight)
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
        // Text selected in a message: a small Reply · Highlight bar above it;
        // Reply turns it into a box for the note.
        .overlay(alignment: .topLeading) {
            GeometryReader { g in
                if let s = model.selection {
                    SelectionBar(model: model, highlighted: model.isHighlighted(s))
                        .place(s, size: CGSize(width: model.isSide ? 170 : 260, height: 26), in: g.size) { model.popupFrames["bar"] = $0 }
                        // A new selection: a new bar fading in where it belongs, not the old one sliding over.
                        .id(s)
                        .onDisappear { model.popupFrames["bar"] = nil }
                        .transition(.opacity)
                }
                if let s = model.replyBox {
                    let width = min(360, g.size.width - 2 * shadowMargin - 16)
                    // Placed by its real height: as the note grows it rises, never over the selection.
                    ReplyBox(model: model, quote: s.quote)
                        .frame(width: width)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { replyBoxHeight = $0 }
                        .place(s, size: CGSize(width: width, height: replyBoxHeight), in: g.size) { model.popupFrames["reply"] = $0 }
                        .id(s)
                        .onDisappear { model.popupFrames["reply"] = nil }
                        .transition(.opacity)
                }
            }
        }
        // A short fade (0.15 s): long enough to be seen, quick enough not to lag.
        .animation(.easeOut(duration: 0.15), value: model.selection)
        .animation(.easeOut(duration: 0.15), value: model.replyBox)
        // While files are dragged near: one catcher over the whole window, so
        // a drop anywhere attaches them. (Over a chat, the messages'
        // selectable text took the drag and then refused it.)
        .overlay {
            if model.dropZone {
                DropCatcher(onTargeted: { targeted = $0 }) { pb in
                    let toEdit = model.edits.count == 1 ? model.edits.keys.first : nil
                    let list = Attachments.fromPasteboard(pb, into: Paths.folder(for: model.chat))
                    model.attach(list, toEdit: toEdit)
                    model.onDropped?()
                    return !list.isEmpty
                }
            }
        }
    }

    // The content is always laid out at full height, in its final place; only
    // the glass behind it and the mask over it grow and shrink. So nothing
    // inside ever travels: what's new appears where it belongs as the glass
    // reveals it (no History header or Stop button riding up from the bar).
    private var glass: some View {
        let h = visibleHeight
        return VStack(spacing: 0) {
            if model.layout != .bar {
                // One History list for both layouts: deleting the open chat
                // (expanded → history) keeps the list, its scroll and search.
                if model.layout == .expanded { Header(model: model) }
                if model.showingHistory {
                    HistoryList(model: model)
                } else {
                    MessagesView(model: model)
                }
            } else {
                Spacer(minLength: 0)
                if model.dropZone {
                    DropZone(targeted: targeted).frame(height: dropZoneHeight).transition(.opacity)
                }
            }
            Composer(model: model)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { bar in
                    if abs(model.barHeight - bar) > 0.5 { model.barHeight = bar }
                }
        }
        .frame(height: model.canvasHeight, alignment: .bottom)
        .mask(alignment: .bottom) { shape.frame(height: h) }
        .background(alignment: .bottom) {
            ZStack {
                // A tint under the content makes the glass a little more opaque
                // (or a chosen background's color; nearly solid with more contrast).
                ChatGlassBackground(shape: shape)
                    .allowsHitTesting(false)
                // Dragging any empty part of the glass moves the window.
                MoveArea()
            }
            .frame(height: h)
        }
        .overlay(alignment: .bottom) {
            ZStack {
                if model.layout != .bar && (model.dropZone || targeted) {
                    // In a chat: an outline and a small label, not a big panel.
                    ZStack(alignment: .bottom) {
                        shape.strokeBorder(Color.accentColor.opacity(targeted ? 0.9 : 0.55), lineWidth: 1.5)
                        Label("Drop to attach", systemImage: "paperclip")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Color.accentColor)
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .background(Capsule().fill(.regularMaterial))
                            .padding(.bottom, model.barHeight + 8)
                    }
                    .transition(.opacity)
                }
                // A hairline along the glass's own edge.
                shape.strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.6)
                // "Here it is": the edge glows four times (model.spotlight).
                PhaseAnimator([0.0, 1.0, 0.25, 1.0, 0.25, 1.0, 0.25, 1.0, 0.0], trigger: model.spotlight) { phase in
                    shape.strokeBorder(Color.accentColor, lineWidth: 2.5)
                        .shadow(color: Color.accentColor.opacity(0.7), radius: 8)
                        .opacity(phase)
                } animation: { _ in .easeInOut(duration: 0.4) }
                // Temporary chats and side chats (never kept): a dotted border.
                if model.chat.isTemporary {
                    shape.strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                        .foregroundStyle(.secondary.opacity(0.6))
                }
            }
            .frame(height: h)
            .allowsHitTesting(false)
        }
        .overlay(alignment: .bottom) {
            Color.clear
                .frame(height: h)
                // Across the glass's edge, half outside it (where nothing
                // else is to hit), wide enough to find without aiming.
                .overlay(alignment: .top) {
                    if model.layout != .bar { EdgeHandle(edge: .top, onResize: onResize).frame(height: resizeStrip).offset(y: -resizeOutside).padding(.horizontal, 14) }
                }
                .overlay(alignment: .bottom) {
                    if model.layout != .bar { EdgeHandle(edge: .bottom, onResize: onResize).frame(height: resizeStrip).offset(y: resizeOutside).padding(.horizontal, 14) }
                }
                .overlay(alignment: .leading) { EdgeHandle(edge: .left, onResize: onResize).frame(width: resizeStrip).offset(x: -resizeOutside).padding(.vertical, 14) }
                .overlay(alignment: .trailing) { EdgeHandle(edge: .right, onResize: onResize).frame(width: resizeStrip).offset(x: resizeOutside).padding(.vertical, 14) }
                // Corners: width and height together (width only for the bar).
                .overlay(alignment: .topLeading) {
                    if model.layout != .bar { EdgeHandle(edge: [.top, .left], onResize: onResize).frame(width: 18, height: 18).offset(x: -resizeOutside, y: -resizeOutside) }
                }
                .overlay(alignment: .topTrailing) {
                    if model.layout != .bar { EdgeHandle(edge: [.top, .right], onResize: onResize).frame(width: 18, height: 18).offset(x: resizeOutside, y: -resizeOutside) }
                }
                .overlay(alignment: .bottomLeading) { EdgeHandle(edge: [.bottom, .left], onResize: onResize).frame(width: 18, height: 18).offset(x: -resizeOutside, y: resizeOutside) }
                .overlay(alignment: .bottomTrailing) { EdgeHandle(edge: [.bottom, .right], onResize: onResize).frame(width: 18, height: 18).offset(x: resizeOutside, y: resizeOutside) }
        }
    }

    private func drop(_ providers: [NSItemProvider]) {
        // Into the edit box when exactly one is open; otherwise the composer.
        let toEdit = model.edits.count == 1 ? model.edits.keys.first : nil
        let target = DropDestination(chat: model.chat.id, editing: toEdit)
        // A provider may finish after a chat switch or after an edit closes.
        // Commit the whole drop once, in the order Finder supplied it.
        let batch = OrderedDrop(count: providers.count) { [weak model] values in
            guard let model, target.matches(chat: model.chat.id, edits: model.edits) else { return }
            let folder = Paths.folder(for: model.chat)
            var added = [Attachment]()
            var files = [URL]()
            func flushFiles() {
                guard !files.isEmpty else { return }
                added += Attachments.importFiles(files, into: folder)
                files.removeAll(keepingCapacity: true)
            }
            for value in values {
                switch value {
                case .file(let url): files.append(url)
                case .image(let image):
                    flushFiles()
                    if let item = Attachments.importImage(image, name: "Dropped Image", into: folder) { added.append(item) }
                case .failed: break
                }
            }
            flushFiles()
            if !added.isEmpty { model.attach(added, toEdit: toEdit) }
            if added.count < values.count {
                model.flash("Couldn’t attach \(values.count - added.count) of \(values.count) items.", warning: true)
            }
        }
        for (i, p) in providers.enumerated() {
            if p.canLoadObject(ofClass: URL.self) {
                _ = p.loadObject(ofClass: URL.self) { url, _ in
                    DispatchQueue.main.async { batch.receive(url.map(OrderedDrop.Item.file) ?? .failed, at: i) }
                }
            } else if p.canLoadObject(ofClass: NSImage.self) {
                _ = p.loadObject(ofClass: NSImage.self) { image, _ in
                    DispatchQueue.main.async { batch.receive((image as? NSImage).map(OrderedDrop.Item.image) ?? .failed, at: i) }
                }
            } else { batch.receive(.failed, at: i) }
        }
        model.onDropped?()
    }
}

struct DropDestination {
    let chat: UUID
    let editing: UUID?
    func matches(chat id: UUID, edits: [UUID: MessageEdit]) -> Bool {
        chat == id && (editing.map { edits[$0] != nil } ?? true)
    }
}

@MainActor final class OrderedDrop {
    enum Item { case file(URL), image(NSImage), failed }
    private var items: [Item?]
    private var remaining: Int
    private let commit: ([Item]) -> Void
    init(count: Int, commit: @escaping ([Item]) -> Void) {
        self.commit = commit
        items = Array(repeating: nil, count: count)
        remaining = count
    }
    func receive(_ item: Item, at i: Int) {
        guard items.indices.contains(i), items[i] == nil else { return }
        items[i] = item
        remaining -= 1
        if remaining == 0 {
            let ready = items.compactMap { $0 }
            items.removeAll()
            commit(ready)
        }
    }
}

// Over selected text: Reply and Highlight, small and quiet.
struct SelectionBar: View {
    let model: ChatModel
    let highlighted: Bool

    var body: some View {
        HStack(spacing: 0) {
            barButton("Reply", "arrowshape.turn.up.left") { model.startReply() }
            Divider().frame(height: 12)
            barButton(highlighted ? "Remove Highlight" : "Highlight", "highlighter") { model.toggleHighlight() }
                .disabled(model.selection?.messageId == nil)
            if !model.isSide {
                Divider().frame(height: 12)
                barButton("Side Chat", "rectangle.split.2x1") { model.askInSideChat() }
                    .help("Ask about this in a side chat")
            }
        }
        .background(Capsule().fill(.regularMaterial))
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.12), radius: 3, y: 1)
        .fixedSize()
        .pointerStyle(.default)
    }

    private func barButton(_ title: String, _ symbol: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8).frame(height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// Writing a reply to selected text: the quote, and a field for the note.
// ↩ adds it to the next message; Esc closes.
struct ReplyBox: View {
    @Bindable var model: ChatModel
    let quote: String
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 1).fill(Color.secondary.opacity(0.5)).frame(width: 2)
                quoteText(quote, size: 12).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(2)
            }
            .fixedSize(horizontal: false, vertical: true)
            // Wraps onto more lines as it grows (up to 6, then scrolls); ⌥↩ for a new line.
            HStack(alignment: .bottom, spacing: 6) {
                TextField("Reply to \(providerOf(model.model).name)", text: $model.replyBoxNote, axis: .vertical)
                    .lineLimit(1...6)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .focused($focused)
                    .onSubmit { model.addReply() }
                    .onExitCommand { model.closeReplyBox() }
                IconButton(symbol: "arrow.up.circle.fill", help: "Add to your next message (↩)", size: 16, diameter: 24) {
                    model.addReply()
                }
            }
        }
        .padding(.leading, 12).padding(.trailing, 6).padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 12).fill(.regularMaterial))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
        .onAppear { DispatchQueue.main.async { focused = true } }
    }
}

// A quote on one line, its formulas typeset.
func quoteText(_ quote: String, size: CGFloat) -> Text {
    mathSegments(quote.replacingOccurrences(of: "\n", with: " ")).reduce(Text("")) { text, part in
        guard part.isMath, let m = mathImage(part.text, size: size) else { return Text("\(text)\(Text(part.text))") }
        return Text("\(text)\(Text(Image(nsImage: m.image)).baselineOffset(-m.descent))")
    }
}

// A reply (quote and note): above the composer before sending (with ✕),
// and above the message once sent.
struct ReplyChip: View {
    let reply: ReplyNote
    var onRemove: (() -> Void)?
    // Click: to the quoted text.
    var onOpen: (() -> Void)?
    // Before sending: the note, editable.
    var note: Binding<String>?

    private var quote: Text { quoteText(reply.quote, size: 11) }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            RoundedRectangle(cornerRadius: 1).fill(Color.secondary.opacity(0.5)).frame(width: 2)
            VStack(alignment: .leading, spacing: 2) {
                quote.font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                    .contentShape(Rectangle())
                    .onTapGesture { if reply.source != nil { onOpen?() } }
                if let note {
                    TextField("Add a note", text: note, axis: .vertical)
                        .textFieldStyle(.plain).font(.system(size: 12)).lineLimit(1...4)
                } else if !reply.note.isEmpty {
                    // Sent: selectable, to copy it (a click on the quote above
                    // goes to where it's from).
                    Text(reply.note).font(.system(size: 12))
                        .textSelection(.enabled)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let onRemove {
                IconButton(symbol: "xmark", help: "Remove this reply", size: 9, diameter: 18, action: onRemove)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.leading, 10).padding(.trailing, onRemove == nil ? 10 : 4).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.05)))
        .contentShape(RoundedRectangle(cornerRadius: 10))
    }
}

extension View {
    // Places a popup for a selection: its bottom just above the selection
    // (or its top below it when there's no room above), its left edge at the
    // selection's, kept inside the window.
    // `report`: where it ends up (nil while hidden), for scrolling over it.
    func place(_ s: ChatModel.Selection, size: CGSize, in area: CGSize, report: @escaping (CGRect?) -> Void) -> some View {
        // Not over the header (top 44 pt of the glass) nor off the window.
        let topLimit = shadowMargin + 44, bottomLimit = area.height - shadowMargin - 8 - size.height
        let roomAbove = s.above - size.height > topLimit
        let roomBelow = s.below + size.height < area.height - shadowMargin - 4
        let top = (s.preferBelow && roomBelow) || !roomAbove ? s.below : s.above - size.height
        let x = min(max(s.x, shadowMargin + 8), area.width - shadowMargin - 8 - size.width)
        // Scrolled out of the chat's view: hidden until it's back.
        let inView = top >= topLimit && top <= bottomLimit
        // Moved with padding, not an offset: an offset moves the drawing but
        // not the frame, and the frame is what scrolling is checked against.
        return self.fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { report(inView ? $0 : nil) }
            .padding(.leading, x)
            .padding(.top, top)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .opacity(inView ? 1 : 0)
            .allowsHitTesting(inView)
    }
}

// Takes dragged files and images anywhere over it (see RootView).
struct DropCatcher: NSViewRepresentable {
    let onTargeted: (Bool) -> Void
    let onDrop: (NSPasteboard) -> Bool

    final class CatchView: NSView {
        var onTargeted: ((Bool) -> Void)?
        var onDrop: ((NSPasteboard) -> Bool)?

        override init(frame: NSRect) {
            super.init(frame: frame)
            registerForDraggedTypes([.fileURL, .png, .tiff, .init("public.jpeg"), .init("public.heic")])
        }
        required init?(coder: NSCoder) { fatalError() }

        override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
            guard Attachments.pasteboardHasAttachments(sender.draggingPasteboard) else { return [] }
            onTargeted?(true)
            return .copy
        }
        override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
            Attachments.pasteboardHasAttachments(sender.draggingPasteboard) ? .copy : []
        }
        override func draggingExited(_ sender: NSDraggingInfo?) { onTargeted?(false) }
        override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
            onTargeted?(false)
            return onDrop?(sender.draggingPasteboard) ?? false
        }
    }

    func makeNSView(context: Context) -> CatchView {
        let v = CatchView()
        updateNSView(v, context: context)
        return v
    }

    func updateNSView(_ v: CatchView, context: Context) {
        v.onTargeted = onTargeted
        v.onDrop = onDrop
    }
}

struct DropZone: View {
    var targeted: Bool

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: "arrow.down.doc").font(.system(size: 20, weight: .medium))
            Text("Drop files here").font(.system(size: 13, weight: .medium))
        }
        .foregroundStyle(Color.accentColor)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 16).fill(Color.accentColor.opacity(targeted ? 0.2 : 0.1)))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.accentColor.opacity(targeted ? 0.9 : 0.6), style: StrokeStyle(lineWidth: 1.5, dash: [6, 4])))
        .padding(.horizontal, 10)
        .padding(.top, 10)
        .animation(.easeOut(duration: 0.15), value: targeted)
    }
}

// MARK: - Header

struct Header: View {
    @Bindable var model: ChatModel

    var body: some View {
        HStack(spacing: 2) {
            IconButton(symbol: "xmark", help: "Close Chat") { (model.onCloseButton ?? model.onHide)?() }
            if model.showingHistory {
                // History is reached by going back from the chat: returning is forward.
                IconButton(symbol: "chevron.right", help: "Forward to Chat") { model.toggleHistory() }
            } else if !model.isSide, !model.chat.messages.isEmpty {
                // Any chat but a new, empty one: back to History (whose own
                // back returns here).
                IconButton(symbol: "chevron.left", help: "Back to History") { model.backToHistory() }
            }
            if let banner = model.banner {
                Label(banner, systemImage: model.bannerWarns ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(model.bannerWarns ? Color.orange : Color.accentColor)
                    .lineLimit(1)
                    .padding(.leading, 6)
                    .transition(.opacity.combined(with: .scale(scale: 0.95)))
            } else {
                // The title lets clicks through to the window behind it, so
                // dragging it moves the window.
                HStack(spacing: 0) {
                    if model.isSide {
                        Image(systemName: "rectangle.split.2x1").font(.system(size: 12)).foregroundStyle(.secondary).padding(.leading, 4)
                    } else if model.chat.isTemporary && !model.showingHistory {
                        Image(systemName: "eye.slash").font(.system(size: 12)).foregroundStyle(.secondary).padding(.leading, 4)
                    }
                    Text(model.isSide ? "Side Chat" : model.showingHistory ? "History" : model.chat.isTemporary ? "Temporary Chat" : (model.chat.title.isEmpty ? "New Chat" : model.chat.title))
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                        .foregroundStyle(.secondary)
                        .padding(.leading, 6)
                }
                .allowsHitTesting(false)
            }
            Spacer(minLength: 8)
            if !model.isSide, !model.showingHistory, model.chat.messages.contains(where: {
                $0.highlights?.isEmpty == false || $0.answerHighlights?.isEmpty == false
            }) {
                HighlightsButton(model: model)
            }
            if !model.isSide {
                // A little smaller than New Chat's: a whole rectangle looks bigger
                // than the pencil's square at the same size. Opens or closes the side chat.
                IconButton(symbol: "rectangle.split.2x1", help: "Side Chat" + (ShortcutKind.sideChat.current.map { " (\($0.label.replacingOccurrences(of: " ", with: "")))" } ?? ""), size: 11.5) {
                    model.toggleSideChat?()
                }
                .offset(y: 1)
            }
            IconButton(symbol: "square.and.pencil", help: "New Chat (⌘N)") { model.newChat() }
        }
        .animation(.easeOut(duration: 0.2), value: model.banner)
        .padding(.horizontal, 10)
        .frame(height: 34)
        // Room from the window's top edge; the space below stays tight.
        .padding(.top, 3)
    }
}

// Everything highlighted in this chat, in a popover: a click goes to it.
struct HighlightsButton: View {
    @Bindable var model: ChatModel
    @State private var showing = false

    var body: some View {
        // Down a point, like the side chat icon, to sit level with its neighbours.
        IconButton(symbol: "highlighter", help: "Highlights", size: 12) { showing.toggle() }
            .offset(y: 1)
            .popover(isPresented: $showing, arrowEdge: .bottom) {
                HighlightsList(model: model) { showing = false }
            }
    }
}

struct HighlightsList: View {
    let model: ChatModel
    let close: () -> Void
    @State private var hovered: Int?

    var body: some View {
        let items = model.allHighlights
        VStack(alignment: .leading, spacing: 6) {
            Text("Highlights").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                .padding(.horizontal, 8)
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(items.enumerated()), id: \.offset) { i, item in
                        HStack(alignment: .top, spacing: 8) {
                            RoundedRectangle(cornerRadius: 1).fill(Color.yellow.opacity(0.8)).frame(width: 3)
                            quoteText(item.quote, size: 12).font(.system(size: 12)).lineLimit(3)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 8).padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(hovered == i ? 0.07 : 0)))
                        .contentShape(Rectangle())
                        .onHover { hovered = $0 ? i : (hovered == i ? nil : hovered) }
                        .onTapGesture {
                            close()
                            model.goToHighlight(item.id, item.quote, answer: item.answer)
                        }
                    }
                }
            }
            .frame(maxHeight: 340)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(width: 300)
    }
}

// The attachment menu also offers a screenshot and Continuity Camera.
struct AddButton: View {
    let model: ChatModel
    let editing: UUID?
    @State private var anchor = ImportAnchor.Box()

    var body: some View {
        IconButton(symbol: "plus", help: "Add Attachments", size: 14) { show() }
            .background(ImportAnchor(box: anchor) { [model, editing] pb in model.importFromDevice(pb, toEdit: editing) })
    }

    private func show() {
        let menu = NSMenu()
        menu.addItem(ClosureMenuItem(title: "Choose Files…") { model.chooseFiles(toEdit: editing) })
        menu.addItem(screenshotItem())
        // macOS fills this in with the nearby iPhones and what each can do
        // (take a photo, scan documents, add a sketch).
        menu.addItem(ImportAnchor.deviceItem())
        ImportAnchor.registerTypes()
        anchor.view?.present(menu)
        // Typing goes back to the composer afterwards.
        DispatchQueue.main.async { model.focusToken += 1 }
    }

    private func screenshotItem() -> NSMenuItem {
        let item = NSMenuItem(title: "Take Screenshot", action: nil, keyEquivalent: "")
        let choices = NSMenu()
        func add(_ title: String, mode: ScreenshotCapture.Mode) {
            choices.addItem(ClosureMenuItem(title: title) {
                Task { @MainActor in model.takeScreenshot(mode, toEdit: editing) }
            })
        }
        let screens = NSScreen.screens
        for (index, screen) in screens.enumerated() {
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { continue }
            let bounds = CGDisplayBounds(number.uint32Value)
            guard !bounds.isEmpty, !bounds.isInfinite else { continue }
            let duplicateName = screens.filter { $0.localizedName == screen.localizedName }.count > 1
            let name = duplicateName ? "\(screen.localizedName) (\(index + 1))" : screen.localizedName
            add(screens.count == 1 ? "Entire Screen" : name, mode: .display(bounds))
        }
        if !choices.items.isEmpty { choices.addItem(.separator()) }
        add("Window…", mode: .window)
        add("Selected Area…", mode: .area)
        item.submenu = choices
        return item
    }

}

// An invisible view behind "+" that owns its menu and takes what comes back
// from the iPhone. Import from iPhone works only as a copy of the main menu's
// item (see deviceItem), shown in a pop-up menu for a view that has focus and
// says it takes images.
struct ImportAnchor: NSViewRepresentable {
    final class Box { weak var view: RequestView? }

    // The Import from iPhone item in the main menu (see buildMainMenu).
    // Continuity Camera adopts only that one; a copy of it keeps working in
    // another menu, while a new item stays greyed out.
    static var mainMenuItem: NSMenuItem?

    static func deviceItem() -> NSMenuItem {
        let item = (mainMenuItem?.copy() as? NSMenuItem)
            ?? NSMenuItem(title: "Import from iPhone", action: nil, keyEquivalent: "")
        item.identifier = NSMenuItem.importFromDeviceIdentifier
        item.title = "Import from iPhone"
        item.isHidden = false
        return item
    }

    // The types TapChat can take from (and give to) other apps' services.
    // Text views register their own list when the first one is made, which
    // replaces any earlier registration: so this runs again before the menu
    // opens, with the text types and the image types together.
    static func registerTypes() {
        let text: [NSPasteboard.PasteboardType] = [.string, .rtf, .rtfd, .init("NSStringPboardType"), .init("NeXT Rich Text Format v1.0 pasteboard type")]
        NSApp.registerServicesMenuSendTypes(text, returnTypes: text + Attachments.deviceImportTypes)
    }

    final class RequestView: NSView, NSServicesMenuRequestor {
        var onImport: ((NSPasteboard) -> Bool)?
        override var acceptsFirstResponder: Bool { true }

        // Photos and sketches come as images, scans as a PDF (or other
        // document types, which readSelection turns down if unreadable).
        // What AppKit asked (debug hook probe-import).
        static var asked: [String] = []

        override func validRequestor(forSendType sendType: NSPasteboard.PasteboardType?, returnType: NSPasteboard.PasteboardType?) -> Any? {
            Self.asked.append("\(sendType?.rawValue ?? "nil")→\(returnType?.rawValue ?? "nil")")
            if sendType == nil, let returnType, let type = UTType(returnType.rawValue) ?? UTType(filenameExtension: returnType.rawValue),
               type.conforms(to: .image) || type.conforms(to: .pdf) || type.conforms(to: .data) && !type.conforms(to: .text) {
                return self
            }
            if sendType == nil, let returnType, Attachments.deviceImportTypes.contains(returnType) { return self }
            return super.validRequestor(forSendType: sendType, returnType: returnType)
        }

        func readSelection(from pboard: NSPasteboard) -> Bool { onImport?(pboard) ?? false }

        // A plain pop-up menu: in a context menu (popUpContextMenu) Continuity
        // Camera lists the iPhone but leaves Take Photo and the rest greyed out.
        func present(_ menu: NSMenu) {
            guard let window else { return }
            window.makeFirstResponder(self)
            // Upwards with a small gap, like the model and reasoning menus.
            let top = isFlipped ? -menu.size.height - 4 : bounds.height + menu.size.height + 4
            OpenMenu.track(menu) { menu.popUp(positioning: nil, at: NSPoint(x: 0, y: top), in: self) }
        }
    }

    let box: Box
    let onImport: (NSPasteboard) -> Bool

    func makeNSView(context: Context) -> RequestView {
        let v = RequestView()
        v.onImport = onImport
        box.view = v
        return v
    }

    func updateNSView(_ v: RequestView, context: Context) {
        v.onImport = onImport
        box.view = v
    }
}

struct IconButton: View {
    let symbol: String
    let help: String
    var size: CGFloat = 13
    var diameter: CGFloat = 28
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .medium))
                .frame(width: diameter, height: diameter)
                .background(Circle().fill(Color.primary.opacity(hovering ? 0.08 : 0)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .help(help)
        .accessibilityLabel(Text(help))
        .onHover { hovering = $0 }
    }
}

private struct SideContextHint {
    let bounds: Anchor<CGRect>
    let text: String

    func bubble(in geometry: GeometryProxy, glassTop: CGFloat) -> some View {
        let button = geometry[bounds]
        let inset = shadowMargin + 8
        let width = min(215, max(1, geometry.size.width - 2 * inset))
        let x = min(max(button.midX, inset + width / 2), geometry.size.width - inset - width / 2)
        let bottom = max(0, (glassTop >= 56 ? glassTop : button.minY) - 8)
        let shape = RoundedRectangle(cornerRadius: 12)

        return Text(text)
            .font(.system(size: 12))
            .foregroundStyle(Color(nsColor: ChatStyle.answerText))
            .fixedSize(horizontal: false, vertical: true)
            .padding(10)
            .frame(width: width, alignment: .leading)
            .background { ChatGlassBackground(shape: shape) }
            .overlay { shape.strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.6) }
            .frame(height: bottom, alignment: .bottom)
            .position(x: x, y: bottom / 2)
    }
}

private struct SideContextHintKey: PreferenceKey {
    static let defaultValue: SideContextHint? = nil

    static func reduce(value: inout SideContextHint?, nextValue: () -> SideContextHint?) {
        if let hint = nextValue() { value = hint }
    }
}

struct SideContextButton: View {
    let model: ChatModel
    @State private var hovering = false
    @State private var showingHint = false

    var body: some View {
        let included = model.knowsMain
        let hint = included
            ? "Main chat included as context."
            : "Include the main chat as context for this side chat."
        Button { model.knowsMain.toggle() } label: {
            Image(systemName: included ? "link" : "link.badge.plus")
                .font(.system(size: 12, weight: .medium))
                .frame(width: 28, height: 28)
                .background(Circle().fill(Color.primary.opacity(hovering ? 0.08 : 0)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(included ? Color.accentColor : .secondary)
        .accessibilityLabel("Include main chat")
        .accessibilityValue(included ? "On" : "Off")
        .accessibilityHint(hint)
        .onHover { updateHover($0) }
        .task(id: hovering) {
            guard hovering else { return }
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            showingHint = true
        }
        .anchorPreference(key: SideContextHintKey.self, value: .bounds) { bounds in
            showingHint ? SideContextHint(bounds: bounds, text: hint) : nil
        }
    }

    private func updateHover(_ inside: Bool) {
        hovering = inside
        if !inside { showingHint = false }
    }
}

// Copy and the like: the icon turns into a checkmark for a moment, with a tap.
struct FeedbackButton: View {
    let symbol: String
    let help: String
    var size: CGFloat = 10
    var diameter: CGFloat = 22
    let action: () -> Void
    @State private var done = false
    @State private var hovering = false

    var body: some View {
        Button {
            action()
            Haptics.confirm()
            withAnimation(.spring(duration: 0.25)) { done = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.3) { withAnimation(.easeOut(duration: 0.2)) { done = false } }
        } label: {
            Image(systemName: done ? "checkmark" : symbol)
                .font(.system(size: size, weight: done ? .bold : .medium))
                .foregroundStyle(done ? Color.accentColor : Color.secondary)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: diameter, height: diameter)
                .background(Circle().fill(Color.primary.opacity(hovering ? 0.08 : 0)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(Text(help))
        .onHover { hovering = $0 }
    }
}

// MARK: - Composer

// The message field with its placeholder; grows with the text, smoothly.
struct MessageField: View {
    @Binding var text: String
    var placeholder: String
    var maxHeight: CGFloat
    var focusToken: Int
    var folder: () -> URL
    var onSubmit: () -> Void
    var onAttach: ([Attachment]) -> Void
    var onEscape: () -> Void
    var onUpWhenEmpty: (() -> Void)?
    @State private var height: CGFloat = ComposerTextView.lineHeight

    var body: some View {
        ComposerTextView(
            text: $text, height: $height, maxHeight: maxHeight,
            focusToken: focusToken, onSubmit: onSubmit, onAttach: onAttach,
            attachmentFolder: folder, onEscape: onEscape, onUpWhenEmpty: onUpWhenEmpty
        )
        .frame(height: height)
    }
}

// One line: [+] text … controls. When the text no longer fits on the line,
// it moves up over the full width and the same controls sit below it.
// Custom layout, so the text view stays the same view (no lost cursor).
struct ComposerLayout: SwiftUI.Layout {
    var expanded: Bool
    var spacing: CGFloat = 4
    var rowGap: CGFloat = 6
    static let leftInset: CGFloat = 9
    static let textInsets: CGFloat = 9 + 5

    private func compactFieldWidth(_ width: CGFloat, lead: CGSize, trail: CGSize) -> CGFloat {
        max(40, width - lead.width - trail.width - spacing * 2)
    }

    private func isExpanded(_ width: CGFloat, _ subviews: LayoutSubviews) -> Bool { expanded }

    func sizeThatFits(proposal: ProposedViewSize, subviews: LayoutSubviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 400
        let lead = subviews[0].sizeThatFits(.unspecified)
        let trail = subviews[2].sizeThatFits(.unspecified)
        let row = max(lead.height, trail.height)
        if isExpanded(width, subviews) {
            let field = subviews[1].sizeThatFits(ProposedViewSize(width: width - Self.textInsets, height: nil))
            return CGSize(width: width, height: field.height + rowGap + row)
        }
        let field = subviews[1].sizeThatFits(ProposedViewSize(width: compactFieldWidth(width, lead: lead, trail: trail), height: nil))
        return CGSize(width: width, height: max(field.height, row))
    }

    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: LayoutSubviews, cache: inout ()) {
        let lead = subviews[0].sizeThatFits(.unspecified)
        let trail = subviews[2].sizeThatFits(.unspecified)
        if isExpanded(b.width, subviews) {
            // In line with the + below, and a little room on the right.
            let fw = b.width - Self.textInsets
            let field = subviews[1].sizeThatFits(ProposedViewSize(width: fw, height: nil))
            subviews[1].place(at: CGPoint(x: b.minX + Self.leftInset, y: b.minY), proposal: ProposedViewSize(width: fw, height: field.height))
            let row = max(lead.height, trail.height)
            let y = b.minY + field.height + rowGap
            subviews[0].place(at: CGPoint(x: b.minX, y: y + (row - lead.height) / 2), proposal: .unspecified)
            subviews[2].place(at: CGPoint(x: b.maxX - trail.width, y: y + (row - trail.height) / 2), proposal: .unspecified)
        } else {
            let fw = compactFieldWidth(b.width, lead: lead, trail: trail)
            let field = subviews[1].sizeThatFits(ProposedViewSize(width: fw, height: nil))
            subviews[0].place(at: CGPoint(x: b.minX, y: b.midY - lead.height / 2), proposal: .unspecified)
            subviews[1].place(at: CGPoint(x: b.minX + lead.width + spacing, y: b.midY - field.height / 2),
                              proposal: ProposedViewSize(width: fw, height: field.height))
            subviews[2].place(at: CGPoint(x: b.maxX - trail.width, y: b.midY - trail.height / 2), proposal: .unspecified)
        }
    }
}

// Observe the draft here so ordinary typing doesn't rebuild the attachment
// strip, approval cards, model picker and the other composer controls.
private struct ComposerHint: View {
    let hint: String
    @Binding var text: String
    let onDraftChange: () -> Void

    var body: some View {
        Text(hint)
            .font(.system(size: 14))
            .foregroundStyle(.tertiary)
            .lineLimit(1)
            .padding(.top, (28 - ComposerTextView.lineHeight) / 2 + ComposerTextView.inset)
            .frame(height: 28, alignment: .topLeading)
            .padding(.leading, 28 + 4)
            .opacity(text.isEmpty ? 1 : 0)
            .animation(text.isEmpty ? .easeOut(duration: 0.12) : nil, value: text.isEmpty)
            .allowsHitTesting(false)
            .onChange(of: text) { onDraftChange() }
    }
}

// The bar, the reply box and the edit box: the same controls in the same places.
struct ComposerBox: View {
    @Bindable var model: ChatModel
    // The message this box edits; nil: the composer.
    var editing: UUID?

    // One line or several. Changed in one animation, so the box, the text
    // and the controls all move together.
    @State private var expanded = false
    @State private var boxWidth: CGFloat = 0
    @State private var trailingWidth: CGFloat = 0
    // Its first moments on screen: laid out as it is, not animated into place.
    @State private var appeared = Date.distantFuture

    private var text: Binding<String> {
        guard let id = editing else { return $model.draft }
        return Binding(get: { model.edits[id]?.text ?? "" }, set: { model.edits[id]?.text = $0 })
    }
    private var hint: String {
        editing != nil ? "Message" : model.chat.messages.isEmpty ? (model.chat.isTemporary ? "Temporary chat" : "Ask anything") : "Reply…"
    }
    private var attachments: [Attachment] { editing.map { model.edits[$0]?.attachments ?? [] } ?? model.draftAttachments }

    static func shouldExpand(_ text: String, room: CGFloat, expanded: Bool) -> Bool {
        guard !text.isEmpty else { return false }
        // Multiline text always expands. Don't shape a large paste just to
        // discover a line break. Also handle CRLF as one grapheme cluster.
        let string = text as NSString
        if string.rangeOfCharacter(from: .newlines).location != NSNotFound { return true }
        let width = ceil(string.size(withAttributes: [.font: composerFont]).width)
        return width > room - (expanded ? 24 : 6)
    }

    private func updateExpanded() {
        guard boxWidth > 0 else { return }
        let want = Self.shouldExpand(text.wrappedValue, room: boxWidth - 28 - trailingWidth - 8, expanded: expanded)
        guard want != expanded else { return }
        if Date().timeIntervalSince(appeared) > 0.3 {
            withAnimation(.smooth(duration: 0.3)) { expanded = want }
        } else {
            expanded = want
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if editing == nil, let a = model.approval {
                ApprovalCard(approval: a, provider: model.approvalProvider.name) { model.answer($0, request: a.id) }
                    .id(a.id)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if !model.replies(for: editing).isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(model.replies(for: editing)) { r in
                        ReplyChip(reply: r, onRemove: { model.removeReply(r.id, edit: editing) }, onOpen: { model.goTo(r) },
                                  note: Binding(get: { r.note }, set: { model.setNote($0, of: r.id, edit: editing) }))
                    }
                }
            }
            if !attachments.isEmpty {
                AttachmentStrip(attachments: attachments, onRemove: { a in
                    model.remove([a], from: editing)
                }, onRemoveAll: {
                    model.remove(attachments, from: editing)
                })
                // The last one gone (or the first added): the strip fades
                // and the composer closes up (or opens) with the chips' spring.
                .transition(.opacity.combined(with: .scale(scale: 0.95, anchor: .bottomLeading)))
            }
            ComposerLayout(expanded: expanded) {
                AddButton(model: model, editing: editing)
                MessageField(
                    text: text,
                    placeholder: hint,
                    maxHeight: editing != nil ? 220 : 180,
                    // An edit box takes focus when it opens; later focus
                    // requests are the composer's.
                    focusToken: editing != nil ? 1000 : model.focusToken,
                    folder: { Paths.folder(for: model.chat) },
                    onSubmit: { if let id = editing { model.saveEdit(id) } else { model.send() } },
                    onAttach: { model.attach($0, toEdit: editing) },
                    onEscape: { if let id = editing { model.cancelEdit(id) } else { model.onHide?() } },
                    onUpWhenEmpty: editing != nil ? nil : { model.editLast() })
                    .id(editing ?? model.chat.id)
                trailing
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { trailingWidth = $0; updateExpanded() }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { boxWidth = $0; updateExpanded() }
            // The hint is its own label, pinned where one-line text sits. The box
            // only grows upwards from its bottom edge, so the hint never moves:
            // it fades in on the spot when the text is gone, and goes at once on typing.
            .overlay(alignment: .bottomLeading) {
                ComposerHint(hint: hint, text: text, onDraftChange: updateExpanded)
            }
        }
        .animation(.spring(duration: 0.32, bounce: 0.15), value: attachments.isEmpty)
        .onAppear { appeared = Date(); updateExpanded() }
    }

    private var trailing: some View {
        HStack(spacing: 2) {
            if editing == nil {
                if let banner = model.banner, model.layout != .expanded {
                    Label(banner, systemImage: model.bannerWarns ? "exclamationmark.triangle.fill" : "checkmark.circle.fill").font(.system(size: 11, weight: .medium))
                        .foregroundStyle(model.bannerWarns ? Color.orange : Color.accentColor).lineLimit(1).padding(.trailing, 4)
                }
                // Not in a side chat: the main chat shows it.
                if !model.isSide { UsageBadge(model: model) }
                if model.isRunning {
                    IconButton(symbol: "stop.circle.fill", help: "Stop (⌘.)", size: 16) { model.stop() }
                        .transition(.opacity.combined(with: .scale(scale: 0.8)))
                }
            }
            if editing == nil, model.isSide, model.chat.messages.isEmpty {
                SideContextButton(model: model)
            }
            HStack(spacing: 0) {
                ModelMenu(model: model)
                ReasoningButton(model: model)
            }
            if let id = editing {
                IconButton(symbol: "xmark", help: "Cancel (Esc)", size: 12) { model.cancelEdit(id) }
                IconButton(symbol: "arrow.up.circle.fill", help: "Send (↩)", size: 18) { model.saveEdit(id) }
            } else if !model.isSide {
                TemporaryButton(model: model)
                HistoryButton(model: model)
            } else if model.chat.messages.isEmpty {
                // A side chat before its first message has no header (and so
                // no ✕ there): one here.
                IconButton(symbol: "xmark", help: "Close Side Chat (Esc)", size: 12) { model.onHide?() }
            }
        }
        .animation(.easeOut(duration: 0.22), value: model.isRunning)
    }
}

struct Composer: View {
    @Bindable var model: ChatModel

    var body: some View {
        // One view that becomes the reply card in a chat (no second copy
        // sliding in): only its padding and card background change.
        let card = model.layout == .expanded
        ComposerBox(model: model)
            .padding(card ? 6 : 0)
            .background(RoundedRectangle(cornerRadius: 18).fill(Color.primary.opacity(card ? 0.055 : 0)))
            .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Color.primary.opacity(card ? 0.13 : 0), lineWidth: 1))
            .padding(.horizontal, card ? 8 : 10)
            .padding(.top, card ? 2 : 8)
            .padding(.bottom, 8)
    }
}

struct CardStyle: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 6)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 18).fill(Color.primary.opacity(0.055)))
            .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Color.primary.opacity(0.13), lineWidth: 1))
            .shadow(color: .black.opacity(0.08), radius: 8, y: 2)
    }
}

// Shown only near a limit: easy to ignore. Hovering over it or clicking it
// says when it resets (a tooltip didn't reliably show in this window).
struct UsageBadge: View {
    let model: ChatModel
    @State private var showing = false
    @State private var hoverOpen: DispatchWorkItem?
    // Opened by hovering: closes again when the pointer leaves (a click keeps it open).
    @State private var byHover = false

    var body: some View {
        let notes = model.usageNotes
        if !notes.isEmpty {
            HStack(spacing: 3) {
                Image(systemName: "gauge.with.dots.needle.67percent")
                Text(notes.map(\.badge).joined(separator: " · "))
            }
            .font(.system(size: 11))
            // A pale orange from 90% (5-hour or weekly): noticeable without
            // shouting; red from 95% or at the limit.
            .foregroundStyle(notes.contains(where: \.isCritical)
                ? Color(red: 1.0, green: 0.42, blue: 0.40).opacity(0.95)
                : Color(red: 1.0, green: 0.80, blue: 0.62).opacity(0.85))
            .frame(height: 28)
            .padding(.trailing, 2)
            .contentShape(Rectangle())
            .onTapGesture { hoverOpen?.cancel(); byHover = false; showing.toggle() }
            .onHover { inside in
                hoverOpen?.cancel()
                guard inside else {
                    if byHover { showing = false; byHover = false }
                    return
                }
                let open = DispatchWorkItem { if !showing { byHover = true; showing = true } }
                hoverOpen = open
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: open)
            }
            .popover(isPresented: $showing, arrowEdge: .top) {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(notes, id: \.provider) { UsageDetails(usage: $0) }
                }
                .padding(12)
                .frame(width: 260, alignment: .leading)
            }
        }
    }
}

// One provider's limits: how much is used, and when each resets.
struct UsageDetails: View {
    let usage: Usage

    private static func when(_ date: Date, withDay: Bool) -> String {
        let f = DateFormatter()
        f.timeStyle = .short
        if withDay, !Calendar.current.isDateInToday(date) { f.setLocalizedDateFormatFromTemplate("EEE j:mm") }
        let r = RelativeDateTimeFormatter()
        r.unitsStyle = .short
        return "\(f.string(from: date)) (\(r.localizedString(for: date, relativeTo: Date())))"
    }

    var body: some View {
        let u = usage
        VStack(alignment: .leading, spacing: 4) {
            Text(u.isExhausted ? "\(u.provider.name) usage limit reached" : "\(u.provider.name) usage")
                .font(.system(size: 12, weight: .semibold))
            // At the limit: when it can be used again (the weekly limit's
            // reset when that's the one used up).
            if u.isExhausted, let back = ((u.weekPercent ?? 0) >= 100 && u.weekIsCurrent ? u.weekResetsAt : u.resetsAt) {
                Text("Available again \(Self.when(back, withDay: true))").font(.system(size: 12))
            }
            if u.isCurrent, let reset = u.resetsAt {
                Text("5-hour: \(Usage.remaining(u.fiveHourPercent)) · resets \(Self.when(reset, withDay: false))")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            if u.weekIsCurrent, let week = u.weekPercent {
                Text("Weekly: \(Usage.remaining(week))" + (u.weekResetsAt.map { " · resets \(Self.when($0, withDay: true))" } ?? ""))
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

// A view's frame on screen, for placing menus next to it.
func screenRect(_ r: CGRect) -> NSRect {
    // The window the button was clicked in: the main chat's or the side chat's.
    guard let w = (NSApp.keyWindow as? ChatPanel) ?? NSApp.windows.first(where: { $0 is ChatPanel }) else { return .zero }
    return NSRect(x: w.frame.minX + r.minX, y: w.frame.maxY - r.maxY, width: r.width, height: r.height)
}

// Opens upwards from a button: right-aligned (so submenus open to the right) or left-aligned.
func popUpAbove(_ menu: NSMenu, _ button: NSRect, alignRight: Bool) {
    let size = menu.size
    let x = alignRight ? button.maxX - size.width : button.minX
    OpenMenu.track(menu) { menu.popUp(positioning: nil, at: NSPoint(x: x, y: button.maxY + size.height + 4), in: nil) }
}

// A menu open over the chat holds the keyboard until it closes, so the open
// shortcut (⌥Space) may not reach the app. While one is open, the shortcut's
// keys are watched: pressed, the menu closes and the window hides.
enum OpenMenu {
    static weak var current: NSMenu?
    static var onShortcut: (() -> Void)?
    // A shortcut that arrives late (queued during the menu) is ignored until then.
    static var ignoreShortcutUntil = Date.distantPast

    static func track(_ menu: NSMenu, _ show: () -> Void) {
        current = menu
        var pressed = false
        let watch = Timer(timeInterval: 0.04, repeats: true) { _ in
            guard !pressed, let s = ShortcutKind.open.current, shortcutDown(s) else { return }
            pressed = true
            menu.cancelTracking()
        }
        RunLoop.main.add(watch, forMode: .common)
        show()
        watch.invalidate()
        current = nil
        if pressed {
            ignoreShortcutUntil = Date().addingTimeInterval(0.6)
            onShortcut?()
        }
    }

    private static func shortcutDown(_ s: Shortcut) -> Bool {
        guard CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(s.keyCode)) else { return false }
        let flags = NSEvent.modifierFlags.intersection([.command, .option, .shift, .control])
        return HotKeys.carbonModifiers(flags) == s.modifiers
    }
}

struct ModelMenu: View {
    @Bindable var model: ChatModel
    @State private var frame: CGRect = .zero
    @State private var hovering = false

    var body: some View {
        Button(action: show) {
            HStack(spacing: 3) {
                Text(model.modelTitle).lineLimit(1)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 8, weight: .semibold))
            }
            .font(.system(size: 12, weight: .medium))
            .padding(.leading, 6).padding(.trailing, 2)
            .frame(height: 28)
            .background(Capsule().fill(Color.primary.opacity(hovering ? 0.08 : 0)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .fixedSize()
        .help("Model")
        .onHover { hovering = $0 }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame = $0 }
    }

    private func show() {
        let menu = NSMenu()
        model.refreshConnectionsIfNeeded()
        for p in [Provider.claude, .codex] where model.connected?.contains(p) == true { addSection(p, to: menu) }
        if menu.items.isEmpty {
            menu.addItem(ClosureMenuItem(title: "Connect a provider…") { [model] in
                UserDefaults.standard.set("advanced", forKey: "settingsTab")
                model.openSettings?()
            })
            popUpAbove(menu, screenRect(frame), alignRight: true)
            return
        }
        // Hold Option: Settings… shows at the bottom (a menu can't watch keys
        // itself, so the Option key is checked while the menu is open).
        let separator = NSMenuItem.separator()
        let settings = ClosureMenuItem(title: "Settings…") { [model] in model.openSettings?() }
        menu.addItem(separator)
        menu.addItem(settings)
        let showSettings = { (on: Bool) in
            guard settings.isHidden == on else { return }
            separator.isHidden = !on
            settings.isHidden = !on
        }
        settings.isHidden = true
        separator.isHidden = true
        showSettings(NSEvent.modifierFlags.contains(.option))
        let watch = Timer(timeInterval: 0.05, repeats: true) { _ in showSettings(NSEvent.modifierFlags.contains(.option)) }
        RunLoop.main.add(watch, forMode: .common)
        popUpAbove(menu, screenRect(frame), alignRight: true)
        watch.invalidate()
    }

    // Current models first, older ones under More; the header shows that
    // provider's usage, with the reset time on a line of its own.
    private func addSection(_ p: Provider, to menu: NSMenu) {
        let all = model.models.filter { $0.provider == p }
        guard !all.isEmpty else { return }
        menu.addItem(headerItem(p))
        let main = ModelOption.featured(all)
        let more = all.filter { !main.contains($0) }
        for m in main { menu.addItem(item(m)) }
        if !more.isEmpty {
            let sub = NSMenu()
            for m in more { sub.addItem(item(m)) }
            let moreItem = NSMenuItem(title: "More", action: nil, keyEquivalent: "")
            if more.contains(where: { $0.value == model.model }) { moreItem.state = .on }
            moreItem.submenu = sub
            menu.addItem(moreItem)
        }
    }

    // "Claude · 85% left" in the section-header style, then the reset time,
    // smaller and dimmer, on the same line.
    private func headerItem(_ p: Provider) -> NSMenuItem {
        let title = NSMutableAttributedString(string: header(p), attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: NSColor.secondaryLabelColor,
        ])
        // The reset time on a small second line of the same item: explained,
        // without making the menu wider.
        let small: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 10), .foregroundColor: NSColor.tertiaryLabelColor]
        if let u = model.usage[p], u.isCurrent, let reset = u.resetsAt {
            let f = DateFormatter()
            f.timeStyle = .short
            title.append(NSAttributedString(string: "\nresets \(f.string(from: reset))", attributes: small))
        }
        // The weekly figure on a line of its own too, so the menu stays narrow.
        if let u = model.usage[p], u.weekIsCurrent, let week = u.weekPercent {
            title.append(NSAttributedString(string: "\nweek \(Usage.remaining(week))", attributes: small))
        }
        let item = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        item.attributedTitle = title
        item.isEnabled = false
        return item
    }

    private func header(_ p: Provider) -> String {
        guard let u = model.usage[p] else { return p.name }
        if u.isExhausted { return "\(p.name) · limit" }
        guard u.isCurrent else { return p.name }
        return "\(p.name) · \(Usage.remaining(u.fiveHourPercent))"
    }

    private func item(_ m: ModelOption) -> NSMenuItem {
        let i = ClosureMenuItem(title: m.name) { model.select(model: m.value) }
        i.state = m.value == model.model ? .on : .off
        return i
    }
}

// A file an answer made or changed on disk: open it (documents and zips
// only), show it in Finder, or save a copy elsewhere; right-click for those
// and Copy.
struct MadeFileCard: View {
    let url: URL

    private var detail: String {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) }
        return [size, tildePath(url.deletingLastPathComponent().path)].compactMap { $0 }.joined(separator: " · ")
    }

    private func identity(compact: Bool) -> some View {
        HStack(spacing: 10) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                .resizable().frame(width: 32, height: 32).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(url.lastPathComponent).font(.system(size: 13, weight: .semibold))
                    .lineLimit(compact ? 2 : 1).truncationMode(.middle)
                    .textSelection(.enabled)
                Text(detail).font(.system(size: 11)).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
            }
        }
        .help(url.path)
    }

    private var actions: some View {
        HStack(spacing: 8) {
            if MadeFiles.canOpen(url) { Button("Open") { open() } }
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } label: {
                Label("Show in Finder", systemImage: "folder").labelStyle(.iconOnly)
            }
            .help("Show in Finder")
            Button("Save…") { save() }
        }
        .fixedSize()
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                identity(compact: false).frame(minWidth: 158, maxWidth: .infinity, alignment: .leading)
                actions
            }
            VStack(alignment: .leading, spacing: 8) {
                identity(compact: true).frame(maxWidth: .infinity, alignment: .leading)
                actions.frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .controlSize(.small)
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.06)))
        .contentShape(Rectangle())
        .contextMenu {
            Button("Copy") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.writeObjects([url as NSURL])
                Haptics.confirm()
            }
            if MadeFiles.canOpen(url) { Button("Open") { open() } }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            Button("Save…") { save() }
        }
    }

    private func open() {
        guard MadeFiles.canOpen(url), NSWorkspace.shared.open(url) else { return NSSound.beep() }
    }

    private func save() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = url.lastPathComponent
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        panel.canCreateDirectories = true
        panel.level = .floating + 1
        guard panel.runModal() == .OK, let dest = panel.url, dest != url else { return }
        do {
            try MadeFiles.saveCopy(from: url, to: dest)
            Haptics.confirm()
        } catch {
            NSAlert(error: error).runModal()
        }
    }
}

// Each decision covers only the request currently on screen.
struct ApprovalCard: View {
    let approval: Approval
    let provider: String
    let onAnswer: (Approval.Decision) -> Void

    private var icon: String {
        switch approval.kind {
        case .edit: return "pencil"
        case .command: return "terminal"
        case .read: return "doc.text.magnifyingglass"
        }
    }

    private var allowButton: some View {
        Button(approval.deletes ? "Allow Deletion Once" : "Allow Once") { onAnswer(.allow) }
            .buttonStyle(.borderedProminent)
            .tint(approval.deletes ? Color.red : Color.accentColor)
            .fixedSize()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Image(systemName: icon).font(.system(size: 12, weight: .semibold)).foregroundStyle(.orange)
                Text("\(provider) · \(approval.title)").font(.system(size: 13, weight: .semibold))
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
            if !approval.detail.isEmpty {
                ScrollView {
                    Text(approval.detail).font(.system(size: 11.5, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                }
                .frame(maxHeight: 120)
                .fixedSize(horizontal: false, vertical: true)
                .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.05)))
            }
            // Why it counts as deleting: the parts that do.
            if approval.deletes {
                let parts = approval.kind == .command ? Approval.deletions(approval.detail) : []
                VStack(alignment: .leading, spacing: 2) {
                    Label("This may delete files", systemImage: "trash")
                        .font(.system(size: 11, weight: .medium))
                    if parts != [approval.detail.trimmingCharacters(in: .whitespacesAndNewlines)] {
                        ForEach(Array(parts.enumerated()), id: \.offset) { _, part in
                            Text(part).font(.system(size: 10.5, design: .monospaced)).lineLimit(2)
                        }
                    }
                }
                .foregroundStyle(.red)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    Button("Deny") { onAnswer(.deny) }.fixedSize()
                    Spacer(minLength: 0)
                    allowButton
                }
                VStack(alignment: .trailing, spacing: 8) {
                    Button("Deny") { onAnswer(.deny) }
                    allowButton
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .controlSize(.small)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.orange.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.orange.opacity(0.35), lineWidth: 0.5))
    }
}

struct AttachmentStrip: View {
    // Where a chip's ✕ sits, from the chip's frame (with its 5 pt top and
    // leading padding): its top-left corner, a little larger to hit easily.
    // On the left, so the next chip slides into the removed one's place with
    // its ✕ under the pointer: many can be removed by clicking on one spot.
    static func removeRect(_ chip: CGRect) -> CGRect {
        CGRect(x: chip.minX - 2, y: chip.minY - 2, width: 21, height: 21)
    }

    let attachments: [Attachment]
    var onRemove: ((Attachment) -> Void)?
    var onRemoveAll: (() -> Void)?
    // Which chip the pointer is over, worked out here from where the chips
    // are: inside this horizontal scroll view, each chip's own hover area
    // ended up one chip to the left of the chip.
    @State private var frames: [UUID: CGRect] = [:]
    // Where the pointer is: the chip under it is worked out from the chips'
    // current places, so after a removal the next one is under it at once,
    // without moving the mouse.
    @State private var pointer: CGPoint?
    private var hovered: UUID? {
        pointer.flatMap { p in attachments.first { frames[$0.id]?.contains(p) == true }?.id }
    }
    // The strip's visible width: chips wrap onto a second row within it.
    @State private var visible: CGFloat = 0
    // The chips' height (one row or two): a sideways scroll view doesn't follow it by itself.
    @State private var contentHeight: CGFloat?
    @State private var position = ScrollPosition(edge: .leading)

    var body: some View {
        Group {
            ScrollView(.horizontal, showsIndicators: false) {
                TwoRowLayout(width: visible - 4) {
                    let hoveredID = hovered
                    ForEach(attachments) { a in
                        AttachmentChip(attachment: a, onRemove: onRemove, onRemoveAll: onRemoveAll, showRemove: hoveredID == a.id)
                            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("strip")) } action: {
                                if onRemove != nil { frames[a.id] = $0 }
                            }
                            .onDisappear { frames[a.id] = nil }
                            .id(a.id)
                            .transition(.scale(scale: 0.5).combined(with: .opacity))
                    }
                }
                .padding(.leading, 4)
                // A row added or gone: the strip grows or shrinks with the
                // chips' own spring (at once the first time).
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { h in
                    guard contentHeight != nil else { contentHeight = h; return }
                    withAnimation(.spring(duration: 0.32, bounce: 0.15)) { contentHeight = h }
                }
                // Taken off: it shrinks away and the rest slide over; added: they make room.
                .animation(.spring(duration: 0.32, bounce: 0.15), value: attachments.map(\.id))
            }
            .scrollPosition($position)
            .frame(height: contentHeight)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { visible = $0 }
            // Added ones are brought into view, so it's clear they came in:
            // to the end, once the chips have their new places (a scroll to
            // the new chip itself went where it was mid-animation, or nowhere).
            .onChange(of: attachments.count) { old, new in
                guard new > old else { return }
                for delay in [0.05, 0.35] {
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                        withAnimation(.spring(duration: 0.35, bounce: 0.1)) { position.scrollTo(edge: .trailing) }
                    }
                }
            }
        }
        .coordinateSpace(.named("strip"))
        // AppKit's own mouse tracking: it reports every move, also over the
        // pictures (SwiftUI's continuous hover stopped updating there).
        // Clicks on the ✕ shown are taken here too: SwiftUI placed the
        // left attachments' click areas off their ✕, like their hover areas.
        .overlay {
            if let onRemove {
                PointerTracker(clickRect: hovered.flatMap { frames[$0] }.map(Self.removeRect)) { p in
                    if p != pointer { pointer = p }
                } onClick: {
                    if let id = hovered, let a = attachments.first(where: { $0.id == id }) { onRemove(a) }
                }
            }
        }
    }
}

// Chips in one row if they fit the width, else in two: the first filled,
// the rest below. Too many for two rows: halved between them, wider than
// the strip, which then scrolls sideways. Never more than two rows.
struct TwoRowLayout: SwiftUI.Layout {
    var width: CGFloat
    var spacing: CGFloat = 6

    private func rows(_ sizes: [CGSize]) -> [[Int]] {
        // Prefix sums keep both wrapping passes linear for large drops.
        var ends: [CGFloat] = [0]
        for size in sizes { ends.append(ends[ends.count - 1] + size.width + spacing) }
        func span(_ range: Range<Int>) -> CGFloat {
            range.isEmpty ? 0 : ends[range.upperBound] - ends[range.lowerBound] - spacing
        }
        let all = Array(sizes.indices)
        // Two stay side by side (scrolling if wide): rows from three on.
        guard width > 0, sizes.count > 2, span(0..<sizes.count) > width else { return [all] }
        var first: [Int] = []
        for i in all {
            if !first.isEmpty, span(0..<(i + 1)) > width { break }
            first.append(i)
        }
        let rest = Array(all.dropFirst(first.count))
        if span(first.count..<sizes.count) <= width { return [first, rest] }
        // Halve by width.
        let half = span(0..<sizes.count) / 2
        var k = 1
        while k < sizes.count - 1, span(0..<k) + spacing + sizes[k].width / 2 < half { k += 1 }
        return [Array(0..<k), Array(k..<sizes.count)]
    }

    private func measure(_ subviews: LayoutSubviews) -> (rows: [[Int]], sizes: [CGSize]) {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        return (rows(sizes), sizes)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: LayoutSubviews, cache: inout ()) -> CGSize {
        let (rows, sizes) = measure(subviews)
        var w: CGFloat = 0, h: CGFloat = 0
        for (k, r) in rows.enumerated() where !r.isEmpty {
            w = max(w, r.map { sizes[$0].width }.reduce(0, +) + spacing * CGFloat(r.count - 1))
            h += (r.map { sizes[$0].height }.max() ?? 0) + (k > 0 ? spacing : 0)
        }
        return CGSize(width: w, height: h)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: LayoutSubviews, cache: inout ()) {
        let (rows, sizes) = measure(subviews)
        var y = bounds.minY
        for r in rows where !r.isEmpty {
            var x = bounds.minX
            // Bottom-aligned in their row, as the single row was.
            let rowHeight = r.map { sizes[$0].height }.max() ?? 0
            for i in r {
                subviews[i].place(at: CGPoint(x: x, y: y + rowHeight - sizes[i].height), anchor: .topLeading, proposal: .unspecified)
                x += sizes[i].width + spacing
            }
            y += rowHeight + spacing
        }
    }
}

// Reports where the pointer is over this view (top-left origin, like
// SwiftUI), or nil when it leaves. Takes clicks only inside `clickRect`.
struct PointerTracker: NSViewRepresentable {
    var clickRect: CGRect?
    let onMove: (CGPoint?) -> Void
    var onClick: (() -> Void)?

    final class TrackingView: NSView {
        var onMove: ((CGPoint?) -> Void)?
        var onClick: (() -> Void)?
        var clickRect: CGRect?
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let clickRect, let superview else { return nil }
            return clickRect.contains(convert(point, from: superview)) ? self : nil
        }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) {
            if let clickRect, clickRect.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
        }
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                           owner: self, userInfo: nil))
        }
        override func mouseMoved(with event: NSEvent) { onMove?(convert(event.locationInWindow, from: nil)) }
        override func mouseEntered(with event: NSEvent) { onMove?(convert(event.locationInWindow, from: nil)) }
        override func mouseExited(with event: NSEvent) { onMove?(nil) }
    }

    func makeNSView(context: Context) -> TrackingView {
        let v = TrackingView()
        updateNSView(v, context: context)
        return v
    }

    func updateNSView(_ v: TrackingView, context: Context) {
        v.onMove = onMove
        v.onClick = onClick
        v.clickRect = clickRect
    }
}

struct AttachmentChip: View {
    let attachment: Attachment
    var onRemove: ((Attachment) -> Void)?
    var onRemoveAll: (() -> Void)?
    // Set by AttachmentStrip, which tracks the pointer for its chips.
    var showRemove: Bool?
    @State private var hovering = false
    // A small cached copy of the image (Thumbnails), never the full image.
    @Environment(\.chatImagesActive) private var chatImagesActive
    @State private var chipVisible = false
    @State private var thumbnail: NSImage?
    @State private var thumbnailID: UUID?
    // The image can't be read: shown like a file.
    @State private var unreadable = false

    var body: some View {
        Group {
            if attachment.kind == .image && !unreadable {
                Group {
                    if chatImagesActive, let image = thumbnail ?? Thumbnails.cached(attachment.path) {
                        Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                    } else {
                        Color.primary.opacity(0.07)
                    }
                }
                .frame(width: 54, height: 54)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .onScrollVisibilityChange(threshold: 0.01) { visible in
                    chipVisible = visible
                    if visible && chatImagesActive { loadThumbnail() } else { releaseThumbnail() }
                }
                .onChange(of: chatImagesActive) { _, active in
                    if active && chipVisible { loadThumbnail() } else { releaseThumbnail() }
                }
                .onDisappear { chipVisible = false; releaseThumbnail() }
            } else {
                HStack(spacing: 6) {
                    Image(nsImage: Thumbnails.icon(attachment.path)).resizable().frame(width: 22, height: 22)
                    Text(attachment.name).font(.system(size: 12)).lineLimit(1).frame(maxWidth: 160, alignment: .leading)
                }
                .padding(.horizontal, 8)
                .frame(height: 38)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.07)))
            }
        }
        // Double-click opens the file. Only on the picture: on the remove
        // button too, every click on it waited to see if a second followed.
        .onTapGesture(count: 2) { openAttachment() }
        .overlay(alignment: onRemove == nil ? .topTrailing : .topLeading) {
            if let onRemove, showRemove ?? hovering {
                Button { onRemove(attachment) } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 14)).symbolRenderingMode(.palette)
                        .foregroundStyle(.white, .black.opacity(0.65))
                }
                .buttonStyle(.plain)
                .offset(x: -5, y: -5)
            }
        }
        // Room for the ✕ (top left) in the composer; as before in messages.
        .padding(.top, 5).padding(onRemove == nil ? .trailing : .leading, 5)
        .onHover { hovering = $0 }
        .help(attachment.name)
        .contextMenu {
            Button(attachment.kind == .image ? "Copy Image" : "Copy") { copyAttachment() }
            Button("Open") { openAttachment() }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([attachment.url]) }
            if let onRemove {
                Divider()
                Button("Remove") { onRemove(attachment) }
                if let onRemoveAll { Button("Remove All") { onRemoveAll() } }
            }
        }
    }

    private func loadThumbnail() {
        guard thumbnail == nil, thumbnailID == nil else { return }
        thumbnailID = Thumbnails.load(attachment.path) { image in
            thumbnailID = nil
            thumbnail = image
            unreadable = image == nil
        }
    }

    private func releaseThumbnail() {
        if let thumbnailID { Thumbnails.cancel(attachment.path, id: thumbnailID) }
        thumbnailID = nil
        thumbnail = nil
    }

    private func openAttachment() {
        guard attachment.isAvailable else { return NSSound.beep() }
        NSWorkspace.shared.open(attachment.url)
    }

    // An image as the picture itself (and its file); anything else as the file.
    private func copyAttachment() {
        guard attachment.isAvailable else { return NSSound.beep() }
        let pb = NSPasteboard.general
        pb.clearContents()
        var items: [NSPasteboardWriting] = []
        if attachment.kind == .image, let image = NSImage(contentsOf: attachment.url) { items.append(image) }
        items.append(attachment.url as NSURL)
        pb.writeObjects(items)
        Haptics.confirm()
    }
}

// MARK: - Messages

// The time of the latest scroll-wheel or trackpad scroll in the app.
final class WheelClock {
    var last = Date.distantPast
    private var monitor: Any?
    func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] e in
            self?.last = Date()
            return e
        }
    }
    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}

// Track the live answer outside the transcript builder. Each reveal tick
// only needs to update its row and decide whether to follow the bottom.
private struct AnswerFollower: View {
    let model: ChatModel
    let needsScroll: Bool
    let follow: () -> Void

    var body: some View {
        Color.clear.frame(width: 0, height: 0)
            // Skip observing each streamed character while the entire
            // answer fits. Crossing the bottom also triggers this observer.
            .onChange(of: needsScroll && model.revealId != nil ? model.revealed : nil) { _, text in
                if text != nil || needsScroll { follow() }
            }
    }
}

struct MessagesView: View {
    private static let rowSpacing: CGFloat = 18
    private static let documentSpace = "message document"
    @Bindable var model: ChatModel
    @State private var expandedQuestions: Set<UUID> = []
    @State private var collapsingQuestion: UUID?
    // Following the answer only while scrolled to the bottom.
    @State private var atBottom = true
    @State private var lastOffset: CGFloat = 0
    // When the user last scrolled (wheel or trackpad): a move up right after
    // is theirs; others (the room below shrinking a pixel) aren't.
    @State private var wheel = WheelClock()
    @State private var showJump = false
    @State private var fromBottom: CGFloat = 0
    @State private var viewport: CGFloat = 0
    @State private var heights: [UUID: CGFloat] = [:]
    // After sending, one smooth scroll runs; following the answer waits for it.
    @State private var followPausedUntil = Date.distantPast
    // The question rail: the question at the top of the view, and whether
    // the chat is long enough to scroll at all.
    @State private var reading = MessageReadingPosition()
    @State private var currentQuestion: UUID?
    @State private var scrollable = false

    private struct QuestionEnd: Hashable {
        let id: UUID
    }

    private enum TranscriptItem: Identifiable {
        case message(Message, hasEnd: Bool)
        case questionEnd(UUID)

        var id: AnyHashable {
            switch self {
            case let .message(message, _): AnyHashable(message.id)
            case let .questionEnd(id): AnyHashable(QuestionEnd(id: id))
            }
        }
    }

    private var transcriptItems: [TranscriptItem] {
        let messages = model.chat.messages
        var items: [TranscriptItem] = []
        items.reserveCapacity(messages.count)
        for message in messages {
            let hasEnd = message.role == .user && QuestionExcerpt.isLong(message.text)
            items.append(.message(message, hasEnd: hasEnd))
            if hasEnd { items.append(.questionEnd(message.id)) }
        }
        return items
    }

    private struct ScrollState: Equatable {
        var offset: CGFloat
        var fromBottom: CGFloat
        var viewport: CGFloat
    }

    // Room under the last exchange: a new question rises to about the middle
    // (not the very top), with space below for its answer. The room shrinks
    // as the answer grows and is gone once the exchange fills ~55% of the view.
    // The ↓ button: once a little way up while an answer is coming; when not,
    // only further up (the message box growing a line or two shrinks the
    // view, which alone shouldn't bring it up).
    private func updateJump() {
        let jump = fromBottom > (model.isRunning ? 140 : 320)
        if jump != showJump { withAnimation(.easeOut(duration: 0.18)) { showJump = jump } }
    }

    private var room: CGFloat {
        let msgs = model.chat.messages
        guard viewport > 0, let i = msgs.lastIndex(where: { $0.role == .user }) else { return 10 }
        let tail = msgs[i...]
        // Rows not measured yet count with a typical height, so the room
        // doesn't jump a frame later when they are.
        let used = tail.reduce(CGFloat(0)) { $0 + (heights[$1.id] ?? ($1.role == .user ? 40 : 24)) } + CGFloat(tail.count) * Self.rowSpacing
        return max(10, viewport * 0.55 - used)
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(transcriptItems) { item in
                        switch item {
                        case let .message(message, hasEnd):
                            messageRow(message, using: proxy)
                                .padding(.bottom, hasEnd ? 0 : Self.rowSpacing)
                        case let .questionEnd(id):
                            // Use the gap after the question itself as the scroll target.
                            Color.clear.frame(height: Self.rowSpacing)
                                .id(QuestionEnd(id: id))
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                    }
                    Color.clear.frame(height: room).id("bottom")
                }
                .background(MessageScrollViewProbe(position: reading).frame(width: 0, height: 0))
                .padding(.horizontal, 20)
                .padding(.top, 14)
                .coordinateSpace(name: Self.documentSpace)
            }
            .scrollIndicators(.never)
            .mask(EdgeFade(size: 14))
            // Find in the chat (⌘F).
            .overlay(alignment: .topTrailing) {
                if model.findQuery != nil {
                    FindBar(model: model)
                        .padding(.top, 6)
                        .padding(.trailing, 12)
                        .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .topTrailing)))
                }
            }
            .animation(.easeOut(duration: 0.15), value: model.findQuery == nil)
            .onChange(of: model.findJump?.token) {
                guard let j = model.findJump else { return }
                atBottom = false
                followPausedUntil = Date().addingTimeInterval(0.6)
                revealQuestion(j.id, anchor: UnitPoint(x: 0.5, y: j.at), using: proxy)
            }
            // One dot per question on the right: hover to read it, click to go there.
            .overlay(alignment: .trailing) {
                let questions = model.questionRail && scrollable ? model.chat.messages.filter { $0.role == .user } : []
                if model.questionRail, scrollable, questions.count >= 3 {
                    QuestionRail(questions: questions, current: currentQuestion, summaries: model.questionSummaries) { id in
                        jumpToQuestion(id, using: proxy)
                    }
                    .padding(.trailing, 3)
                    .transition(.opacity)
                    .onAppear { model.summarizeQuestions() }
                    .onChange(of: questions.count) { model.summarizeQuestions() }
                    .onChange(of: model.questionSummaries) { model.summarizeQuestions() }
                }
            }
            .onScrollGeometryChange(for: ScrollState.self) { g in
                ScrollState(offset: g.contentOffset.y, fromBottom: g.contentSize.height - g.contentOffset.y - g.containerSize.height,
                            viewport: g.containerSize.height)
            } action: { _, state in
                // Any scroll up stops following at once (it used to resume while
                // still within 40 pt of the end, pulling small scrolls back down).
                // Back down at the end, it follows again. The answer growing, or
                // the follow and chevron scrolls, only ever move down.
                // Following stops only when you scroll up (a move up just after a
                // scroll of yours; the room below shrinking a pixel isn't one).
                // It starts again once you scroll back down near the end: within
                // 200 pt, so it catches you even while the answer keeps growing.
                let byUser = Date().timeIntervalSince(wheel.last) < 0.4
                if byUser, state.offset < lastOffset - 1 {
                    atBottom = false
                } else if !atBottom, byUser, state.offset > lastOffset, state.fromBottom < 200 {
                    atBottom = true
                }
                lastOffset = state.offset
                viewport = state.viewport
                fromBottom = state.fromBottom
                let canScroll = state.offset + state.fromBottom > room + 20
                if canScroll != scrollable { withAnimation(.easeOut(duration: 0.2)) { scrollable = canScroll } }
                updateJump()
                refreshQuestion()
            }
            // Back to the bottom, once scrolled up a bit.
            .overlay(alignment: .bottom) {
                if showJump {
                    Button {
                        reading.cancelRestore()
                        atBottom = true
                        followPausedUntil = Date().addingTimeInterval(0.35)
                        withAnimation(.smooth(duration: 0.35)) { proxy.scrollTo("bottom", anchor: .bottom) }
                    } label: {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 30, height: 30)
                            .background(Circle().fill(.regularMaterial))
                            .overlay(Circle().strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
                            .shadow(color: .black.opacity(0.15), radius: 4, y: 1)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help("Scroll to the bottom")
                    .padding(.bottom, 8)
                    .transition(.opacity.combined(with: .scale(scale: 0.85)))
                }
            }
            .onAppear {
                proxy.scrollTo("bottom", anchor: .bottom)
                if model.shown { wheel.start() }
                model.onWidthResize = { phase in
                    switch phase {
                    case .began:
                        reading.capture(viewport: viewport, fromBottom: fromBottom, lastID: model.chat.messages.last?.id, room: room + Self.rowSpacing)
                        reading.scheduleRestore(using: proxy, wheel: wheel, room: { room + Self.rowSpacing })
                    case .changed:
                        reading.scheduleRestore(using: proxy, wheel: wheel, room: { room + Self.rowSpacing })
                    case .ended:
                        reading.scheduleRestore(using: proxy, wheel: wheel, room: { room + Self.rowSpacing }, finishing: true)
                    }
                }
            }
            .onChange(of: model.isRunning) { updateJump() }
            .onChange(of: model.questionRail) { refreshQuestion() }
            .onDisappear {
                wheel.stop()
                reading.cancelRestore()
                model.onWidthResize = nil
            }
            // A reply clicked: to its quote (about where it is in the message).
            .onChange(of: model.flash?.token) {
                guard let f = model.flash, let m = model.chat.messages.first(where: { $0.id == f.id }) else { return }
                atBottom = false
                followPausedUntil = Date().addingTimeInterval(0.6)
                let fraction: CGFloat
                if let mark = f.answerHighlight {
                    let blocks = MarkdownCache.shared.blocks(for: m.id, text: MadeFiles.clean(m.text))
                    let length = TextGroup.renderedText(from: blocks).length
                    fraction = max(0, min(1, CGFloat(mark.range.lowerBound) / CGFloat(max(1, length))))
                } else {
                    fraction = quoteFraction(f.quote, in: m.text)
                }
                revealQuestion(f.id, anchor: UnitPoint(x: 0.5, y: fraction), using: proxy)
            }
            .onChange(of: model.chat.messages.count) {
                // Another version of an edited question: stays exactly where it is.
                guard Date().timeIntervalSince(model.versionSwitchedAt) > 0.5 else { return }
                // A new question: once its rows are measured, one smooth scroll to
                // the bottom (the room below puts the question a little above the
                // middle). Nothing else scrolls until it's done: two scrolls at
                // once made the whole view dip and come back.
                // Sent: the answer is followed, whatever was scrolled before.
                atBottom = true
                followPausedUntil = Date().addingTimeInterval(0.5)
                let chatID = model.chat.id
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
                    guard model.chat.id == chatID, atBottom, reading.anchor == nil, !model.showingHistory else { return }
                    withAnimation(.smooth(duration: 0.4)) { proxy.scrollTo("bottom", anchor: .bottom) }
                }
            }
            .background {
                AnswerFollower(model: model, needsScroll: atBottom && fromBottom > 0.5) {
                    if atBottom, reading.anchor == nil, Date().timeIntervalSince(wheel.last) > 0.25, Date() >= followPausedUntil {
                        proxy.scrollTo("bottom", anchor: .bottom)
                    }
                }
            }
            .onChange(of: model.chat.id) {
                collapsingQuestion = nil
                expandedQuestions.removeAll()
                let currentIDs = Set(model.chat.messages.map(\.id))
                heights = heights.filter { currentIDs.contains($0.key) }
                reading.cancelRestore()
                atBottom = true
                proxy.scrollTo("bottom", anchor: .bottom)
                refreshQuestion()
            }
            // An approval card opening or closing changes the room below:
            // stay with the end of the answer, never left in empty space.
            .onChange(of: model.approval?.id) {
                guard atBottom else { return }
                let chatID = model.chat.id, approvalID = model.approval?.id
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    guard model.chat.id == chatID, model.approval?.id == approvalID,
                          atBottom, reading.anchor == nil, !model.showingHistory else { return }
                    withAnimation(.smooth(duration: 0.3)) { proxy.scrollTo("bottom", anchor: .bottom) }
                }
            }
        }
        .onChange(of: model.shown) { _, shown in
            if shown { wheel.start() } else { wheel.stop(); reading.cancelRestore() }
        }
    }

    private func messageRow(_ message: Message, using proxy: ScrollViewProxy) -> some View {
        MessageRow(model: model, message: message,
                   questionExpanded: expandedQuestions.contains(message.id),
                   onToggleQuestion: { toggleQuestion(message.id, using: proxy) })
            .id(message.id)
            .onGeometryChange(for: MessageReadingPosition.Row.self) { geometry in
                MessageReadingPosition.Row(
                    frame: geometry.frame(in: .scrollView(axis: .vertical)),
                    viewportWidth: geometry.bounds(of: .scrollView(axis: .vertical))?.width ?? 0,
                    documentY: geometry.frame(in: .named(Self.documentSpace)).minY
                )
            } action: { row in
                reading.record(row, for: message.id)
                if heights[message.id] != row.frame.height { heights[message.id] = row.frame.height }
                refreshQuestion()
            }
            .onDisappear {
                reading.forget(message.id)
                refreshQuestion()
            }
            .transition(.opacity)
    }

    private func jumpToQuestion(_ id: UUID, using proxy: ScrollViewProxy) {
        collapsingQuestion = nil
        reading.cancelRestore()
        atBottom = false
        followPausedUntil = Date().addingTimeInterval(0.6)
        guard let message = model.chat.messages.first(where: { $0.id == id }) else { return }
        if QuestionExcerpt.isLong(message.text) {
            let height = heights[id] ?? viewport * 0.53
            let tail = min(viewport * 0.45, max(52, height * 0.30) + 14)
            let anchor = UnitPoint(x: 0.5, y: tail / max(1, viewport - Self.rowSpacing))
            withAnimation(.smooth(duration: 0.32)) { proxy.scrollTo(QuestionEnd(id: id), anchor: anchor) }
        } else {
            withAnimation(.smooth(duration: 0.4)) { proxy.scrollTo(id, anchor: belowTop(id)) }
        }
    }

    private func toggleQuestion(_ id: UUID, using proxy: ScrollViewProxy) {
        guard collapsingQuestion != id else { return }
        reading.cancelRestore()
        if expandedQuestions.contains(id), reading.questionStartsAboveViewport(id) {
            // Bring the row's start into view while it still has its old
            // height. Shrinking a row under the viewport can leave the lazy
            // stack positioned in space the row no longer occupies.
            collapsingQuestion = id
            withAnimation(.smooth(duration: 0.26), completionCriteria: .removed) {
                proxy.scrollTo(id, anchor: .top)
            } completion: {
                guard collapsingQuestion == id else { return }
                collapsingQuestion = nil
                withAnimation(.smooth(duration: 0.28)) { _ = expandedQuestions.remove(id) }
            }
        } else {
            collapsingQuestion = nil
            withAnimation(.smooth(duration: 0.28)) {
                if !expandedQuestions.insert(id).inserted { expandedQuestions.remove(id) }
            }
        }
    }

    private func revealQuestion(_ id: UUID, anchor: UnitPoint, using proxy: ScrollViewProxy) {
        reading.cancelRestore()
        let chatID = model.chat.id
        if let message = model.chat.messages.first(where: { $0.id == id }), message.role == .user,
           QuestionExcerpt.isLong(message.text), expandedQuestions.insert(id).inserted {
            // Scroll after the expanded bubble has been laid out.
            DispatchQueue.main.async {
                guard model.chat.id == chatID else { return }
                withAnimation(.smooth(duration: 0.3)) { proxy.scrollTo(id, anchor: anchor) }
            }
        } else {
            withAnimation(.smooth(duration: 0.3)) { proxy.scrollTo(id, anchor: anchor) }
        }
    }

    // An anchor that leaves a message a little below the top (clear of the
    // fade there), not flush with it. An anchor at y puts the message's top
    // y · (view − message height) below the view's top.
    private func belowTop(_ id: UUID) -> UnitPoint {
        let room = viewport - (heights[id] ?? 40)
        let margin: CGFloat = 26
        return UnitPoint(x: 0.5, y: room > margin * 1.5 ? margin / room : 0)
    }

    // Coalesce row and scroll geometry callbacks from the same layout pass.
    private func refreshQuestion() {
        guard !reading.questionRefreshPending else { return }
        reading.questionRefreshPending = true
        DispatchQueue.main.async {
            reading.questionRefreshPending = false
            guard model.questionRail else { return }
            let messages = model.chat.messages
            guard let id = reading.firstVisible(in: viewport)?.id,
                  let index = messages.lastIndex(where: { $0.id == id }) else {
                currentQuestion = nil
                return
            }
            let endGap = messages.last.flatMap {
                reading.endGap(lastID: $0.id, room: room + Self.rowSpacing, viewport: viewport)
            }
            let question = (endGap ?? .infinity) <= 2 ? messages.last(where: { $0.role == .user })?.id
                : messages[...index].last(where: { $0.role == .user })?.id
            if currentQuestion != question { currentQuestion = question }
        }
    }
}

// Find in the chat: the query, "3 of 12", previous and next, close.
// Return goes to the next match (Shift-Return the previous), Escape closes.
struct FindBar: View {
    @Bindable var model: ChatModel
    @FocusState private var focused: Bool

    var body: some View {
        let count = model.findMatches.count
        // Closing ends editing, which writes the text back: ignored once closed
        // (it used to reopen the bar, empty).
        let query = Binding(get: { model.findQuery ?? "" }, set: { new in
            guard let old = model.findQuery, old != new else { return }
            model.findQuery = new
            model.findChanged()
        })
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(.tertiary)
            TextField("Find in chat", text: query)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .frame(minWidth: 44, idealWidth: 126, maxWidth: 126)
                .focused($focused)
                .onSubmit { model.findStep(NSEvent.modifierFlags.contains(.shift) ? -1 : 1); focused = true }
                .onExitCommand { model.closeFind() }
                .onKeyPress(.downArrow) { model.findStep(1); return .handled }
                .onKeyPress(.upArrow) { model.findStep(-1); return .handled }
            if !(model.findQuery ?? "").isEmpty {
                IconButton(symbol: "xmark.circle.fill", help: "Clear search", size: 11, diameter: 18) {
                    query.wrappedValue = ""
                    focused = true
                }
            }
            if !(model.findQuery ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                ViewThatFits(in: .horizontal) {
                    Text(count == 0 ? "No matches" : "\(min(model.findIndex, count - 1) + 1) of \(count)").fixedSize()
                    Text("\(count)").fixedSize()
                }
                    .font(.system(size: 11)).monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            if count > 0 {
                HStack(spacing: 0) {
                    IconButton(symbol: "chevron.up", help: "Previous (⇧↩)", size: 10.5, diameter: 22) { model.findStep(-1) }
                    IconButton(symbol: "chevron.down", help: "Next (↩)", size: 10.5, diameter: 22) { model.findStep(1) }
                }
            }
            IconButton(symbol: "xmark", help: "Close (Esc)", size: 10, diameter: 22) { model.closeFind() }
        }
        .padding(.leading, 10)
        .padding(.trailing, 4)
        .frame(height: 32)
        .background(Capsule().fill(.regularMaterial))
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.15), radius: 5, y: 1)
        .onAppear { focused = true }
        .onChange(of: model.findFocus) { focused = true }
    }
}

// The rail as a wheel: its turn (`pos`, the question at its centre, in
// fractions while it moves), and what turns it: a drag, the scroll wheel
// or trackpad, and the coasting after a flick. A class, so the scroll
// monitor and the coasting timer can turn it.
@Observable
final class RailState {
    var pos: Double = 0
    // Being turned (or coasting): the dots show as the wheel's ridges.
    var turning = false
    var hoverY: CGFloat?
    // Where a drag's pointer is: the question under it is the one shown.
    var dragY: CGFloat?
    @ObservationIgnored var count = 0
    @ObservationIgnored var step: CGFloat = 11
    // How far the wheel turns: at the first and last questions it stops
    // with them near the top or bottom (not at the centre, nor the very edge).
    private var range: ClosedRange<Double> {
        let lo = min(5, Double(count - 1) / 2)
        return lo...max(lo, Double(count - 1) - 4)
    }
    @ObservationIgnored private var lastDetent = Date.distantPast
    @ObservationIgnored private var rollBack: DispatchWorkItem?
    @ObservationIgnored private var detent = 0
    @ObservationIgnored private var monitor: Any?
    @ObservationIgnored private var coastTimer: Timer?
    @ObservationIgnored private var idle: DispatchWorkItem?
    @ObservationIgnored private var drag: (y: CGFloat, pos: Double)?
    @ObservationIgnored private var lastDrag: (pos: Double, t: Date)?
    @ObservationIgnored private var velocity: Double = 0

    // To where the wheel is: a click felt for every question passed.
    func turn(to p: Double) {
        pos = min(max(p, range.lowerBound), range.upperBound)
        let i = Int(pos.rounded())
        guard i != detent else { return }
        detent = i
        // Lighter than one per question when spun fast: at most every 90 ms.
        if Date().timeIntervalSince(lastDetent) > 0.09 {
            lastDetent = Date()
            Haptics.detent()
        }
    }

    // Turned to show a question, without clicks felt (the chat scrolled there).
    func show(_ i: Int, animated: Bool = true) {
        let p = min(max(Double(i), range.lowerBound), range.upperBound)
        detent = Int(p.rounded())
        if animated { roll(to: p) } else { pos = p }
    }

    // The pointer gone for a few seconds: it rolls back to the question
    // being read, visibly (ridges, a slow turn), so it's clear it moved.
    @ObservationIgnored private var rollBackTo: (() -> Int)?
    func scheduleRollBack(to i: @escaping () -> Int) {
        rollBack?.cancel()
        rollBackTo = i
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.hoverY == nil, self.drag == nil, self.coastTimer == nil else { return }
            let p = min(max(Double(i()), self.range.lowerBound), self.range.upperBound)
            self.detent = Int(p.rounded())
            self.roll(to: p)
        }
        rollBack = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: work)
    }

    // Turned frame by frame (not one animation from start to end, which
    // swapped the dots instead of moving them): the dots travel round,
    // easing in and out; longer the further it goes.
    @ObservationIgnored private var rollTimer: Timer?
    private func roll(to p: Double) {
        rollTimer?.invalidate()
        let from = pos, began = Date()
        let duration = 0.45 + min(0.75, abs(p - from) * 0.04)
        rollTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 120, repeats: true) { [weak self] t in
            guard let self else { t.invalidate(); return }
            let x = min(1, Date().timeIntervalSince(began) / duration)
            let eased = x < 0.5 ? 4 * x * x * x : 1 - pow(-2 * x + 2, 3) / 2
            self.pos = from + (p - from) * eased
            if x >= 1 { t.invalidate(); self.rollTimer = nil }
        }
    }

    func cancelRollBack() {
        rollBack?.cancel()
        rollBack = nil
        rollTimer?.invalidate()
        rollTimer = nil
    }

    // Comes to rest on the nearest question. Only a look: the chat stays
    // put until a dot is clicked.
    func settle() {
        coastTimer?.invalidate()
        coastTimer = nil
        idle?.cancel()
        withAnimation(.spring(duration: 0.3, bounce: 0.25)) {
            pos = min(max(pos.rounded(), range.lowerBound), range.upperBound)
            turning = false
        }
        // Flicked and left spinning: rolls back once it has rested a while.
        if hoverY == nil, let i = rollBackTo { scheduleRollBack(to: i) }
    }

    func dragChanged(_ y: CGFloat, start: CGFloat) {
        if drag == nil {
            cancelRollBack()
            coastTimer?.invalidate()
            coastTimer = nil
            drag = (start, pos)
            lastDrag = (pos, Date())
            velocity = 0
        }
        guard let d = drag else { return }
        if !turning, abs(y - d.y) < 3 { return }
        dragY = y
        if !turning { withAnimation(.easeOut(duration: 0.15)) { turning = true } }
        // Down drags the ridges down, bringing earlier questions in, as a wheel would.
        turn(to: d.pos - Double((y - d.y) / step))
        let now = Date()
        if let l = lastDrag, now.timeIntervalSince(l.t) > 0.008 {
            let v = (pos - l.pos) / now.timeIntervalSince(l.t)
            velocity = velocity * 0.4 + v * 0.6
            lastDrag = (pos, now)
        }
    }

    // A drag let go: false if it was only a click. A flick keeps it turning.
    func dragEnded() -> Bool {
        drag = nil
        dragY = nil
        guard turning else { return false }
        if let l = lastDrag, Date().timeIntervalSince(l.t) > 0.08 { velocity = 0 }
        coast()
        return true
    }

    private func coast() {
        coastTimer?.invalidate()
        guard abs(velocity) > 2 else { settle(); return }
        var last = Date()
        coastTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 120, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            let now = Date(), dt = now.timeIntervalSince(last)
            last = now
            self.velocity *= exp(-4.5 * dt)
            let before = self.pos
            self.turn(to: self.pos + self.velocity * dt)
            // Slow enough, or stopped at an end: at rest.
            if abs(self.velocity) < 2.5 || self.pos == before { self.settle() }
        }
    }

    // Scrolling over the rail turns it (not the chat); it rests once the
    // scrolling (and the trackpad's own momentum) stops.
    func startWheel() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] e in
            guard let self, self.hoverY != nil, self.count > 1 else { return e }
            self.cancelRollBack()
            self.coastTimer?.invalidate()
            self.coastTimer = nil
            if !self.turning { withAnimation(.easeOut(duration: 0.15)) { self.turning = true } }
            if e.hasPreciseScrollingDeltas {
                self.turn(to: self.pos - Double(e.scrollingDeltaY / self.step))
            } else if e.scrollingDeltaY != 0 {
                // A mouse wheel: one question a notch.
                let to = self.pos.rounded() - (e.scrollingDeltaY > 0 ? 1 : -1)
                withAnimation(.smooth(duration: 0.15)) { self.turn(to: to) }
            }
            self.idle?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.settle() }
            self.idle = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
            return nil
        }
    }

    func stop() {
        if let m = monitor { NSEvent.removeMonitor(m) }
        monitor = nil
        coastTimer?.invalidate()
        coastTimer = nil
        idle?.cancel()
    }
}

// The questions of a long chat as dots down the right edge, the one being
// read darker. Hovering shows the question; a click scrolls to it. More
// than 13 and it's a wheel around the question being read: drag it or
// scroll over it and it turns (a click felt per question), the dots
// becoming its ridges, showing the question under the pointer. Turning it
// only looks; the chat moves when a dot is clicked.
struct QuestionRail: View {
    let questions: [Message]
    let current: UUID?
    let summaries: Bool
    let go: (UUID) -> Void
    @State private var rail = RailState()
    private let maxDots = 13
    private let step: CGFloat = 11

    private var isWheel: Bool { questions.count > maxDots }
    private var height: CGFloat { CGFloat(min(questions.count, maxDots)) * step + 6 }
    private var radius: CGFloat { height / 2 - 3 }
    // The wheel's half-turn spans this many questions each way.
    private let span = 7.0

    private var currentIndex: Int {
        current.flatMap { id in questions.firstIndex { $0.id == id } } ?? questions.count - 1
    }

    // Where a question sits on the rail, and how far it faces you (1 at the
    // centre, less toward the wheel's edges); nil when out of sight.
    private func place(_ i: Int) -> (y: CGFloat, facing: CGFloat)? {
        let c = height / 2
        guard isWheel else { return (c + (CGFloat(i) - CGFloat(questions.count - 1) / 2) * step, 1) }
        let d = Double(i) - rail.pos
        // The outermost ones (smaller than the eye can tell apart) left out.
        guard abs(d) < span - 1.4 else { return nil }
        let angle = d / span * .pi / 2
        return (c + radius * CGFloat(sin(angle)), CGFloat(cos(angle)))
    }

    private func index(at y: CGFloat) -> Int {
        let c = height / 2
        let i: Double
        if isWheel {
            let angle = asin(Double(min(1, max(-1, (y - c) / radius))))
            i = rail.pos + angle / (.pi / 2) * span
        } else {
            i = Double((y - c) / step) + Double(questions.count - 1) / 2
        }
        return min(questions.count - 1, max(0, Int(i.rounded())))
    }

    private var bubbleIndex: Int? {
        (rail.dragY ?? rail.hoverY).map(index(at:))
    }

    var body: some View {
        let lo = isWheel ? max(0, Int(rail.pos) - Int(span)) : 0
        let hi = isWheel ? min(questions.count - 1, Int(rail.pos) + Int(span) + 1) : questions.count - 1
        let lit = bubbleIndex ?? currentIndex
        ZStack(alignment: .topLeading) {
            ForEach(lo...hi, id: \.self) { i in
                if let p = place(i) {
                    let on = i == lit || i == currentIndex && !rail.turning
                    let dot: CGFloat = (i == lit && rail.hoverY != nil && !rail.turning ? 7 : 5) * (isWheel ? max(0.3, p.facing) : 1)
                    // Turning: a ridge, wide at the centre and thin toward the edges.
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Color.primary.opacity((on ? 0.65 : 0.24) * Double(0.35 + 0.65 * p.facing)))
                        .frame(width: rail.turning ? (i == lit ? 11 : 8) * p.facing : dot,
                               height: rail.turning ? max(1, 2 * p.facing) : dot)
                        .clipShape(Capsule())
                        .position(x: 8, y: p.y)
                }
            }
            if let b = bubbleIndex, let p = place(b) {
                Color.clear.frame(width: 16, height: 1)
                    .overlay(alignment: .trailing) { preview(questions[b], b).offset(x: -18) }
                    .position(x: 8, y: p.y)
                    .allowsHitTesting(false)
            }
        }
        .frame(width: 16, height: height)
        .background(Capsule().fill(Color.primary.opacity(rail.turning ? 0.08 : rail.hoverY == nil ? 0 : 0.05)).padding(.horizontal, 1))
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { v in if isWheel { rail.dragChanged(v.location.y, start: v.startLocation.y) } }
            .onEnded { v in
                if isWheel, rail.dragEnded() { return }
                go(questions[index(at: v.location.y)].id)
            })
        .onContinuousHover { phase in
            switch phase {
            case .active(let p):
                rail.hoverY = p.y
                NSCursor.pointingHand.set()
            case .ended:
                rail.hoverY = nil
                NSCursor.arrow.set()
            }
        }
        .animation(.easeOut(duration: 0.12), value: rail.hoverY == nil)
        .animation(.easeOut(duration: 0.15), value: rail.turning)
        .onAppear {
            rail.count = questions.count
            rail.step = step
            rail.show(currentIndex, animated: false)
            rail.startWheel()
        }
        .onDisappear { rail.stop() }
        // Follows the chat, but never while the pointer is on it (nothing
        // moves under it); once it leaves, back to the question being read.
        .onChange(of: current) {
            if !rail.turning, rail.hoverY == nil { rail.cancelRollBack(); rail.show(currentIndex) }
        }
        .onChange(of: rail.hoverY == nil) {
            if rail.hoverY == nil, isWheel {
                let questions = questions, current = current
                rail.scheduleRollBack { current.flatMap { id in questions.firstIndex { $0.id == id } } ?? questions.count - 1 }
            } else {
                rail.cancelRollBack()
            }
        }
        .onChange(of: questions.count) {
            rail.count = questions.count
            if !rail.turning { rail.show(currentIndex) }
        }
    }

    private func preview(_ q: Message, _ i: Int) -> some View {
        let text = q.text.trimmingCharacters(in: .whitespacesAndNewlines)
        // A long question: its short summary when there's one.
        let shown = summaries && text.count > ChatModel.summaryThreshold ? (q.summary ?? text)
            : !text.isEmpty ? text
            : q.replies?.first.map { $0.note.isEmpty ? "“\($0.quote)”" : $0.note } ?? (q.attachments.isEmpty ? "" : "Attachment")
        // As wide as the question needs, up to 240 pt, then wrapped.
        let width = min(240, max(90, ceil((shown as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12)]).width) + 2))
        return VStack(alignment: .leading, spacing: 3) {
            Text("Question \(i + 1) of \(questions.count)")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.tertiary)
            Text(shown)
                .font(.system(size: 12))
                .lineLimit(summaries ? 2 : 4)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(width: width, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 10).fill(.regularMaterial))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.15), radius: 5, y: 1)
        .fixedSize(horizontal: true, vertical: true)
    }
}

enum QuestionExcerpt {
    static func isLong(_ text: String) -> Bool { end(of: text) != text.endIndex }

    static func end(of text: String) -> String.Index {
        // Most questions fit in one line. Avoid walking their graphemes on
        // every frame of the answer. Non-ASCII line separators use the full path.
        if text.utf8.count <= 720 && text.utf8.allSatisfy({ $0 >= 32 && $0 < 128 }) {
            return text.endIndex
        }
        var index = text.startIndex
        var breaks = 0
        for _ in 0..<720 {
            guard index < text.endIndex else { break }
            if text[index].isNewline {
                breaks += 1
                if breaks == 10 { break }
            }
            text.formIndex(after: &index)
        }
        return index
    }
}

struct MessageRow: View {
    @Bindable var model: ChatModel
    let message: Message
    var questionExpanded = false
    var onToggleQuestion: () -> Void = {}
    @State private var hovering = false

    var body: some View {
        if message.role == .user { user } else { assistant }
    }

    private var user: some View {
        VStack(alignment: .trailing, spacing: 4) {
            if model.edits[message.id] != nil {
                ComposerBox(model: model, editing: message.id).modifier(CardStyle())
            } else {
                if !message.attachments.isEmpty {
                    ViewThatFits(in: .horizontal) {
                        if message.attachments.count <= 8 {
                            HStack(spacing: 6) {
                                ForEach(message.attachments) { AttachmentChip(attachment: $0) }
                            }
                        }
                        AttachmentStrip(attachments: message.attachments)
                    }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                }
                if let quote = message.quote {
                    ReplyChip(reply: ReplyNote(quote: quote, note: "")).frame(maxWidth: 480, alignment: .trailing)
                }
                ForEach(message.replies ?? []) { r in
                    ReplyChip(reply: r, onOpen: { model.goTo(r) }).frame(maxWidth: 480, alignment: .trailing)
                }
                if !message.text.isEmpty {
                    // Set apart from the window: a stronger gray, or the color chosen (Settings → Appearance).
                    let bubble = UserBubbleStyle.current
                    let excerptEnd = QuestionExcerpt.end(of: message.text)
                    let shortened = excerptEnd != message.text.endIndex
                    let collapsed = shortened && !questionExpanded
                    let text = collapsed ? String(message.text[..<excerptEnd]) : message.text
                    let shape = RoundedRectangle(cornerRadius: 18)
                    let bubbleText = Text(highlighted(AttributedString(text), model.highlights(message)))
                        .font(.system(size: 14))
                        .foregroundStyle(bubble.text ?? .primary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .contentTransition(.opacity)
                    VStack(alignment: .leading, spacing: 6) {
                        if shortened {
                            bubbleText.mask(EdgeFade(size: collapsed ? 19 : 0, top: 0))
                        } else {
                            bubbleText
                        }
                        if shortened {
                            let actionColor = bubble.text ?? Color.primary
                            Button(action: onToggleQuestion) {
                                HStack(spacing: 5) {
                                    Text(questionExpanded ? "Show Less" : "Show More")
                                        .contentTransition(.opacity)
                                    Image(systemName: questionExpanded ? "chevron.up" : "chevron.down")
                                        .font(.system(size: 9, weight: .bold))
                                        .accessibilityHidden(true)
                                }
                                .font(.system(size: 12, weight: .semibold))
                                .fixedSize()
                                .padding(.horizontal, 9).padding(.vertical, 5)
                                .background(actionColor.opacity(0.09), in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(actionColor)
                        }
                    }
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .background(bubble.fill, in: shape)
                    .clipShape(shape)
                    .frame(maxWidth: 520, alignment: .trailing)
                }
                HStack(spacing: 2) {
                    // Built only while the pointer is over the message; the row keeps their space.
                    ZStack {
                        // While an answer is written: Copy and Fork on the
                        // messages before it (not on questions still queued).
                        if hovering && !model.isQueued(message.id) {
                            HStack(spacing: 2) {
                                FeedbackButton(symbol: "doc.on.doc", help: "Copy") { copy(message.text) }
                                if !model.isRunning {
                                    IconButton(symbol: "pencil", help: "Edit", size: 10, diameter: 22) { model.startEdit(message.id) }
                                }
                                // Not in a side chat: it isn't kept, so nothing to fork from.
                                if !model.isSide {
                                    FeedbackButton(symbol: "arrow.triangle.branch", help: "Fork from here: a new chat with this message to edit") {
                                        model.fork(at: message.id)
                                    }
                                }
                            }
                        }
                    }
                    if message.versionCount > 1 { VersionSwitcher(model: model, message: message) }
                    if model.isRunning, model.isQueued(message.id) {
                        Text("Queued").font(.system(size: 10)).foregroundStyle(.tertiary).padding(.horizontal, 4)
                        // Stops the answer being written (keeping what it has
                        // so far) and answers the queued question(s) now.
                        Button("Send Now") { model.stop() }
                            .buttonStyle(.plain)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 7).padding(.vertical, 2)
                            .background(Capsule().fill(Color.primary.opacity(0.07)))
                            .help("Stop the current answer and send this now")
                    }
                }
                .frame(height: 22)
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .onHover { hovering = $0 }
    }

    private var assistant: some View {
        let revealing = model.revealId == message.id
        let running = model.runningId == message.id
        // Without the <file> tags and work-folder paths: those are the cards below.
        let text = MadeFiles.clean(revealing ? model.revealed : message.text)
        return VStack(alignment: .leading, spacing: 6) {
            if let note = message.note {
                Label(note, systemImage: "arrow.left.arrow.right").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            if running && text.isEmpty {
                // Waiting for the first words: dots, unless the model says what it's doing.
                if let status = model.status { ThinkingLabel(text: status, visible: model.shown) } else { TypingDots(paused: !model.shown) }
            } else {
                if running, let status = model.status { ThinkingLabel(text: status, visible: model.shown) }
                if !text.isEmpty {
                    MarkdownView(text: text, id: message.id, fadeTail: revealing ? model.fadeTail : 0,
                                 highlights: model.highlights(message), answerHighlights: model.answerHighlights(message))
                }
            }
            // Files it made or changed (file editing), to open or save.
            if !revealing, !running {
                ForEach(MadeFiles.of(message), id: \.self) { MadeFileCard(url: $0) }
            }
            if let error = message.error, !revealing {
                MarkdownView(text: error).foregroundStyle(.red.opacity(0.85))
                // A failed answer: what fixes it, right there (not only on hover).
                let problem = AnswerProblem(error)
                if problem != .stopped, !running, !model.isRunning {
                    HStack(spacing: 6) {
                        if problem.setupFixes, let setup = model.openSetup {
                            ErrorActionButton(title: problem == .signedOut ? "Sign In…" : "Set Up…", symbol: "person.crop.circle.badge.checkmark",
                                              help: "Open setup to fix this", action: setup)
                        }
                        ErrorActionButton(title: "Try Again", symbol: "arrow.clockwise", help: "Ask for this answer again") { model.retry(message.id) }
                    }
                }
            }
            if !revealing {
                // Built only while the pointer is over the message, or for a
                // moment when the answer has just finished (then it fades);
                // the row keeps their space.
                ZStack {
                    // Finished answers keep Copy and Fork while a later one is written.
                    if (hovering && !running) || model.justFinished == message.id {
                        HStack(spacing: 2) {
                            FeedbackButton(symbol: "doc.on.doc", help: "Copy") { copy(MadeFiles.clean(message.text)) }
                            if !model.isRunning {
                                IconButton(symbol: "arrow.clockwise", help: "Try Again", size: 10, diameter: 22) { model.retry(message.id) }
                            }
                            if !model.isSide {
                                FeedbackButton(symbol: "arrow.triangle.branch", help: "Fork: a new chat up to here") {
                                    model.fork(at: message.id)
                                }
                            }
                            Text([message.model.map { ModelCatalog.shared.title($0) }, message.durationMs.map { String(format: "%.1f s", Double($0) / 1000) }]
                                .compactMap { $0 }.joined(separator: " · "))
                                .font(.system(size: 10)).foregroundStyle(.tertiary).padding(.leading, 3)
                        }
                        .transition(.opacity)
                    }
                }
                .frame(height: 22)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onHover { hovering = $0 }
    }

    private func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }
}

// A small capsule button under a failed answer (Try Again, Sign In…).
struct ErrorActionButton: View {
    let title: String
    let symbol: String
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.system(size: 11, weight: .medium))
                .padding(.horizontal, 9).padding(.vertical, 3)
                .background(Capsule().fill(Color.primary.opacity(hovering ? 0.12 : 0.07)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .help(help)
        .accessibilityLabel(Text(help))
        .onHover { hovering = $0 }
    }
}

// "‹ 2/3 ›" under an edited question: flips between its versions, each
// with the answers (and later questions) that followed it.
struct VersionSwitcher: View {
    let model: ChatModel
    let message: Message

    var body: some View {
        let count = message.versionCount
        let current = min(message.versionIndex ?? count - 1, count - 1)
        HStack(spacing: 0) {
            IconButton(symbol: "chevron.left", help: "Previous version", size: 9, diameter: 20) {
                model.showVersion(current - 1, of: message.id)
            }
            .disabled(current == 0 || model.isRunning)
            Text("\(current + 1)/\(count)")
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(.secondary)
            IconButton(symbol: "chevron.right", help: "Next version", size: 9, diameter: 20) {
                model.showVersion(current + 1, of: message.id)
            }
            .disabled(current == count - 1 || model.isRunning)
        }
    }
}

// Three dots breathing in turn, while waiting for the first words.
struct TypingDots: View {
    // While the window is hidden: no frames drawn for nobody.
    var paused = false

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: paused)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            HStack(spacing: 4) {
                ForEach(0..<3, id: \.self) { i in
                    let phase = (sin((t * 5) - Double(i) * 0.8) + 1) / 2
                    Circle().fill(Color.secondary)
                        .frame(width: 6, height: 6)
                        .opacity(0.3 + 0.6 * phase)
                        .scaleEffect(0.8 + 0.25 * phase)
                }
            }
            .frame(height: 18)
        }
    }
}

struct ThinkingLabel: View {
    let text: String
    let visible: Bool
    @State private var pulse = false

    var body: some View {
        Text(text)
            .font(.system(size: 13))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .opacity(pulse ? 0.45 : 1)
            .animation(visible ? .easeInOut(duration: 0.8).repeatForever(autoreverses: true) : nil, value: pulse)
            .onChange(of: visible, initial: true) { pulse = visible }
    }
}

// MARK: - History and temporary chat buttons

// Highlighted while History is open, like the temporary-chat button.
struct HistoryButton: View {
    let model: ChatModel
    @State private var hovering = false

    var body: some View {
        let on = model.showingHistory
        Button { model.toggleHistory() } label: {
            Image(systemName: "clock")
                .font(.system(size: 13, weight: .medium))
                .frame(width: 28, height: 28)
                .background(Circle().fill(Color.primary.opacity(on ? 0.14 : hovering ? 0.08 : 0)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(on ? Color.primary : Color.secondary)
        .help(on ? "Close History (⌘Y)" : "History (⌘Y)")
        .onHover { hovering = $0 }
    }
}

struct TemporaryButton: View {
    let model: ChatModel
    @State private var hovering = false

    var body: some View {
        let on = model.chat.isTemporary
        Button { model.toggleTemporary() } label: {
            Image(systemName: on ? "eye.slash.fill" : "eye.slash")
                .font(.system(size: 13, weight: .medium))
                .frame(width: 28, height: 28)
                .background(Circle().fill(Color.primary.opacity(on ? 0.14 : hovering ? 0.08 : 0)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(on ? Color.primary : Color.secondary)
        .help(on ? "Temporary chat: not saved to History. Click to leave (⇧⌘N)." : "Temporary Chat (⇧⌘N): not saved to History")
        .onHover { hovering = $0 }
    }
}

// MARK: - History

// The searched words in bold accent colour.
func highlighted(_ text: String, _ terms: [String]) -> AttributedString {
    var out = AttributedString(text)
    let ns = text as NSString
    for term in terms where !term.isEmpty {
        var range = NSRange(location: 0, length: ns.length)
        while true {
            let found = ns.range(of: term, options: [.caseInsensitive, .diacriticInsensitive], range: range)
            guard found.location != NSNotFound, found.length > 0, let r = Range(found, in: text),
                  let a = AttributedString.Index(r.lowerBound, within: out),
                  let b = AttributedString.Index(r.upperBound, within: out) else { break }
            out[a..<b].foregroundColor = .accentColor
            out[a..<b].font = .system(size: 12, weight: .semibold)
            let next = found.location + found.length
            range = NSRange(location: next, length: ns.length - next)
        }
    }
    return out
}

struct HistoryList: View {
    @Bindable var model: ChatModel
    @State private var query = ""
    @State private var renaming: UUID?
    @State private var newTitle = ""
    @State private var collapsed: Set<UUID> = []
    // Chosen with the arrow keys (Return opens it); until then, the open chat.
    @State private var selected: UUID?
    @FocusState private var searchFocused: Bool
    @FocusState private var renameFocused: Bool

    private struct Request: Equatable {
        let text: String
        let revision: Int
    }

    @State private var completed: Request?
    @State private var matches = [ChatStore.Hit]()
    @State private var openWhenReady: String?

    private var request: Request {
        Request(text: query.trimmingCharacters(in: .whitespacesAndNewlines),
                revision: ChatStore.shared.historySearch.revision)
    }

    @MainActor private func search(_ key: Request) async {
        guard !key.text.isEmpty else { matches = []; completed = nil; return }
        do {
            try await Task.sleep(for: .milliseconds(85))
            let scan = ChatStore.shared.searchSnapshot()
            let hits = try await scan.backgroundResults(key.text)
            guard !Task.isCancelled, request == key, model.showingHistory else { return }
            matches = hits
            completed = key
            if openWhenReady == key.text {
                openWhenReady = nil
                if let first = hits.first { model.open(first.id) }
            }
        } catch { /* A newer query or dismissed list superseded this scan. */ }
    }

    private typealias Row = HistoryItem

    private func rows() -> [Row] {
        if !request.text.isEmpty {
            guard completed == request else { return [] }
            return matches.map { Row(hit: $0, depth: 0, children: 0, isLast: false) }
        }
        return HistoryItem.group(model.history, collapsed: collapsed)
    }

    var body: some View {
        let key = request
        let waiting = !key.text.isEmpty && completed != key
        let list = rows()
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").font(.system(size: 12)).foregroundStyle(.tertiary)
                    TextField("Search chats", text: $query)
                        .textFieldStyle(.plain)
                        .font(.system(size: 13))
                        .focused($searchFocused)
                        .onSubmit {
                            if waiting { openWhenReady = key.text; return }
                            if let id = selected.flatMap({ s in list.first { $0.id == s }?.id }) ?? list.first?.id { model.open(id) }
                        }
                        .onExitCommand { model.toggleHistory() }
                        // ↑ ↓ move through the chats while typing stays in the search field.
                        .onKeyPress(.downArrow) { move(1, in: list); return .handled }
                        .onKeyPress(.upArrow) { move(-1, in: list); return .handled }
                        .onChange(of: query) { selected = nil; renaming = nil; openWhenReady = nil }
                    if !query.isEmpty {
                        IconButton(symbol: "xmark.circle.fill", help: "Clear search", size: 12, diameter: 20) {
                            query = ""
                            searchFocused = true
                        }
                    }
                }
                .padding(.horizontal, 12)
                .frame(height: 30)
                .background(Capsule().fill(Color.primary.opacity(0.035)))
                .overlay(Capsule().strokeBorder(Color.primary.opacity(searchFocused ? 0.12 : 0.06), lineWidth: 0.5))
                if model.layout != .expanded {
                    IconButton(symbol: "square.and.pencil", help: "New Chat (⌘N)") { model.newChat() }
                }
            }
            .padding(.horizontal, 12).padding(.top, model.layout == .expanded ? 0 : 10).padding(.bottom, 4)
            // Above the list, which is pulled up under it a little.
            .zIndex(1)
            if list.isEmpty {
                Text(model.history.isEmpty ? "No chats yet" : waiting ? "Searching…" : "No matches")
                    .font(.system(size: 13)).foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                List {
                    // Room inside the scroll area above the first chat, so its
                    // highlight isn't cut off at the top edge.
                    Color.clear.frame(height: 5)
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets())
                    ForEach(list) { row in
                        rowView(row)
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                            .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 4))
                            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                Button(role: .destructive) { model.delete(row.id) } label: { Label("Delete", systemImage: "trash") }
                                Button { startRename(row.hit.summary) } label: { Label("Rename", systemImage: "pencil") }
                                    .tint(.gray)
                            }
                    }
                }
                .listStyle(.plain)
                // Lets the 5 pt blank first row be 5 pt (rows have their own heights).
                .environment(\.defaultMinListRowHeight, 0)
                .scrollContentBackground(.hidden)
                .scrollIndicators(.never)
                .contentMargins(.horizontal, 8, for: .scrollContent)
                // A short fade at the top, ending before the first chat.
                .mask(EdgeFade(top: 4))
                // Up by the room added inside, so the gap under the search
                // field stays as it was.
                .padding(.top, -2)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .onChange(of: selected) {
                    if let selected { withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(selected) } }
                }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .task(id: key) { await search(key) }
        .onAppear {
            // Type to search straight away.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { searchFocused = true }
        }
    }

    @ViewBuilder
    private func rowView(_ row: Row) -> some View {
        let item = row.hit.summary
        HStack(spacing: 0) {
            if row.depth > 0 {
                // The tree line on the left, as in Claude's sidebar.
                ZStack(alignment: .topLeading) {
                    Rectangle().fill(Color.primary.opacity(0.18)).frame(width: 1)
                        .frame(maxHeight: row.isLast ? 16 : .infinity, alignment: .top)
                    Rectangle().fill(Color.primary.opacity(0.18)).frame(width: 8, height: 1).offset(y: 16)
                }
                .frame(width: 18, alignment: .leading)
                .padding(.leading, 12)
            }
            if renaming == item.id {
                TextField("Title", text: $newTitle)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .focused($renameFocused)
                    .padding(.horizontal, 10).frame(height: 32)
                    .background(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor.opacity(0.6)))
                    .onSubmit { model.rename(item.id, to: newTitle); renaming = nil; searchFocused = true }
                    .onExitCommand { renaming = nil; searchFocused = true }
            } else {
                HistoryRow(model: model, hit: row.hit, children: row.children,
                           collapsed: collapsed.contains(item.id),
                           marked: item.id == (selected ?? model.chat.id),
                           onToggle: { if collapsed.contains(item.id) { collapsed.remove(item.id) } else { collapsed.insert(item.id) } },
                           onRename: { startRename(item) })
            }
        }
    }

    // From the chosen chat (or the open one, or before the first) to the next or previous.
    private func move(_ step: Int, in list: [Row]) {
        guard !list.isEmpty else { return }
        let from = list.firstIndex { $0.id == (selected ?? model.chat.id) }
        let to = from.map { $0 + step } ?? (step > 0 ? 0 : list.count - 1)
        selected = list[min(max(to, 0), list.count - 1)].id
    }

    private func startRename(_ item: ChatSummary) {
        newTitle = item.title
        renaming = item.id
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { renameFocused = true }
    }
}

struct HistoryRow: View {
    let model: ChatModel
    let hit: ChatStore.Hit
    let children: Int
    let collapsed: Bool
    // The open chat, or the one chosen with the arrow keys.
    var marked = false
    let onToggle: () -> Void
    let onRename: () -> Void
    @State private var hovering = false

    var body: some View {
        let item = hit.summary
        HStack(spacing: 4) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(highlighted(item.title.isEmpty ? "Untitled" : item.title, hit.terms))
                        .font(.system(size: 13)).lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    if children > 0 {
                        Button(action: onToggle) {
                            HStack(spacing: 3) {
                                Text("\(children)").font(.system(size: 10, weight: .medium).monospacedDigit())
                                Image(systemName: collapsed ? "chevron.right" : "chevron.down")
                                    .font(.system(size: 8, weight: .semibold))
                            }
                            .padding(.horizontal, 6).frame(height: 18)
                            .background(Capsule().fill(Color.primary.opacity(0.055)))
                            .fixedSize()
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(collapsed ? "Show \(children) forks" : "Hide forks")
                        .help(collapsed ? "Show \(children) fork\(children == 1 ? "" : "s")" : "Hide forks")
                    }
                }
                if let snippet = hit.snippet {
                    Text(highlighted(snippet, hit.terms))
                        .font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            Spacer(minLength: 6)
            // Waiting for you to allow something (file editing): a raised hand.
            // Still answering (open, or left to go on in the background): a spinner.
            let open = model.isRunning && model.chat.id == item.id
            if (open && model.approval != nil) || model.background[item.id]?.approval != nil {
                Image(systemName: "hand.raised.fill").font(.system(size: 11)).foregroundStyle(.orange)
                    .help("Waiting for you to allow a change or command")
            } else if open || model.background[item.id] != nil {
                ProgressView().controlSize(.mini).help("Answering…")
            } else {
                Text(item.updatedAt, format: .relative(presentation: .named, unitsStyle: .abbreviated)).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1).fixedSize()
            }
        }
        .padding(.leading, 10).padding(.trailing, 6).padding(.vertical, hit.snippet == nil ? 0 : 5).frame(minHeight: 32)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(hovering || marked ? 0.07 : 0)))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        // One click opens at once. (A double-click gesture here made every
        // click wait out the double-click interval before opening.)
        .onTapGesture { model.open(item.id) }
        .contextMenu {
            Button("Open") { model.open(item.id) }
            Button("Rename…") { onRename() }
            Button("Delete", role: .destructive) { model.delete(item.id) }
        }
        .help("Click to open · right-click to rename · swipe left to delete")
    }
}

// Content fades out where it slides under the header and the reply box.
struct EdgeFade: View {
    var size: CGFloat = 18
    // The top fade's height, when it differs from the bottom's.
    var top: CGFloat?

    var body: some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: top ?? size)
            Color.black
            LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: size)
        }
    }
}

// MARK: - Reasoning

let efforts = ["instant", "low", "medium", "high"]

// Where a level points on the gauge: High at three quarters as before, the
// levels beyond it in the last quarter.
func gaugeLevel(_ e: String) -> Double {
    ["instant": 0, "low": 0.25, "medium": 0.5, "high": 0.75, "xhigh": 0.84, "max": 0.92, "ultra": 1][e] ?? 0.5
}

// How hard the model thinks: a small gauge that fills with the level; a click lists the levels.
struct ReasoningButton: View {
    @Bindable var model: ChatModel
    @State private var hovering = false
    @State private var frame: CGRect = .zero

    var body: some View {
        Button(action: showMenu) {
            // Out of four steps of five, so High keeps its place on the gauge.
            EffortGauge(fraction: gaugeLevel(model.effectiveEffort))
                .frame(width: 15, height: 15)
                .frame(width: 28, height: 28)
                .background(Circle().fill(Color.primary.opacity(hovering ? 0.08 : 0)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help("Reasoning: \(effortTitle(model.effectiveEffort))" + (model.fastTier != nil ? " · Fast" : ""))
        // Fast on: a small bolt on the gauge.
        .overlay(alignment: .topTrailing) {
            if model.fastTier != nil {
                Image(systemName: "bolt.fill").font(.system(size: 7)).foregroundStyle(.secondary).offset(x: -3, y: 4)
                    .allowsHitTesting(false)
            }
        }
        .onHover { hovering = $0 }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame = $0 }
    }

    private func showMenu() {
        let menu = NSMenu()
        menu.addItem(NSMenuItem.sectionHeader(title: "Reasoning"))
        // Instant (no reasoning at all) exists only for Claude models.
        let levels = efforts.filter { $0 != "instant" || providerOf(model.model) == .claude }
        for e in levels {
            let item = ClosureMenuItem(title: effortTitle(e)) { model.effort = e }
            item.state = e == model.effectiveEffort ? .on : .off
            menu.addItem(item)
        }
        // Extra High, Max, Ultra and Fast: shown when turned on in Settings or
        // while one is chosen; otherwise there but hidden, and shown while ⌥
        // is held, also with the menu already open (as the Apple menu does).
        var extras: [NSMenuItem] = []
        let showExtras = Settings.showExtraEfforts || extraEfforts.contains(model.effort)
        for e in extraEfforts where model.option?.efforts.contains(e) ?? false {
            let item = ClosureMenuItem(title: effortTitle(e)) { model.effort = e }
            item.state = e == model.effectiveEffort ? .on : .off
            item.isHidden = !showExtras
            menu.addItem(item)
            if !showExtras { extras.append(item) }
        }
        if model.fastAvailable {
            let shown = Settings.showSpeed || model.fast
            let separator = NSMenuItem.separator()
            let fast = ClosureMenuItem(title: "Fast") { model.fast.toggle() }
            fast.image = NSImage(systemSymbolName: "bolt", accessibilityDescription: nil)
            fast.state = model.fastTier != nil ? .on : .off
            for item in [separator, fast] {
                item.isHidden = !shown
                menu.addItem(item)
                if !shown { extras.append(item) }
            }
        }
        var option: Bool?
        let watch = Timer(timeInterval: 0.03, repeats: true) { _ in
            let now = NSEvent.modifierFlags.contains(.option)
            guard now != option else { return }
            option = now
            extras.forEach { $0.isHidden = !now }
        }
        watch.fire()
        RunLoop.main.add(watch, forMode: .common)
        popUpAbove(menu, screenRect(frame), alignRight: false)
        watch.invalidate()
    }
}

final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void
    init(title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }
    required init(coder: NSCoder) { fatalError() }
    @objc private func run() { handler() }
}

// An arc open at the bottom, filled up to the level, with a needle.
struct EffortGauge: View {
    var fraction: Double

    // The scale (dim), the arc filled up to the level, and a needle with its
    // hub as one shape. The needle is turned (not redrawn), so it
    // swings to a new level along a spring.
    var body: some View {
        GeometryReader { g in
            let s = min(g.size.width, g.size.height)
            let lw = max(1.3, s * 0.095)
            let r = (s - lw) / 2
            ZStack {
                // The rest of the scale, dimmer. The filled part is drawn opaque
                // over it inside one flattened layer, so neither shows through.
                Circle().trim(from: 0, to: 2.0 / 3.0)
                    .stroke(Color.primary.opacity(0.32), style: StrokeStyle(lineWidth: lw, lineCap: .round))
                    .rotationEffect(.degrees(150))
                Circle().trim(from: 0, to: 2.0 / 3.0 * max(fraction, 0.06))
                    .stroke(Color.primary, style: StrokeStyle(lineWidth: lw, lineCap: .round))
                    .rotationEffect(.degrees(150))
                GaugeNeedle(length: r * 0.72, width: lw, hub: lw * 0.95)
                    .fill(Color.primary)
                    .rotationEffect(.degrees(150 + 240 * fraction - 270))
            }
            .frame(width: g.size.width, height: g.size.height)
            .compositingGroup()
            .opacity(0.55)
            .animation(.spring(duration: 0.45, bounce: 0.25), value: fraction)
        }
    }
}

// The hub and the needle, pointing up, as a single outline (no overlap).
struct GaugeNeedle: Shape {
    var length: CGFloat
    var width: CGFloat
    var hub: CGFloat

    func path(in rect: CGRect) -> Path {
        let c = CGPoint(x: rect.midX, y: rect.midY)
        var p = Path()
        p.addArc(center: c, radius: hub, startAngle: .degrees(-70), endAngle: .degrees(250), clockwise: false)
        p.addLine(to: CGPoint(x: c.x - width / 2, y: c.y - length))
        p.addArc(center: CGPoint(x: c.x, y: c.y - length), radius: width / 2, startAngle: .degrees(180), endAngle: .degrees(0), clockwise: false)
        p.closeSubpath()
        return p
    }
}

// Roughly how far into `text` (0 at the top, 1 at the end) `quote` is: by
// its longest stretch of words, as formulas and Markdown differ in the two.
func quoteFraction(_ quote: String, in text: String) -> CGFloat {
    let words = mathSegments(quote).filter { !$0.isMath }.map(\.text)
        .flatMap { $0.components(separatedBy: "\n") }
        .map { $0.trimmingCharacters(in: .whitespaces) }
        .max { $0.count < $1.count } ?? ""
    guard words.count >= 3, let r = text.range(of: words) else { return 0.5 }
    let n = max(text.count, 1)
    return min(1, max(0, CGFloat(text.distance(from: text.startIndex, to: r.lowerBound)) / CGFloat(n)))
}
