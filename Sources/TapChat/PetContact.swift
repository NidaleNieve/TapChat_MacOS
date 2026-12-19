import Foundation

// Coordinates point up from the pet's feet, in a box that includes its sprout.
// Keep the same contact on press and release, even as the body compresses.
struct PetContact: Equatable {
    typealias Act = PetController.ActKind
    enum Zone: CaseIterable { case crest, crown, eye, cheek, nose, paw, belly, toes }
    let zone: Zone
    let side: CGFloat

    static func contains(_ point: CGPoint, body: CGRect, look: PetLook) -> Bool {
        if body.insetBy(dx: -4, dy: -4).contains(point) { return true }
        guard point.y > body.maxY else { return false }
        let x = abs(point.x - body.midX), y = point.y - body.maxY
        switch look.top {
        case "bunnyEars": return y < 26 && x < body.width * 0.43 && x > body.width * 0.06
        case "antenna", "sprout", "flower", "crown", "bow": return y < 12 && x < 18
        default: return false
        }
    }

    init(point: CGPoint, body: CGRect, look: PetLook = .default, gazeOffset: CGPoint = .zero) {
        let x = point.x - body.midX
        let up = (point.y - body.minY) / max(1, body.height)
        let outward = abs(x) * 2 / max(1, body.width)
        // The face sits four points above centre. Track eye edits and
        // the small displacement of the face as the pet follows the cursor.
        let dx = x - gazeOffset.x
        let eyeX = (abs(dx) - look.eyeDistance) / (6.2 * look.eyeSize)
        let eyeY = (point.y - body.midY - 4 - look.eyeHeight - gazeOffset.y) / (7.4 * look.eyeSize)
        let onEye = eyeX * eyeX + eyeY * eyeY <= 1
        side = (onEye ? dx : x) < 0 ? -1 : 1
        if up > 0.87 && look.top != "none" {
            zone = .crest
        } else if onEye {
            zone = .eye
        } else if up > 0.60 + look.eyeHeight / max(1, body.height) {
            zone = .crown
        } else if up <= 0.15 + 0.06 * (look.feetSize - 1) {
            zone = .toes
        } else if outward > 0.78 {
            zone = .paw
        } else if up < 0.32 + (look.feetSize - 1) * 0.1 {
            zone = .belly
        } else if abs(x) < 0.64 * look.eyeDistance {
            zone = .nose
        } else {
            zone = .cheek
        }
    }

    static func landings(speed: CGFloat, fall: CGFloat) -> [Act] {
        if speed > 900 { return [.regainBalance, .leafSteady] }
        if fall > 40 { return [.floorTest, .leafSteady] }
        return [.softStep, .floorTest]
    }

    var taps: [Act] {
        switch zone {
        case .crest: [.crestFlick, .crestBalance, .leafCatch, .leafFan]
        case .eye: [.lidChase, .winkTilt, .doubleBlink, .switchWink]
        case .crown: [.crownCushion, .peekUp, .leafSpring, .leafCatch, .patEcho, .leafSalute]
        case .cheek: [.cheekGlow, .cheekDimple, .cheekRipple, .winkAndWave, .cheekPress, .cheekFlutter]
        case .nose: [.noseBob, .sniffTwice, .noseScrunch, .popEyes, .doubleBlink, .roundEyes]
        case .paw: [.pawOffer, .pawSnap, .pawTap, .pawTwirl, .pawHandshake, .patBack]
        case .belly: [.bellyDrum, .puffOut, .bellyPop, .giggleHiccup, .tummyTuck, .bubbleLaugh]
        case .toes: [.toeHide, .toeSpring, .toeFlick, .heelClick, .toeRipple, .curledToes]
        }
    }

    func strokes(vertical: Bool) -> [Act] {
        switch (zone, vertical) {
        case (.crest, true): [.crestBalance, .crestTremble, .leafSpring]
        case (.crest, false): [.leafComb, .followSweep, .crestFlick]
        case (.eye, true): [.winkTilt, .eyeEcho, .slowBlink]
        case (.eye, false): [.lidChase, .eyeRelay, .doubleBlink]
        case (.crown, true): [.leafSpring, .patEcho, .crownDip, .pillowNod]
        case (.crown, false): [.leafCatch, .leafFan, .haloWobble, .gentleShake]
        case (.cheek, true): [.cheekRipple, .cheekRest, .cheekPress, .nuzzle]
        case (.cheek, false): [.winkAndWave, .switchWink, .cheekFlutter, .shyPeek]
        case (.nose, true): [.noseScrunch, .chinNest, .slowBlink, .shyTurn]
        case (.nose, false): [.popEyes, .lookBetweenPaws, .hideSmile, .softKiss]
        case (.paw, true): [.pawTap, .pawHandshake, .pawPromise, .highFive]
        case (.paw, false): [.pawTwirl, .oppositeTap, .pushBack, .bashfulWave]
        case (.belly, true): [.bellyPop, .bellyBounce, .bellyBreath, .tummyTuck]
        case (.belly, false): [.giggleHiccup, .tummyWave, .giggleFreeze, .tickleRoll]
        case (.toes, true): [.toeFlick, .toePoint, .happyKick, .curledToes]
        case (.toes, false): [.heelClick, .heelRock, .toeRipple, .bicycle]
        }
    }

