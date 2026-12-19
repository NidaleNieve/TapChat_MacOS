import SwiftUI
import Testing
@testable import TapChat

// The gallery samples the same eased targets as the live preview. The first
// blink happens before the gesture so the eyelid choreography stays visible.
@MainActor @Test func renderInteractions() throws {
    guard let output = ProcessInfo.processInfo.environment["TAPCHAT_PET_REVIEW"] else { return }
    _ = NSApplication.shared
    typealias Act = PetController.ActKind
    let new = Act.directGestures + Act.tapReplies + Act.strokeGestures + Act.quietFaces + Act.landingGestures
    let reference: [Act] = [.leafSpring, .cheekRipple, .noseScrunch, .pawTap, .bellyPop, .toeFlick, .crookedSmile]
    let look = PetLook.default
    let begin = Date(timeIntervalSinceReferenceDate: 0)
    for kind in new + reference {
        try autoreleasepool {
            var motion = PetPreviewMotion()
            var event = PetPreviewReaction(.pet, date: begin)
            event.stroke = PetStrokeResponse(kind: kind, side: 1)
            let seconds = PetController.duration(kind) + 0.38
            var poses = [PetPose]()
            for index in -16...117 {
                let date = begin.addingTimeInterval(seconds * Double(index) / 117)
                let frame = motion.frame(now: date, reaction: event, energy: 0, pace: 1, farewell: nil, tracking: false)
                if index >= 0 && index % 3 == 0 { poses.append(frame.pose) }
            }
            let sheet = VStack(spacing: 0) {
                ForEach(0..<5) { row in
                    HStack(spacing: 0) {
                        ForEach(0..<8) { col in
                            PetCreature(p: poses[row * 8 + col], look: look, c: look.palette)
                                .frame(width: 168, height: 148, alignment: .bottom)
                                .offset(y: -15)
                                .clipped()
                        }
                    }
                }
            }
            let renderer = ImageRenderer(content: sheet)
            renderer.scale = 1
            let image = try #require(renderer.cgImage)
            #expect(image.width == 1344 && image.height == 740)
            let png = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
            try png.write(to: URL(fileURLWithPath: output).appendingPathComponent("\(kind).png"))
        }
    }
}

private let petBox = CGRect(x: -42, y: 0, width: 84, height: 94)
private func petHit(_ x: CGFloat, _ y: CGFloat) -> PetContact {
    PetContact(point: CGPoint(x: x, y: y), body: petBox)
}

@Test func eightZonesAndFollowUps() {
    typealias Act = PetController.ActKind
    let samples: [(CGFloat, CGFloat, PetContact.Zone, Act)] = [
        (7, 88, .crest, .crestTremble), (6, 73, .crown, .crownEcho),
        (16, 51, .eye, .eyeEcho), (22, 42, .cheek, .cheekMelt),
        (1, 42, .nose, .noseBuzz), (36, 41, .paw, .pawCatch),
        (4, 24, .belly, .bellyEncore), (18, 10, .toes, .toeDuet)
    ]
    var taps = Set<Act>(), replies = Set<Act>()
    for (x, y, zone, reply) in samples {
        let touch = petHit(x, y)
        #expect(touch.zone == zone)
        var history = PetTapHistory()
        #expect(history.choices(for: touch, at: 1) == touch.taps)
        #expect(history.choices(for: touch, at: 1.6) == [reply])
        #expect(history.choices(for: touch, at: 2) == touch.taps)
        #expect(history.choices(for: touch, at: 5) == touch.taps)
        #expect(history.choices(for: touch, at: 5.6, held: 0.5) != touch.taps)
        taps.formUnion(touch.taps); replies.insert(reply)
    }
    #expect(taps.isSuperset(of: Act.directGestures))
    #expect(replies == Set(Act.tapReplies))
    var history = PetTapHistory()
    _ = history.choices(for: petHit(22, 42), at: 0)
    #expect(history.choices(for: petHit(-22, 42), at: 1) == [.eyeRelay])
}

