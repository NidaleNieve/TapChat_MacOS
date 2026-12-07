import AppKit
import SwiftUI

// The lazy stack measures only nearby messages. Keep their real viewport
// positions so an answer taller than the viewport still counts as visible.
@MainActor
final class MessageReadingPosition {
    enum Anchor {
        case bottom(UUID)
        case message(UUID, fraction: CGFloat, inset: CGFloat)
    }

    struct Row: Equatable {
        let frame: CGRect
        let viewportWidth: CGFloat
        let documentY: CGFloat
    }

    private var rows: [UUID: Row] = [:]
    private var measuredWidth: CGFloat?
    var questionRefreshPending = false
    weak var scrollView: NSScrollView?
    private(set) var anchor: Anchor?
    private var capturedAt = Date.distantPast
    private var restore: Timer?
    private var restoreTick: (() -> Void)?
    private var expires: CFTimeInterval = 0
    private var lastFallback: CFTimeInterval = 0
    private var lastFallbackWidth: CGFloat?

    func record(_ row: Row, for id: UUID) {
        if measuredWidth.map({ abs($0 - row.viewportWidth) > 0.5 }) ?? true {
            rows.removeAll(keepingCapacity: true)
            measuredWidth = row.viewportWidth
        }
        rows[id] = row
    }

    func questionStartsAboveViewport(_ id: UUID) -> Bool {
        frame(for: id).map { $0.minY < -1 } ?? false
    }

    func forget(_ id: UUID) { rows[id] = nil }

    func firstVisible(in viewport: CGFloat) -> (id: UUID, frame: CGRect)? {
        rows.keys.lazy.compactMap { id in
            self.frame(for: id).map { (id, $0) }
        }
        .filter { $0.1.maxY > 0.5 && $0.1.minY < viewport }
        .min { $0.1.minY < $1.1.minY }
    }

    private func frame(for id: UUID) -> CGRect? {
        guard let row = rows[id] else { return nil }
        // Lazy offscreen rows can still have frames from the previous width.
        // Those coordinates belong to the old layout, even if they say the
        // row is visible at precisely the right spot.
        if let width = scrollView?.contentView.bounds.width,
           abs(row.viewportWidth - width) > 1 { return nil }
        return row.frame
    }

    func capture(viewport: CGFloat, fromBottom: CGFloat, lastID: UUID?, room: CGFloat) {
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

    func endGap(lastID: UUID, room: CGFloat, viewport: CGFloat) -> CGFloat? {
        frame(for: lastID).map { $0.maxY + room - viewport }
    }

    func scheduleRestore(using proxy: ScrollViewProxy, wheel: WheelClock,
                         room: @escaping () -> CGFloat, finishing: Bool = false) {
        guard anchor != nil else { return }
        expires = CACurrentMediaTime() + (finishing ? 0.52 : 4)
        guard restore == nil else { return }

        // Frame updates can arrive after the drag callback, especially when
        // TextKit rewraps a tall row. Follow the measured anchor every display
        // interval through AppKit's tracking loop instead of racing layout
        // with a pair of fixed-delay corrections per mouse event.
        restoreTick = { [weak self] in
            guard let self else { return }
            let now = CACurrentMediaTime()
            guard now < self.expires, wheel.last < self.capturedAt else { self.cancelRestore(); return }
            self.restoreAnchor(at: now, using: proxy, room: room())
        }
        let timer = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { timer.invalidate(); return }
                self.restoreTick?()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        RunLoop.main.add(timer, forMode: .eventTracking)
        restore = timer
    }

    private func restoreAnchor(at now: CFTimeInterval, using proxy: ScrollViewProxy, room: CGFloat) {
        guard let anchor, let scrollView else { return }
        let clip = scrollView.contentView
        let viewport = clip.bounds.height
        let width = clip.bounds.width
        switch anchor {
        case let .bottom(last):
            if let row = rows[last], abs(row.viewportWidth - width) <= 1, row.frame.maxY > 0 {
                scroll(to: row.documentY + row.frame.height + room - viewport, in: scrollView)
            } else if canRequestLayout(at: now, width: width) {
                proxy.scrollTo("bottom", anchor: .bottom)
            }
        case let .message(id, fraction, inset):
            let row = rows[id]
            // When the reading position is between messages, let SwiftUI
            // locate the row by identity at each new width before using its
            // coordinates. An estimated lazy-stack offset can align the wrong
            // row to the right inset as neighboring replies reflow.
            let needsIdentity = fraction == 0 && width != lastFallbackWidth
            if !needsIdentity, let row, abs(row.viewportWidth - width) <= 1 {
                let destination = row.documentY + fraction * row.frame.height - inset
                if abs(destination - clip.bounds.minY) >= 1 || firstVisible(in: viewport)?.id == id {
                    scroll(to: destination, in: scrollView)
                    return
                }
            }
            if canRequestLayout(at: now, width: width) {
                let height = row?.frame.height ?? 0
                let available = viewport - height
                let y = abs(available) > 1 ? (inset - fraction * height) / available : 0
                proxy.scrollTo(id, anchor: UnitPoint(x: 0.5, y: y))
            }
        }
    }

    // A width change can recycle the anchor before it reports geometry.
    // Wait for one layout at this width and avoid repeating the request
    // while the lazy stack realizes the row in its new layout.
    private func canRequestLayout(at now: CFTimeInterval, width: CGFloat) -> Bool {
        guard rows.values.contains(where: { abs($0.viewportWidth - width) <= 1 }),
              width != lastFallbackWidth || now - lastFallback > 0.08 else { return false }
        lastFallback = now
        lastFallbackWidth = width
        return true
    }

    private func scroll(to y: CGFloat, in scrollView: NSScrollView) {
        let clip = scrollView.contentView
        var bounds = clip.bounds
        bounds.origin.y = y
        let target = clip.constrainBoundsRect(bounds).origin
        guard abs(target.y - clip.bounds.minY) > 0.5 else { return }
        clip.scroll(to: target)
        scrollView.reflectScrolledClipView(clip)
    }

    func cancelRestore() {
        restore?.invalidate()
        restore = nil
        anchor = nil
        restoreTick = nil
        lastFallbackWidth = nil
        lastFallback = 0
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