    func press(_ t: inout PetTargets, held: Double = 0) {
        t.squash = 0.115
        switch zone {
        case .crest:
            t.lookY = 1; t.sprout += 31 * side; t.wide = 0.85
        case .eye:
            t.wink = side; t.lean -= 6 * side; t.cheekTint = 0.36 * side
        case .crown:
            t.squash = 0.155; t.lid = 0.15; t.sprout -= 23 * side
        case .nose:
            t.lid = 0.1; t.mouth = 0.22; t.grin = -0.4
        case .cheek:
            t.lean -= 7 * side; t.wink = side; t.blush = 0.63; t.cheekTint = 0.37 * side
        case .paw:
            t.lookX = side
            if side > 0 { t.armR = 76 } else { t.armL = 76 }
        case .belly:
            t.joy = 1; t.mouth = 0.55; t.smile = 1
        case .toes:
            t.lookY = -1; t.lean -= 6 * side
            if side > 0 { t.footR = 8 } else { t.footL = 8 }
        }
        // Let the initial squeeze soften while a click is held still.
        let settle = CGFloat(min(1, max(0, (held - 0.24) / 0.38)))
        t.squash *= 1 - 0.45 * settle
        t.smile += (0.83 - t.smile) * settle
        switch zone {
        case .crest, .crown:
            t.sprout *= 1 - 0.68 * settle; t.lookY = settle
        case .eye, .cheek:
            t.lean += 13 * side * settle
            t.cheekTint = side * (0.36 + 0.12 * settle)
        case .nose:
            t.smirk = side * settle; t.mouth *= 1 - settle
        case .paw:
            if side > 0 { t.armR += 37 * settle } else { t.armL += 37 * settle }
        case .belly:
            t.mouth *= 1 - 0.88 * settle; t.grin = 0.28 * settle
        case .toes:
            t.wink = side * settle; t.lookX = side * settle
        }
    }
}

extension PetTargets {
    // The right arm is locked to the pointer. Only the free paw and feet
    // respond to speed and changes of direction.
    mutating func carried(vx: CGFloat, vy: CGFloat, time: Double, paused: Double = 0) {
        let across = min(1, max(-1, vx / 850))
        let rise = min(1, max(0, vy / 850))
        let fall = min(1, max(0, -vy / 850))
        let kick = CGFloat(sin(time * 15)) * abs(across)
        armR = 142
        armL = 70 + CGFloat(sin(time * 7)) * 25 + 50 * fall + 22 * across - 33 * rise
        footL = 6 * fall + max(0, 7 * kick)
        footR = 6 * fall + max(0, -7 * kick)
        lookX = 0.3 + 0.7 * across; lookY = 0.7 - 1.65 * fall + 0.3 * rise
        wide = 0.8 + 0.2 * fall
        mouth = 0.25 + 0.3 * rise + 0.2 * fall
        smile = 0.5 + 0.45 * rise - 0.52 * fall
        joy = 0.88 * rise; grin = -0.44 * fall
        sprout -= 14 * across
        // Once per pause. Check the grip, then try a pair of little air steps.
        let check = bell((paused - 0.28) / 0.8)
        lookX += 0.67 * check; lookY += 0.3 * check
        armL += 54 * check; wink = -0.9 * check
        footL += 6 * bell((paused - 0.78) / 0.43)
        footR += 6 * bell((paused - 1.03) / 0.43)
        smile += 0.35 * bell((paused - 0.8) / 0.95)
    }

