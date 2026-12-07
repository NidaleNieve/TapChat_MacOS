import AppKit
import SwiftUI

struct PetPreviewReaction: Equatable {
    enum Kind { case welcome, perk, settle, pet }
    var kind: Kind
    var date: Date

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
    @State private var petted = PetPreviewReaction(.pet, date: .distantPast)

    var body: some View {
        let event = reaction.date > petted.date ? reaction : petted
        ZStack {
            PetPreviewSurface(look: look, reaction: event, energy: energy, pace: pace, active: active, farewell: farewell)
                .accessibilityHidden(true)
            Color.clear
                .frame(width: 94, height: 74)
                .contentShape(Ellipse())
                .onHover { inside in if inside { petted = .init(.pet) } }
                .onTapGesture { petted = .init(.pet) }
                .accessibilityLabel("Pet \(look.name)")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { petted = .init(.pet) }
        }
    }
}

// SwiftUI timelines pause while a native pop-up menu tracks the mouse.
// A common-mode timer updates the preview's own layer through that loop.
private struct PetPreviewSurface: NSViewRepresentable {
    let look: PetLook
    let reaction: PetPreviewReaction
    let energy: CGFloat
    let pace: Double
    let active: Bool
    let farewell: Date?

    func makeNSView(context: Context) -> Surface { Surface() }

    func updateNSView(_ view: Surface, context: Context) {
        view.look = look
        view.reaction = reaction
        view.energy = energy
        view.pace = pace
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
        var look = PetLook.default
        var reaction = PetPreviewReaction(date: .distantPast)
        var energy: CGFloat = 1
        var pace: Double = 1
        var farewell: Date?
        var active = true
        private var timer: Timer?
        private var motion = PetPreviewMotion()

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            wantsLayer = true
            updateTimer()
        }

        override func layout() {
            super.layout()
            render()
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func updateTimer() {
            guard window != nil, active else {
                timer?.invalidate()
                timer = nil
                return
            }
            guard timer == nil else { return }
            let timer = Timer(timeInterval: 1 / 24, repeats: true) { [weak self] timer in
                MainActor.assumeIsolated {
                    guard let self else { timer.invalidate(); return }
                    self.render()
                }
            }
            timer.tolerance = 0.006
            RunLoop.main.add(timer, forMode: .common)
            RunLoop.main.add(timer, forMode: .eventTracking)
            self.timer = timer
        }

        func render() {
            guard active, let layer, let window, window.isVisible, bounds.width > 0, bounds.height > 0 else { return }
            let now = Date()
            let tracking = RunLoop.current.currentMode == .eventTracking
            let frame = motion.frame(now: now, reaction: reaction, energy: energy, pace: pace,
                                     farewell: farewell, tracking: tracking)
            let width = min(bounds.width, 176)
            let height = min(bounds.height, 134)
            let renderer = ImageRenderer(content:
                ZStack {
                    PetCreature(p: frame.pose, look: look, c: look.palette)
                        .frame(width: 134, height: 107, alignment: .bottom)
                        .scaleEffect(look.top == "bunnyEars" ? 0.76 : 0.82)
                        .offset(y: -10 - frame.pose.bob)
                    if let label = frame.label {
                        Text(label).font(.system(size: 10, weight: .medium))
                            .foregroundStyle(label == "♥" ? Color.pink : Color.secondary)
                            .padding(.horizontal, 4).padding(.vertical, 2)
                            .offset(x: 48, y: -28)
                    }
                }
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
    private var previousKind: PetController.ActKind?
    private var restingUntil = Date.distantPast

    mutating func frame(now: Date, reaction: PetPreviewReaction, energy: CGFloat, pace: Double,
                        farewell: Date?, tracking: Bool) -> Frame {
        let t = now.timeIntervalSinceReferenceDate
        let dt = CGFloat(min(0.08, max(0.001, lastFrame.map { now.timeIntervalSince($0) } ?? 1 / 24)))
        lastFrame = now
        if lastReaction != reaction {
            lastReaction = reaction
            if now.timeIntervalSince(reaction.date) < 1 {
                restingUntil = .distantPast
                switch reaction.kind {
                case .welcome: start([.wave, .cheer], at: reaction.date)
                case .perk: start([.dance, .cheer, .wiggle], at: reaction.date)
                case .settle:
                    gesture = nil
                    restingUntil = now.addingTimeInterval(1.35)
                case .pet: start([.nuzzle, .giggle], at: reaction.date)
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
            if gesture == nil { start(choices, at: now) }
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
                target.applyGesture(gesture.kind, progress: progress, time: t, side: gesture.side)
                if gesture.kind == .dance || gesture.kind == .cheer {
                    hop = 8 * bell(progress) * CGFloat(abs(sin(progress * .pi * 3)))
                }
            } else if progress >= 1 {
                self.gesture = nil
            }
        }

        var opacity = 1.0
        var label: String?
        if let farewell {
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
            opacity = Self.smooth(now.timeIntervalSince(reaction.date) / 0.36)
        } else if reaction.kind == .pet && now.timeIntervalSince(reaction.date) < 0.9 {
            label = "♥"
        }
        if tracking { target.lean += CGFloat(sin(t * 3.5)) * 2.5 }

        pose.time = t
        ease(&pose.lookX, target.lookX, 12, dt); ease(&pose.lookY, target.lookY, 12, dt)
        ease(&pose.lid, target.lid, 25, dt); ease(&pose.joy, target.joy, 10, dt)
        ease(&pose.smile, target.smile, 10, dt); ease(&pose.mouth, target.mouth, 12, dt)
        ease(&pose.blush, target.blush, 10, dt); ease(&pose.squash, target.squash, 12, dt)
        ease(&pose.lean, target.lean, 10, dt); ease(&pose.sprout, target.sprout, 10, dt)
        ease(&pose.brow, target.brow, 10, dt); ease(&pose.browShow, target.browShow, 10, dt)
        ease(&pose.armL, target.armL, 12, dt); ease(&pose.armR, target.armR, 12, dt)
        ease(&pose.bob, hop, 17, dt)
        return Frame(pose: pose, label: label, opacity: opacity)
    }

    private mutating func start(_ choices: [PetController.ActKind], at date: Date) {
        guard let kind = choices.filter({ $0 != previousKind }).randomElement() ?? choices.first else { return }
        previousKind = kind
        gesture = Gesture(kind: kind, start: date, duration: .random(in: 1.4...2.05), side: Bool.random() ? 1 : -1)
    }

    private static func smooth(_ value: Double) -> Double {
        let t = min(1, max(0, value))
        return t * t * (3 - 2 * t)
    }
}
