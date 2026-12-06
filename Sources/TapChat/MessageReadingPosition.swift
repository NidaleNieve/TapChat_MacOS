import AppKit
import SwiftUI

// The lazy stack measures only nearby messages. Keep their real viewport
// positions so an answer taller than the viewport still counts as visible.
final class MessageReadingPosition {
    enum Anchor {
        case bottom(UUID)
        case message(UUID, fraction: CGFloat, inset: CGFloat)
    }

    struct Row: Equatable {
        let frame: CGRect
        let viewportWidth: CGFloat
    }

    var rows: [UUID: Row] = [:]
    var questionRefreshPending = false
    weak var scrollView: NSScrollView?
    private(set) var anchor: Anchor?
    private var capturedAt = Date.distantPast
    private var restore: Task<Void, Never>?

    @MainActor func firstVisible(in viewport: CGFloat) -> (id: UUID, frame: CGRect)? {
        rows.keys.lazy.compactMap { id in
            self.frame(for: id).map { (id, $0) }
        }
        .filter { $0.1.maxY > 0 && $0.1.minY < viewport }
        .min { $0.1.minY < $1.1.minY }
    }

    @MainActor private func frame(for id: UUID) -> CGRect? {
        guard let row = rows[id] else { return nil }
        // Lazy offscreen rows can still have frames from the previous width.
        // Those coordinates belong to the old layout, even if they say the
        // row is visible at precisely the right spot.
        if let width = scrollView?.contentView.bounds.width,
           abs(row.viewportWidth - width) > 1 { return nil }
        return row.frame
    }

    @MainActor func capture(viewport: CGFloat, fromBottom: CGFloat, lastID: UUID?, room: CGFloat) {
        cancelRestore()
        capturedAt = Date()
        if let lastID, (endGap(lastID: lastID, room: room, viewport: viewport) ?? fromBottom) <= 2 {
            anchor = .bottom(lastID)
        } else if let (id, frame) = firstVisible(in: viewport) {
            // Preserve progress inside a tall answer, or the small gap above
            // the first visible message when the viewport starts between rows.
            anchor = .message(id, fraction: max(0, -frame.minY) / max(1, frame.height),
                              inset: max(0, frame.minY))
        }
    }

    @MainActor func endGap(lastID: UUID, room: CGFloat, viewport: CGFloat) -> CGFloat? {
        frame(for: lastID).map { $0.maxY + room - viewport }
    }

    func scheduleRestore(using proxy: ScrollViewProxy, wheel: WheelClock, room: @escaping () -> CGFloat, finishing: Bool = false) {
        guard let anchor else { return }
        if !finishing, restore != nil { return }
        restore?.cancel()
        restore = Task { @MainActor in
            defer { if !Task.isCancelled { restore = nil } }
            // Wait for the new width to lay out. On release, allow a few
            // additional passes for LazyVStack's estimated heights to settle.
            for attempt in 0..<(finishing ? 10 : 2) {
                try? await Task.sleep(for: .milliseconds(finishing ? (attempt == 0 ? 24 : 55) : (attempt == 0 ? 8 : 16)))
                guard !Task.isCancelled else { return }
                guard wheel.last < capturedAt else { cancelRestore(); return }
                switch anchor {
                case let .bottom(id):
                    // Pin to the measured tail. The document's estimated
                    // height can shift substantially during lazy reflow.
                    if let scrollView, let frame = frame(for: id),
                       frame.minY < scrollView.contentView.bounds.height, frame.maxY > 0 {
                        let clip = scrollView.contentView
                        let delta = frame.maxY + room() - clip.bounds.height
                        scroll(to: clip.bounds.minY + delta, in: scrollView)
                    } else {
                        proxy.scrollTo(id, anchor: .bottom)
                    }
                case let .message(id, fraction, inset):
                    // When SwiftUI reanchors to a different row during reflow,
                    // refresh the intended row's identity before using its frame.
                    if finishing, attempt == 0,
                       firstVisible(in: scrollView?.contentView.bounds.height ?? 0)?.id != id {
                        proxy.scrollTo(id, anchor: .top)
                        continue
                    }
                    if let frame = frame(for: id), frame.maxY > 0,
                       let scrollView, frame.minY < scrollView.contentView.bounds.height {
                        let delta = frame.minY + fraction * frame.height - inset
                        if abs(delta) > 1 {
                            scroll(to: scrollView.contentView.bounds.minY + delta, in: scrollView)
                        } else if firstVisible(in: scrollView.contentView.bounds.height)?.id != id {
                            proxy.scrollTo(id, anchor: .top)
                        }
                    } else {
                        // AppKit recycled the row during reflow. Realize it
                        // first, then correct its position on the next pass.
                        proxy.scrollTo(id, anchor: .top)
                    }
                }
            }
            if finishing { self.anchor = nil }
        }
    }

    @MainActor private func scroll(to y: CGFloat, in scrollView: NSScrollView) {
        let clip = scrollView.contentView
        var bounds = clip.bounds
        bounds.origin.y = y
        let target = clip.constrainBoundsRect(bounds).origin
        guard abs(target.y - clip.bounds.minY) > 0.5 else { return }
        clip.scroll(to: target)
        scrollView.reflectScrolledClipView(clip)
    }

    func cancelRestore() {
        restore?.cancel()
        restore = nil
        anchor = nil
    }
}

struct MessageScrollViewProbe: NSViewRepresentable {
    let position: MessageReadingPosition

    func makeNSView(context: Context) -> Probe {
        let view = Probe()
        view.position = position
        return view
    }

    func updateNSView(_ view: Probe, context: Context) {}

    final class Probe: NSView {
        weak var position: MessageReadingPosition?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            position?.scrollView = enclosingScrollView
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