    mutating func contactGesture(_ kind: PetController.ActKind, progress p: Double, side s: CGFloat) {
        func pulse(_ start: Double, _ end: Double) -> CGFloat { bell((p - start) / (end - start)) }
        let first = pulse(0, 0.42), after = pulse(0.32, 1), e = bell(p)
        let wave = CGFloat(sin(p * .pi * 5)) * e
        switch kind {
        case .leafSpring:
            squash += 0.105 * first - 0.065 * after
            sprout += 32 * s * wave; lookY = after
            lid = min(lid, 1 - first); smile += 0.5 * after
        case .leafCatch:
            sprout += s * (29 * first - 15 * after); lookX = s * (first - after); lookY = e
            lean -= 6 * s * first; smile += 0.38 * after
            if s > 0 { armR = 165 * e } else { armL = 165 * e }
        case .cheekRipple:
            let press = first + 0.55 * after
            blush += 0.62 * e; wink = s * press; lean += 9 * s * press
            grin = 0.28 * after; smirk = -s * first; smile += 0.5 * e
        case .winkAndWave:
            wink = s * first; lean -= 8 * s * first; smile += 0.47 * e
            let paw = (132 + 22 * sin(p * .pi * 8)) * after
            if s > 0 { armR = paw } else { armL = paw }
        case .noseScrunch:
            lid = min(lid, 1 - first); grin = -0.45 * first
            squash += 0.12 * first; sprout += 16 * s * after
            mouth = 0.33 * after; joy = after; smile += 0.5 * after
        case .popEyes:
            wide = first; browShow = first; brow = -0.75 * first
            mouth = 0.33 * first; grin = -0.46 * first + 0.28 * after
            smile += 0.43 * after - 0.35 * first; lean += 6 * s * after
        case .pawTap:
            let tap = pulse(0.12, 0.43) + pulse(0.51, 0.83)
            let paw = 66 * e + 52 * tap
            if s > 0 { armR = paw } else { armL = paw }
            smile += 0.45 * e; lean += 8 * s * tap; lookX = s * e
        case .pawTwirl:
            let paw = 96 * e + 42 * wave
            if s > 0 { armR = paw; footL = 5 * after } else { armL = paw; footR = 5 * after }
            lookX = s * e; lean += 6 * s * wave; smile += 0.45 * after; joy = after
        case .bellyPop:
            squash -= 0.10 * first; squash += 0.11 * after
            lookY = -first; armL = 88 * after; armR = armL
            smile += 0.5 * after; joy = after; mouth = 0.38 * e
        case .giggleHiccup:
            let hic = pulse(0.64, 0.87)
            squash += 0.11 * first - 0.13 * hic
            smile += 0.48 * first; wide = hic; grin = -0.44 * hic
            mouth = 0.47 * e; joy = first; sprout -= 21 * s * hic
        case .toeFlick:
            let kick = 9 * first + 5 * after
            if s > 0 { footR = kick; armL = 77 * e } else { footL = kick; armR = 77 * e }
            lookY = -e; lean -= s * kick; smile += 0.5 * after; wink = -s * after
        case .heelClick:
            let step = first - after
            footL = 8 * max(0, -step * s); footR = 8 * max(0, step * s)
            lean -= 8 * s * step; sprout += 14 * s * step
            lookY = -first; joy = after; smile += 0.5 * after
        default: break
        }
    }
}

// One recent contact is enough. This never delays the primary click.
struct PetTapHistory {
    private var last: PetContact?
    private var when = -Double.infinity

    mutating func choices(for touch: PetContact, at time: Double, held: Double = 0) -> [PetContact.Act] {
        var next: PetContact? = touch
        defer { last = next; when = time }
        if held >= 0.35 {
            switch touch.zone {
            case .crest, .crown: return [.crownCushion, .palmRest, .leafComb]
            case .eye, .cheek: return [.cheekPillow, .cheekMelt, .slowBlink]
            case .paw: return [.pawSqueeze, .pawCatch, .pawPromise]
            case .nose: return [.sniffTwice, .chinLift, .noseBob]
            case .belly: return [.puffOut, .bellyBreath, .palmRest]
            case .toes: return [.toeHide, .toePoint, .toeDuet]
            }
        }
        guard let last, (0...2.4).contains(time - when), last.zone == touch.zone else { return touch.taps }
        // Every other tap can answer the first. A flurry still shuffles.
        next = nil
        if last.side != touch.side {
            switch touch.zone {
            case .cheek, .eye: return [.eyeRelay]
            case .paw: return [.pawSlide]
            case .toes: return [.toeSweep]
            default: break
            }
        }
        switch touch.zone {
        case .crest: return [.crestTremble]
        case .crown: return [.crownEcho]
        case .eye: return [.eyeEcho]
        case .cheek: return [.cheekMelt]
        case .nose: return [.noseBuzz]
        case .paw: return [.pawCatch]
        case .belly: return [.bellyEncore]
        case .toes: return [.toeDuet]
        }
    }
}