@Test func eyesFollowCustomizationAndGaze() {
    for side: CGFloat in [-1, 1] {
        for scale: CGFloat in [0.65, 1.4] {
            var look = PetLook.default
            look.eyeHeight = -4
            look.eyeSize = scale
            look.eyeSpacing = 1.28
            let offset = CGPoint(x: 7, y: 3)
            let point = CGPoint(x: side * look.eyeDistance + 7, y: petBox.midY + 3)
            let contact = PetContact(point: point, body: petBox, look: look, gazeOffset: offset)
            #expect(contact.zone == .eye && contact.side == side)
            look.top = "none"
            #expect(PetContact(point: CGPoint(x: 3, y: 88), body: petBox, look: look).zone == .crown)
            var t = PetTargets()
            t.applyGesture(.cheekMelt, progress: 0.5, time: 0, side: side)
            var pose = PetPose()
            for _ in 0..<20 { pose.easeExpression(t, dt: 1 / 60) }
            #expect(PetExpression(pose).cheekTint * side > 0.4)
            for _ in 0..<50 { pose.easeExpression(PetTargets(), dt: 1 / 60) }
            #expect(abs(pose.cheekTint) < 0.001)
        }
    }
}

private func stroke(_ path: [CGPoint], seconds: Double, pause: Double = 0.16) -> PetStrokeResponse? {
    var trail = PetTrail()
    var previous = path[0]
    for (i, p) in path.enumerated() {
        let time = seconds * Double(i) / Double(path.count - 1)
        let hit = petHit(p.x, p.y)
        let delta = CGPoint(x: p.x - previous.x, y: p.y - previous.y)
        trail.sample(hit, at: time, delta: delta, size: petBox.size)
        if let response = trail.response(at: time, ending: hit) { return response }
        previous = p
    }
    return trail.response(at: seconds + pause, ending: petHit(previous.x, previous.y))
}

@Test func strokesRecognizeDirectionSpeedAndPauses() {
    typealias Act = PetController.ActKind
    let lines: [(CGFloat, CGFloat, CGFloat, CGFloat, Double, Act)] = [
        (-16, 72, 16, 72, 0.25, .followSweep), (-16, 72, 16, 72, 0.55, .leafComb),
        (2, 24, 3, 52, 0.33, .chinLift), (6, 70, 5, 36, 0.29, .patBrace),
        (-25, 42, 25, 42, 0.35, .eyeRelay), (14, 38, 30, 38, 0.3, .cheekPillow),
        (37, 51, 37, 31, 0.32, .edgeTickle), (37, 31, 37, 52, 0.32, .pawSlide),
        (-20, 8, 20, 8, 0.26, .toeSweep), (1, 54, 27, 27, 0.53, .palmRest)
    ]
    for (x, y, dx, dy, duration, expected) in lines {
        let points = (0...12).map { i -> CGPoint in
            let f = CGFloat(i) / 12
            return CGPoint(x: x + (dx - x) * f, y: y + (dy - y) * f)
        }
        let forward = stroke(points, seconds: duration)
        let reverse = stroke(points.map { CGPoint(x: -$0.x, y: $0.y) }, seconds: duration)
        #expect(forward?.kind == expected && reverse?.kind == expected, "Stroke for \(expected)")
        #expect(forward?.side == -(reverse?.side ?? 0))
        #expect(stroke(points, seconds: 0.045) == nil)
    }
    let rub = (0...24).map { CGPoint(x: sin(Double($0) * .pi / 12) * 17, y: 21) }
    #expect(stroke(rub, seconds: 0.5)?.kind == .tummyFlutter)
}

