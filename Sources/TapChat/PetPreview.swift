import AppKit
import SwiftUI

struct PetPreviewReaction: Equatable {
    enum Kind { case enter, welcome, perk, settle, pet }
    var kind: Kind
    var date: Date
    var contact: PetContact?
    var stroke: PetStrokeResponse?

    init(_ kind: Kind = .welcome, date: Date = .now) {
        self.kind = kind
        self.date = date
    }
}

struct PetPreview: View {
    let look: PetLook
    var reaction = PetPreviewReaction(date: .distantPast)
    var energy: CGFloat = 1
    var pace: Double = 1
    var active = true
    var farewell: Date?
    var departure: Date?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pointer = PetPreviewPointer()
    @State private var petted = PetPreviewReaction(.pet, date: .distantPast)

    var body: some View {
        let entering = reaction.kind == .enter && reaction.date.addingTimeInterval(0.85) > petted.date
        let event = entering || reaction.date > petted.date ? reaction : petted
        ZStack {
            PetPreviewSurface(pointer: pointer, look: look, reaction: event, energy: energy, pace: pace, active: active, farewell: farewell, departure: departure, reduceMotion: reduceMotion)
                .accessibilityHidden(true)
            GeometryReader { geo in
                let layout = PetPreviewLayout(size: geo.size, look: look)
                Color.clear
                    .contentShape(Rectangle())
                    .frame(width: layout.hitBox.width, height: layout.hitBox.height)
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let point):
                            if pointer.move(to: point, layout: layout, look: look, at: .now) {
                                petted = .init(.pet)
                            }
                        case .ended: pointer.leave()
                        }
                    }
                    .onTapGesture { point in
                        var event = PetPreviewReaction(.pet)
                        event.contact = layout.contact(point, look: look)
                        pointer.tapped(at: event.date)
                        petted = event
                    }
                    .accessibilityLabel("Pet \(look.name)")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { petted = .init(.pet) }
                    .position(x: geo.size.width / 2, y: geo.size.height / 2 + layout.hitBox.midY)
            }
        }
    }
}

// Share one transform for the bitmap and its interactive surface. The top
// can extend beyond the body without moving the eyes' and toes' hit zones.
struct PetPreviewLayout {
    let scale, baseline: CGFloat
    let hitBox: CGRect

    init(size: CGSize, look: PetLook) {
        let width = min(size.width, 176), height = min(size.height, 194)
        let editing = height > 134
        let crest: CGFloat = look.top == "bunnyEars" ? 37 : 25
        let extent = 5 + 72 * look.height + crest
        let span = 84 * look.width + 46 * look.handLength
        scale = max(0.01, min(editing ? 1.28 : (look.top == "bunnyEars" ? 0.76 : 0.82),
                              (height - 19) / extent, (width - 6) / span))
        baseline = editing ? extent * 0.45 : min(44, extent * 0.48)
        let w = 84 * look.width + 14
        hitBox = CGRect(x: -w / 2 * scale, y: (baseline - extent) * scale,
                        width: w * scale, height: (extent + 6) * scale)
    }

    func contact(_ point: CGPoint, look: PetLook) -> PetContact {
        let width = 84 * look.width
        let body = CGRect(x: -width / 2, y: -6, width: width, height: 72 * look.height + 22)
        let local = CGPoint(x: (point.x - hitBox.width / 2) / scale,
                            y: (hitBox.height - point.y) / scale - 6)
        return PetContact(point: local, body: body, look: look)
    }
}

// Accumulate samples outside SwiftUI observation. The existing display link
// checks for a pause, so a stationary hand requires no extra timer.
final class PetPreviewPointer {
    private var last: CGPoint?
    private var end: PetContact?
    private var trail = PetTrail()
    private var next = Date.distantPast
    private var leaving = false

    @discardableResult
    func move(to point: CGPoint, layout: PetPreviewLayout, look: PetLook, at date: Date) -> Bool {
        let entered = last == nil
        let from = last ?? point
        last = point
        if entered { trail = PetTrail(); leaving = false; end = nil }
        guard date >= next else { return false }
        let touch = layout.contact(point, look: look)
        let delta = CGPoint(x: (point.x - from.x) / layout.scale, y: (from.y - point.y) / layout.scale)
        trail.sample(touch, at: date.timeIntervalSinceReferenceDate, delta: delta,
                     size: CGSize(width: 84 * look.width, height: 72 * look.height + 22))
        end = touch
        return entered
    }