struct PetStrokeResponse: Equatable {
    let kind: PetContact.Act
    let side: CGFloat
}

// Bounded path summary in reference-body points. Positive y is up, including
// in the preview. Use actual pointer deltas so breathing never draws a stroke.
struct PetTrail {
    private var start: PetContact?
    private var began = 0.0, movedAt = 0.0
    private var net = CGPoint.zero, minPoint = CGPoint.zero, maxPoint = CGPoint.zero
    private var area: CGFloat = 0, distance: CGFloat = 0
    private var samples = 0

    mutating func sample(_ touch: PetContact, at time: Double, delta: CGPoint, size: CGSize) {
        guard start != nil, (0...0.32).contains(time - movedAt) else {
            self = PetTrail()
            start = touch; began = time; movedAt = time
            return
        }
        let x = delta.x * 84 / max(1, size.width), y = delta.y * 94 / max(1, size.height)
        let step = hypot(x, y)
        guard step > 0.05 else { return }
        movedAt = time
        samples += 1
        distance += step
        area += net.x * y - net.y * x
        net.x += x; net.y += y
        minPoint = CGPoint(x: min(minPoint.x, net.x), y: min(minPoint.y, net.y))
        maxPoint = CGPoint(x: max(maxPoint.x, net.x), y: max(maxPoint.y, net.y))
    }

    // Don't let the desktop hover greeting consume a curve halfway round.
    // A pause, leaving the pet, or a long continuous rub ends the grace period.
    func waitingForLoop(at time: Double) -> Bool {
        guard time - movedAt <= 0.12, time - began < 2.4 else { return false }
        let width = maxPoint.x - minPoint.x, height = maxPoint.y - minPoint.y
        return width > 6 && height > 6 && abs(area) > 0.36 * width * height
    }

    func response(at time: Double, ending end: PetContact, leaving: Bool = false) -> PetStrokeResponse? {
        let age = movedAt - began
        guard let start, age >= 0.12, samples >= 3, distance >= 12, time - movedAt < 0.31 else { return nil }
        let width = maxPoint.x - minPoint.x, height = maxPoint.y - minPoint.y
        let direction: CGFloat = net.x < 0 ? -1 : 1
        let pause = time - movedAt > 0.12 || leaving
        func reply(_ kind: PetContact.Act, _ side: CGFloat) -> PetStrokeResponse {
            PetStrokeResponse(kind: kind, side: side)
        }
        // Signed area distinguishes one loop from rubbing back and forth.
        if samples >= 8, width > 11, height > 11, distance > 42,
           hypot(net.x, net.y) < 0.42 * min(width, height), abs(area) > width * height {
            return reply(.circleTrace, area < 0 ? 1 : -1)
        }
        // A half circle also crosses the face. Give curved paths time to
        // close before a shorter, straight gesture can claim the stroke.
        if !leaving && waitingForLoop(at: time) { return nil }
        switch (start.zone, end.zone) {
        case (.cheek, .cheek), (.eye, .eye), (.eye, .cheek), (.cheek, .eye):
            if start.side != end.side && abs(net.x) > 20 { return reply(.eyeRelay, end.side) }
            if pause && !leaving { return reply(.cheekPillow, end.side) }
        case (.crest, .crest), (.crown, .crest), (.crest, .crown), (.crown, .crown):
            if abs(net.x) > 20 && (pause || abs(net.x) > 37) {
                return reply(age > 0.42 ? .leafComb : .followSweep, direction)
            }
            if net.y < -18 && age < 0.4 { return reply(.patBrace, start.side) }
        case (.crown, _), (.crest, _):
            if net.y < -24 && age < 0.45 { return reply(.patBrace, start.side) }
        case (.belly, _), (.nose, _):
            if net.y > 21 && net.y > abs(net.x) { return reply(.chinLift, end.side) }
            if start.zone == .belly && distance > 43 && width > 12 && width > height * 1.4 {
                return reply(.tummyFlutter, end.side)
            }
        case (.toes, .toes):
            if abs(net.x) > 19 { return reply(.toeSweep, direction) }
        case (.paw, _):
            if net.y > 14 { return reply(.pawSlide, start.side) }
            if distance > 17 && (pause || net.y < -16) { return reply(.edgeTickle, start.side) }
        default: break
        }
        if !leaving && pause && distance >= 32 && age > 0.38 { return reply(.palmRest, end.side) }
        return nil
    }
}