@Test func circlesAndPassThroughs() {
    let path = (0...32).map { i -> CGPoint in
        let angle = Double(i) * .pi / 16
        return CGPoint(x: 12 * cos(angle), y: 42 + 12 * sin(angle))
    }
    let left = stroke(path, seconds: 0.65)
    let right = stroke(path.reversed(), seconds: 0.65)
    #expect(left == PetStrokeResponse(kind: .circleTrace, side: -1))
    #expect(right == PetStrokeResponse(kind: .circleTrace, side: 1))
    #expect(stroke([.zero, CGPoint(x: 55, y: 50)], seconds: 0.2) == nil)
    #expect(stroke(Array(repeating: path[0], count: 60), seconds: 1) == nil)
}

@Test func scaledPreviewConsumesStrokeOnlyOnce() {
    let pointer = PetPreviewPointer()
    let time = Date(timeIntervalSinceReferenceDate: 5)
    for height in [108, 200] {
        let layout = PetPreviewLayout(size: CGSize(width: 180, height: height), look: .default)
        let start = time.addingTimeInterval(Double(height))
        for i in 0...10 {
            let p = CGPoint(x: layout.hitBox.width / 2 + (CGFloat(i) - 5) * 3 * layout.scale,
                            y: layout.hitBox.height - 71 * layout.scale)
            pointer.move(to: p, layout: layout, look: .default, at: start.addingTimeInterval(Double(i) / 40))
        }
        #expect(pointer.take(at: start.addingTimeInterval(0.42))?.kind == .followSweep)
        #expect(pointer.take(at: start.addingTimeInterval(0.43)) == nil)
        pointer.leave()
    }
}

@Test func landingVarietyAndQuietMotion() {
    let soft = PetContact.landings(speed: 0, fall: 0)
    let high = PetContact.landings(speed: 100, fall: 65)
    let fast = PetContact.landings(speed: 1450, fall: 12)
    #expect(soft != high && high != fast && soft != fast)
    #expect(Set(soft + high + fast) == Set(PetController.ActKind.landingGestures))
    #expect(PetController.ActKind.circleTrace.quietAlternative != .circleTrace)
    #expect(PetController.ActKind.regainBalance.quietAlternative != .regainBalance)
}

@Test func quietCarryAndHeldPress() {
    var check = PetTargets(), kick = PetTargets(), done = PetTargets(), base = PetTargets()
    check.carried(vx: 0, vy: 0, time: 1, paused: 0.7)
    kick.carried(vx: 0, vy: 0, time: 1, paused: 1)
    done.carried(vx: 0, vy: 0, time: 1, paused: 2)
    base.carried(vx: 0, vy: 0, time: 1)
    #expect(check.armR == base.armR && check.armL > base.armL && check.lookY > base.lookY)
    #expect(kick.footL > kick.footR && kick.armR == base.armR)
    #expect(done.footL == 0 && done.footR == 0 && done.armL == base.armL)
    var tap = PetTargets(), held = PetTargets()
    petHit(22, 42).press(&tap)
    petHit(22, 42).press(&held, held: 0.8)
    #expect(tap.lean < 0 && held.lean > 0 && held.squash < tap.squash)
}

@Test func activeSlowCircleOutlastsDesktopHoverDelay() {
    var strokes = PetStrokes()
    var trail = PetTrail()
    var previous = CGPoint(x: 12, y: 42)
    var reply: PetStrokeResponse?
    for i in 0...90 {
        let t = Double(i) / 60
        let angle = 2 * Double.pi * Double(i) / 90
        let p = CGPoint(x: 12 * cos(angle), y: 42 + 12 * sin(angle))
        let delta = CGPoint(x: p.x - previous.x, y: p.y - previous.y)
        let touch = petHit(p.x, p.y)
        trail.sample(touch, at: t, delta: delta, size: petBox.size)
        strokes.sample(at: t, moved: hypot(delta.x, delta.y), delta: delta)
        previous = p
        if let response = trail.response(at: t, ending: touch) {
            reply = response
            break
        }
        if strokes.ready(at: t) {
            #expect(trail.waitingForLoop(at: t))
            #expect(!trail.waitingForLoop(at: t + 0.16))
        }
    }
    #expect(reply?.kind == .circleTrace)
    #expect(!trail.waitingForLoop(at: 2.5))
}