    func leave() {
        leaving = true
        last = nil
    }

    func tapped(at date: Date) {
        next = date.addingTimeInterval(0.65)
        trail = PetTrail()
        end = nil
    }

    func take(at date: Date) -> PetStrokeResponse? {
        guard let end else { return nil }
        let response = trail.response(at: date.timeIntervalSinceReferenceDate, ending: end, leaving: leaving)
        if response != nil || leaving {
            self.end = nil
            trail = PetTrail()
            if response != nil { next = date.addingTimeInterval(1.3) }
        }
        return response
    }
}

// SwiftUI timelines pause while a native pop-up menu tracks the mouse.
// A display link updates the preview's own layer through that loop.
private struct PetPreviewSurface: NSViewRepresentable {
    let pointer: PetPreviewPointer
    let look: PetLook
    let reaction: PetPreviewReaction
    let energy: CGFloat
    let pace: Double
    let active: Bool
    let farewell: Date?
    let departure: Date?
    let reduceMotion: Bool

    func makeNSView(context: Context) -> Surface { Surface() }

    func updateNSView(_ view: Surface, context: Context) {
        view.reduceMotion = reduceMotion
        view.pointer = pointer
        view.look = look
        view.reaction = reaction
        view.energy = energy
        view.pace = pace
        view.departure = departure
        view.farewell = farewell
        view.active = active
        view.updateTimer()
        view.render()
    }

    static func dismantleNSView(_ view: Surface, coordinator: ()) {
        view.active = false
        view.updateTimer()
    }

    final class Surface: NSView {
        var pointer: PetPreviewPointer?
        private var stroke: PetPreviewReaction?
        private var palette = PetLook.default.palette
        var look = PetLook.default {
            didSet { if look.colors != oldValue.colors { palette = look.palette } }
        }
        var reaction = PetPreviewReaction(date: .distantPast)
        var energy: CGFloat = 1
        var pace: Double = 1
        var farewell: Date?
        var active = true
        var departure: Date?
        var reduceMotion = false
        private var timer: CADisplayLink?
        private var motion = PetPreviewMotion()

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            wantsLayer = true
            let center = NotificationCenter.default
            center.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: nil)
            if let window {
                center.addObserver(self, selector: #selector(visibilityChanged(_:)), name: NSWindow.didChangeOcclusionStateNotification, object: window)
            }
            updateTimer()
        }

        override func layout() {
            super.layout()
            render()
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        @objc private func visibilityChanged(_ notification: Notification) {
            updateTimer()
            render()
        }

        func updateTimer() {
            guard window?.occlusionState.contains(.visible) == true, active else {
                timer?.invalidate()
                timer = nil
                return
            }
            guard timer == nil else { return }
            let timer = displayLink(target: self, selector: #selector(refresh))
            timer.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
            timer.add(to: .main, forMode: .common)
            self.timer = timer
        }

        @objc private func refresh() { render() }

        func render() {
            guard active, let layer, let window, window.occlusionState.contains(.visible),
                  !isHiddenOrHasHiddenAncestor, !visibleRect.isEmpty else { return }
            let now = Date()
            let tracking = RunLoop.current.currentMode == .eventTracking
            if let reply = pointer?.take(at: now), departure == nil, farewell == nil,
               reaction.kind != .enter || now.timeIntervalSince(reaction.date) > 0.85 {
                stroke = PetPreviewReaction(.pet, date: now)
                stroke?.stroke = reply
            }
            if let previous = stroke, previous.date <= reaction.date { stroke = nil }
            let frame = motion.frame(now: now, reaction: stroke ?? reaction, energy: energy, pace: pace,
                                     farewell: farewell, tracking: tracking, departure: departure, reduceMotion: reduceMotion)
            let width = min(bounds.width, 176)
            let height = min(bounds.height, 194)
            let layout = PetPreviewLayout(size: bounds.size, look: look)
            let scale = layout.scale, baseline = layout.baseline
            let renderer = ImageRenderer(content:
                ZStack {
                    PetCreature(p: frame.pose, look: look, c: palette)
                        .frame(width: 134, height: 107, alignment: .bottom)
                        .scaleEffect(scale)
                        .offset(y: (baseline - 53.5) * scale - frame.pose.bob)
                    if let label = frame.label {
                        Text(label).font(.system(size: 10, weight: .medium))
                            .foregroundStyle(label == "♥" ? Color.pink : Color.secondary)
                            .padding(.horizontal, 4).padding(.vertical, 2)
                            .offset(x: 48, y: -28)
                    }
                }
                .offset(x: frame.x)
                .opacity(frame.opacity)
                .frame(width: width, height: height)
                .environment(\.colorScheme, effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .dark : .light)
            )
            renderer.scale = window.backingScaleFactor
            guard let image = renderer.cgImage else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.contentsScale = window.backingScaleFactor
            layer.contentsGravity = .center
            layer.contents = image
            CATransaction.commit()
            if tracking { CATransaction.flush() }
        }
    }
}

struct PetPreviewMotion {
    struct Frame {
        let pose: PetPose
        let label: String?
        let opacity: Double
        let x: CGFloat
    }

    private struct Gesture {
        let kind: PetController.ActKind
        let start: Date
        let duration: Double
        let side: CGFloat
    }

    private var pose = PetPose()
    private var lastFrame: Date?
    private var nextIdle = Date.distantPast
    private var nextBlink = Date.distantPast
    private var blink = Date.distantPast
    private var lastReaction: PetPreviewReaction?
    private var gesture: Gesture?
    private var repertoire = PetRepertoire()
    private var taps = PetTapHistory()
    private var restingUntil = Date.distantPast

    mutating func frame(now: Date, reaction: PetPreviewReaction, energy: CGFloat, pace: Double,
                        farewell: Date?, tracking: Bool, departure: Date? = nil, reduceMotion: Bool = false) -> Frame {
        let t = now.timeIntervalSinceReferenceDate
        let dt = CGFloat(min(0.08, max(0.001, lastFrame.map { now.timeIntervalSince($0) } ?? 1 / 60)))
        lastFrame = now
        if lastReaction != reaction {
            lastReaction = reaction
            if now.timeIntervalSince(reaction.date) < 1 {
                restingUntil = .distantPast
                switch reaction.kind {
                case .enter: start([.wave, .bashfulWave], at: reaction.date.addingTimeInterval(0.74))
                case .welcome: start([.wave, .cheer], at: reaction.date)
                case .perk: start([.dance, .cheer, .wiggle], at: reaction.date)
                case .settle:
                    gesture = nil
                    restingUntil = now.addingTimeInterval(1.35)
                case .pet:
                    if let reply = reaction.stroke {
                        start([reply.kind], at: reaction.date, side: reply.side)
                    } else if let contact = reaction.contact {
                        let choices = taps.choices(for: contact, at: reaction.date.timeIntervalSinceReferenceDate)
                        start(choices, at: reaction.date, side: contact.side)
                    } else {
                        start([.nuzzle, .giggle, .cheekPress, .crownDip, .patBack, .slowBlink, .shyPeek, .stifleLaugh] + PetController.ActKind.touchExpressions, at: reaction.date)
                    }
                }
                nextIdle = now.addingTimeInterval(3)
            }
        }
        if now >= nextBlink {
            blink = now
            nextBlink = now.addingTimeInterval(.random(in: 2.5...5.8))
        }
        if now >= nextIdle && farewell == nil && now >= restingUntil {
            let choices: [PetController.ActKind] = energy > 1.1
                ? [.lookAround, .stretch, .wave, .wiggle, .dance]
                : [.lookAround, .stretch, .wave, .nuzzle]
            if gesture == nil { start(choices + PetController.ActKind.idleExpressions, at: now) }
            nextIdle = now.addingTimeInterval(Double.random(in: 4...8) / max(0.35, pace))
        }

        var target = PetTargets()
        target.squash = CGFloat(sin(t * 2.4)) * 0.025 * energy
        target.sprout = CGFloat(sin(t * 2.2)) * 5 * energy
        target.lookX = CGFloat(sin(t * 0.9)) * 0.35
        let blinkProgress = now.timeIntervalSince(blink) / 0.2
        target.lid = 1 - 0.95 * bell(blinkProgress)
        var hop: CGFloat = 0
        if let gesture {
            let progress = now.timeIntervalSince(gesture.start) / gesture.duration
            if (0..<1).contains(progress) {
                target.applyGesture(reduceMotion ? gesture.kind.quietAlternative : gesture.kind, progress: progress, time: t, side: gesture.side)
                if gesture.kind == .dance || gesture.kind == .cheer {
                    hop = 8 * bell(progress) * CGFloat(abs(sin(progress * .pi * 3)))
                }
            } else if progress >= 1 {
                self.gesture = nil
            }
        }

        var opacity = 1.0
        var label: String?
        var x: CGFloat = 0
        let entering = reaction.kind == .enter && now.timeIntervalSince(reaction.date) < 0.85
        if departure != nil || entering {
            let leaving = departure != nil
            let age = now.timeIntervalSince(departure ?? reaction.date)
            let progress = Self.smooth((age - (leaving ? 0.25 : 0)) / 0.85)
            if reduceMotion { opacity = leaving ? 1 - progress : progress }
            else { x = -128 * (leaving ? progress : 1 - progress) }
            let stride = reduceMotion ? 0 : sin(progress * 6 * .pi)
            target = PetTargets()
            target.lookX = leaving ? (age < 0.48 ? 0.55 : -0.85) : 0.82
            target.lean = leaving ? -7 : 6
            target.footL = 6 * max(0, stride); target.footR = 6 * max(0, -stride)
            target.armL = 20 + 18 * stride; target.armR = 20 - 18 * stride
            hop = abs(stride) * (leaving ? 3 : 6)
            target.smile = leaving ? -0.85 : 0.96
            target.lookY = leaving ? -0.5 : 0.3
            target.browShow = leaving ? 1 : 0; target.brow = leaving ? -0.9 : 0
            target.lid = leaving ? 0.68 : 1
            target.joy = leaving ? 0 : 0.78
            target.sprout = leaving ? -25 : 14 * stride
        } else if let farewell {
            let age = now.timeIntervalSince(farewell)
            target.lid = 0.65; target.smile = -0.65; target.browShow = 1
            target.brow = -0.8; target.lean = -8; target.lookY = -0.42
            target.joy = 0; target.armL = 0; target.armR = 0
            hop = 0
            opacity = 1 - Self.smooth((age - 0.17) / 0.48)
            label = "Bye…"
        } else if now < restingUntil {
            let envelope = bell(now.timeIntervalSince(reaction.date) / 1.35)
            target.lid = min(target.lid, 1 - 0.86 * envelope)
            target.lean = -6 * envelope
            target.squash += 0.075 * envelope
            target.lookY = -0.35 * envelope
        } else if reaction.kind == .welcome {
            opacity = 0.75 + 0.25 * Self.smooth(now.timeIntervalSince(reaction.date) / 0.22)
        } else if reaction.kind == .pet && now.timeIntervalSince(reaction.date) < 0.9 {
            label = "♥"
        }
        if tracking { target.lean += CGFloat(sin(t * 3.5)) * 2.5 }

        pose.time = t
        pose.easeExpression(target, dt: dt)
        ease(&pose.footL, target.footL, 22, dt); ease(&pose.footR, target.footR, 22, dt)
        ease(&pose.lookX, target.lookX, 12, dt); ease(&pose.lookY, target.lookY, 12, dt)
        ease(&pose.wide, target.wide, 12, dt)
        ease(&pose.lid, target.lid, 25, dt); ease(&pose.joy, target.joy, 10, dt)
        ease(&pose.smile, target.smile, 10, dt); ease(&pose.mouth, target.mouth, 12, dt)
        ease(&pose.tongue, target.tongue, 12, dt)
        ease(&pose.blush, target.blush, 10, dt); ease(&pose.squash, target.squash, 12, dt)
        ease(&pose.lean, target.lean, 10, dt); ease(&pose.sprout, target.sprout, 10, dt)
        ease(&pose.brow, target.brow, 10, dt); ease(&pose.browShow, target.browShow, 10, dt)
        ease(&pose.armL, target.armL, 12, dt); ease(&pose.armR, target.armR, 12, dt)
        ease(&pose.bob, reduceMotion ? 0 : hop, 17, dt)
        return Frame(pose: pose, label: label, opacity: opacity, x: x)
    }

    private mutating func start(_ choices: [PetController.ActKind], at date: Date, side: CGFloat? = nil) {
        let kind = repertoire.draw(choices)
        gesture = Gesture(kind: kind, start: date, duration: side == nil ? .random(in: 1.4...2.05) : PetController.duration(kind), side: side ?? (Bool.random() ? 1 : -1))
    }

    private static func smooth(_ value: Double) -> Double {
        let t = min(1, max(0, value))
        return t * t * (3 - 2 * t)
    }
}
