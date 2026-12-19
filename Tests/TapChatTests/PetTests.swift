import Foundation
import Testing
@testable import TapChat

@Test func strokeEntryAndDecay() {
    var strokes = PetStrokes()
    strokes.sample(at: 0, moved: 500)
    #expect(!strokes.ready(at: 0.2))
    #expect(!strokes.active(at: 0.2))
    for i in 1...6 { strokes.sample(at: Double(i) / 10, moved: 45) }
    #expect(strokes.isRub)
    #expect(strokes.active(at: 0.65))
    #expect(!strokes.active(at: 0.89))
    strokes.consume()
    #expect(!strokes.isRub)
    #expect(!strokes.ready(at: 1))
    #expect(!strokes.ready(at: 30))
    strokes.sample(at: 31, moved: 20)
    #expect(strokes.ready(at: 31))
}

@Test func shortStrokesFollowTouch() {
    var strokes = PetStrokes()
    strokes.sample(at: 0, moved: 0)
    strokes.sample(at: 0.3, moved: 18)
    func touch(_ x: CGFloat, _ y: CGFloat) -> PetTargets {
        var t = PetTargets()
        strokes.apply(to: &t, at: 0.3, mouse: CGPoint(x: x, y: y), velocity: -300,
                      body: CGRect(x: 0, y: 0, width: 100, height: 100))
        return t
    }
    let head = touch(50, 80)
    #expect(head.lid < 1 && head.squash > 0 && head.sprout < 0)
    #expect(touch(75, 50).armR > 0 && touch(25, 50).lean < 0)
    #expect(touch(25, 15).footL > 0 && touch(25, 15).footR == 0)
}

@Test func slowFrameMatchesFourNormalSteps() {
    var slow = PetSpring(x: 0, v: -9)
    var normal = slow
    slow.step(to: 0.1, k: 320, d: 15, dt: 1.0 / 15)
    for _ in 0..<4 { normal.step(to: 0.1, k: 320, d: 15, dt: 1.0 / 60) }
    #expect(abs(slow.x - normal.x) < 1e-8)
    #expect(abs(slow.v - normal.v) < 1e-8)
}

@Test func handAnchorsAcrossLooks() {
    for width: CGFloat in [0.8, 1, 1.25] {
        var look = PetLook.default
        look.width = width
        look.height = 1 / width
        look.handLength = width
        var p = PetPose()
        p.armL = 52
        p.armR = 52
        p.squash = -0.08
        #expect(p.tip(-1, look).x == -p.tip(1, look).x)
        #expect(p.tip(-1, look).y == p.tip(1, look).y)
        p.armR = 142
        p.rope = 1
        p.lean = 8
        let tip = p.tip(1, look)
        let correction = p.grabCorrection(look)
        #expect(abs(tip.x + correction.x + PetController.size.width / 2 - PetController.hand.x) < 1e-7)
        #expect(abs(tip.y + correction.y + PetController.floor - PetController.hand.y) < 1e-7)
    }
}

@Test func gripsTrackPropMotion() {
    let p = PetPose()
    for phase: CGFloat in [0, 0.25, 0.5, 0.75, 1] {
        let book = PetGrip(PetProp(kind: .book, x: 0, y: 0, phase: phase), pose: p, height: 72)
        #expect(book.paw(-1).x == -17 && book.paw(1).x == 17)
        #expect(book.paw(1).y == book.center.y + 3)
        let left = PetGrip(PetProp(kind: .cup, x: -1, y: 0, angle: phase * 25), pose: p, height: 72)
        let right = PetGrip(PetProp(kind: .cup, x: 1, y: 0, angle: -phase * 25), pose: p, height: 72)
        #expect(left.paw(-1).x == -right.paw(1).x)
        #expect(left.paw(-1).y == right.paw(1).y)
    }
}

@Test func expressionKeepsAnimatedEyesLive() {
    var p = PetPose()
    let still = PetExpression(p)
    p.time = 1
    p.sprout = 4
    p.squash = 0.02
    #expect(PetExpression(p) == still)
    p.awe = 1
    let stars = PetExpression(p)
    p.time += 0.1
    #expect(PetExpression(p) != stars)
    p.dizzy = 1
    let spiral = PetExpression(p)
    p.spin += 0.1
    #expect(PetExpression(p) != spiral)
}

@Test func stillCursorGreetsOnce() {
    var strokes = PetStrokes()
    strokes.sample(at: 0, moved: 600)
    #expect(strokes.ready(at: 1))
    strokes.consume()
    for i in 1...60 {
        strokes.sample(at: Double(i), moved: 0)
        #expect(!strokes.ready(at: Double(i)))
    }
}

@Test func reactionsRotateAcrossOverlappingPools() {
    let a: [PetController.ActKind] = [.patBack, .tiptoe, .purr, .purr, .slowBlink, .headPat, .crownDip]
    let b: [PetController.ActKind] = [.patBack, .cheekPress, .purr, .shyPeek, .slowBlink]
    var deck = PetRepertoire()
    for _ in 0..<10 {
        let pass = (0..<Set(a).count).map { _ in deck.draw(a) }
        #expect(Set(pass) == Set(a))
    }
    var last: PetController.ActKind?
    for i in 0..<300 {
        let pool = i.isMultiple(of: 2) ? a : b
        let choice = deck.draw(pool)
        #expect(choice != last && pool.contains(choice))
        last = choice
    }
}

@Test func gesturesSettleAndMirror() {
    let gestures: [PetController.ActKind] = [.patBack, .crownDip, .slowBlink, .tiptoe, .cheekPress, .shyPeek,
        .pawSqueeze, .stifleLaugh, .toeRipple, .bellyBreath, .crookedSmile, .sproutCheck, .balance, .listeningTilt, .quietWhistle]
        + PetController.ActKind.touchExpressions + PetController.ActKind.idleExpressions + PetController.ActKind.landingGestures
    for kind in gestures {
        var changed = false
        for i in 0...40 {
            let progress = Double(i) / 40
            var l = PetTargets(), r = PetTargets()
            l.applyGesture(kind, progress: progress, time: 100, side: -1)
            r.applyGesture(kind, progress: progress, time: 200, side: 1)
            #expect(l.lean == -r.lean && l.wink == -r.wink && l.smirk == -r.smirk)
            #expect(l.armL == r.armR && l.footL == r.footR, "Mirrored limbs for \(kind)")
            #expect(l.armR == r.armL && l.footR == r.footL, "Opposite limbs for \(kind)")
            #expect(l.cheekTint == -r.cheekTint)
            #expect((0...1).contains(r.lid) && (0...1).contains(r.smile) && abs(r.grin) < 0.6)
            let motion = abs(r.lean) + abs(r.squash) + abs(r.smile - 0.4) + abs(r.sprout) + abs(r.grin)
            if i == 0 || i == 40 { #expect(motion == 0) }
            changed = changed || motion > 0.1
        }
        #expect(changed)
    }
}

@Test func expressionsReturnToNeutral() {
    var pose = PetPose()
    var target = PetTargets()
    target.respond(.cheekPress, progress: 0.5, side: -1)
    let initial = PetExpression(pose)
    for _ in 0..<20 { pose.easeExpression(target, dt: 1.0 / 60) }
    #expect(pose.wink < -0.9 && pose.smirk < -0.9)
    #expect(PetExpression(pose) != initial)
    for _ in 0..<90 { pose.easeExpression(PetTargets(), dt: 1.0 / 60) }
    #expect(PetExpression(pose) == initial)
}

@Test func speechUsesExpressions() {
    let speech = PetSpeech("rude! 😤")
    #expect(speech.words == "rude!")
    var target = PetTargets()
    target.joy = 1
    speech.tone.apply(to: &target)
    #expect(target.smile < 0 && target.joy == 0 && target.browShow == 1)
    #expect(PetSpeech("✨").words.isEmpty)
    #expect(PetSpeech("hello 🎉 123").words == "hello 123")
    let data = Data(#"{"name":"Test","lines":{"hello":["*waves*","hi"]}}"#.utf8)
    #expect(PetLook.check(data).look?.lines["hello"] == ["hi"])
}

@Test @MainActor func petLaunchPosition() {
    let visible = CGRect(x: -1200, y: 0, width: 1200, height: 900)
    let glass = CGRect(x: -450, y: 50, width: 420, height: 720)
    let pet = CGRect(x: -220, y: 90, width: 80, height: 90)
    let shifted = PanelController.clearingPet(glass, pet: pet, visible: visible)
    #expect(visible.contains(shifted) && !shifted.intersects(pet) && shifted.size == glass.size)
    #expect(PanelController.clearingPet(shifted, pet: pet, visible: visible) == shifted)
    #expect(PanelController.clearingPet(glass, pet: pet, visible: glass) == glass)
}

@Test func previewWalksInAndOut() {
    let start = Date(timeIntervalSinceReferenceDate: 10)
    let entrance = PetPreviewReaction(.enter, date: start)
    var motion = PetPreviewMotion()
    var previous: CGFloat = -130
    for i in 0...120 {
        let frame = motion.frame(now: start.addingTimeInterval(Double(i) / 120), reaction: entrance,
                                 energy: 1, pace: 1, farewell: nil, tracking: false)
        #expect(frame.x >= previous)
        if i == 0 { #expect(frame.x < -110) }
        if i == 72 { #expect(frame.pose.smile > 0.8) }
        previous = frame.x
    }
    #expect(previous == 0)
    let exit = start.addingTimeInterval(1)
    for i in 0...72 {
        let frame = motion.frame(now: exit.addingTimeInterval(Double(i) / 60), reaction: entrance,
                                 energy: 1, pace: 1, farewell: nil, tracking: false, departure: exit)
        #expect(frame.x <= previous)
        if i == 18 { #expect(frame.pose.smile < 0) }
        previous = frame.x
    }
    #expect(previous < -110)
}

import SwiftUI

@Test func customProportions() throws {
    let legacy = try #require(PetLook.check(Data(#"{"name":"Legacy","eyes":"big","body":{"handLength":1.25}}"#.utf8)).look)
    #expect(legacy.eyeSize == 1.3)
    #expect(legacy.handWidth == 1.1)
    var file = PetFile()
    file.name = "Test"
    file.body = .init(handLength: 1.2, feetSize: 1.3, eyeSize: 1.4, eyeSpacing: 0.75, eyeHeight: 4,
                      mouthWidth: 1.2, mouthHeight: -4, handWidth: 0.8, footSpacing: 1.2)
    let look = try #require(PetLook.check(JSONEncoder().encode(file)).look)
    #expect(look.eyeSize == 1.4 && look.eyeHeight == 4 && look.eyeSpacing == 0.75)
    #expect(look.mouthWidth == 1.2 && look.mouthY == 14 && look.footSpacing == 1.2)
    let pose = PetPose()
    let cup = PetProp(kind: .cup, x: 1, y: 0, angle: 25)
    let normal = PetGrip(cup, pose: pose, height: 72)
    let lowered = PetGrip(cup, pose: pose, height: 72, look: look)
    #expect(lowered.center.y == normal.center.y + 4)
    #expect(PetArm(1, pose: pose, look: look).thickness == 11 * 0.8)
    file.body?.eyeSize = 5
    let invalid = try JSONEncoder().encode(file)
    #expect(PetLook.check(invalid).look == nil)
}

@MainActor @Test func petDesignGrid() throws {
    let tops = PetLook.tops.map(\.0)
    var designs = tops.map { name in
        var look = PetLook.default
        look.top = name
        return look
    }
    for i in 0..<5 {
        var look = designs[i]
        look.width = 0.8; look.height = 0.85
        look.eyeSize = 1.4; look.eyeHeight = -4; look.eyeSpacing = 0.72
        look.mouthWidth = 1.4; look.mouthHeight = 4
        look.handLength = 1.35; look.handWidth = 0.75; look.footSpacing = 1.3
        designs.append(look)
    }
    let grid = Grid(horizontalSpacing: 0, verticalSpacing: 0) {
        ForEach(0..<3, id: \.self) { row in
            GridRow {
                ForEach(0..<5, id: \.self) { column in
                    let look = designs[5 * row + column]
                    let pose: PetPose = {
                        var pose = PetPose()
                        if row == 2 {
                            pose.time = 1.5; pose.sprout = 16
                            pose.armL = 88; pose.armR = 60; pose.footR = 3
                            pose.joy = column == 1 ? 1 : 0
                            pose.wink = column == 2 ? 1 : 0
                            pose.mouth = column == 4 ? 0.7 : 0
                            if column == 3 { pose.prop = PetProp(kind: .cup, x: 1, y: 0, angle: 25) }
                        }
                        return pose
                    }()
                    PetCreature(p: pose, look: look, c: look.palette)
                        .frame(width: 140, height: 125, alignment: .bottom).padding(.bottom, 8)
                }
            }
        }
    }.background(.white)
    let renderer = ImageRenderer(content: grid)
    renderer.scale = 1.5
    let image = try #require(renderer.cgImage)
    if let path = ProcessInfo.processInfo.environment["TAPCHAT_TEST_GRID"] {
        let data = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
        try data.write(to: URL(fileURLWithPath: path))
    }
}

@MainActor @Test func offsetDisplaysKeepPetGroundedAndOutingsAwayFromSeam() {
    let laptop = CGRect(x: 0, y: 0, width: 1512, height: 982)
    let external = CGRect(x: 1512, y: -98, width: 1920, height: 1080)
    let frames = [laptop, external]
    let bounds = frames.map { PetController.originBounds(in: $0, bodyScale: CGSize(width: 1, height: 1)) }
    #expect(PetController.alignedHome(CGPoint(x: 1401, y: -10), bounds: bounds).y == -108)
    #expect(PetController.alignedHome(CGPoint(x: 1401, y: 300), bounds: bounds).y == 300)
    let shifted = CGPoint(x: 1401, y: 340)
    #expect(PetController.alignedHome(shifted, bounds: bounds, pinned: true).y == -108)
    #expect(PetController.alignedHome(shifted, bounds: bounds, pinned: false) == shifted)
    #expect(PetController.exitLeft(frame: laptop, displays: frames, x: 1450) == true)
    #expect(PetController.exitLeft(frame: external, displays: frames, x: 1600) == false)
}

@Test func touchesMatchBodyAndMirror() {
    let box = CGRect(x: -150, y: -40, width: 100, height: 100)
    let samples: [(CGFloat, CGFloat, PetContact.Zone)] = [
        (10, 80, .crown), (3, 45, .nose), (23, 45, .cheek),
        (45, 43, .paw), (15, 21, .belly), (20, 9, .toes)
    ]
    var taps = Set<PetController.ActKind>()
    for (x, y, expected) in samples {
        let left = PetContact(point: CGPoint(x: box.midX - x, y: box.minY + y), body: box)
        let right = PetContact(point: CGPoint(x: box.midX + x, y: box.minY + y), body: box)
        #expect(left.zone == expected && right.zone == expected)
        #expect(left.side == -1 && right.side == 1)
        #expect(left.taps == right.taps)
        #expect(left.strokes(vertical: true) != left.strokes(vertical: false))
        taps.formUnion(left.taps)
        var l = PetTargets(), r = PetTargets()
        left.press(&l); right.press(&r)
        #expect(l.armL == r.armR && l.footL == r.footR && l.wink == -r.wink)
    }
    #expect(taps.isSuperset(of: PetController.ActKind.contactExpressions))
    var look = PetLook.default
    look.eyeHeight = 6
    #expect(PetContact(point: CGPoint(x: -100, y: 22), body: box, look: look).zone == .nose)
}

@Test func strokeDirectionResetsAfterRest() {
    var strokes = PetStrokes()
    strokes.sample(at: 0, moved: 600, delta: CGPoint(x: 600, y: 0))
    #expect(strokes.strokeIsVertical == nil)
    strokes.sample(at: 0.1, moved: 60, delta: CGPoint(x: 0, y: -60))
    #expect(strokes.strokeIsVertical == true)
    strokes.sample(at: 0.6, moved: 22, delta: CGPoint(x: 22, y: 0))
    #expect(strokes.strokeIsVertical == false)
    strokes.consume()
    #expect(strokes.strokeIsVertical == nil)
}

@Test func carriedPetBracesAndKicksWithoutLosingGrip() {
    var up = PetTargets(), down = PetTargets(), across = PetTargets()
    up.carried(vx: 0, vy: 2100, time: 1)
    down.carried(vx: 0, vy: -2100, time: 1)
    across.carried(vx: -1000, vy: 0, time: 1)
    #expect(up.armR == 142 && down.armR == 142 && across.armR == 142)
    #expect(up.lookY > 0 && down.lookY < 0 && up.joy > down.joy)
    #expect(down.footL == down.footR && down.footL > 0)
    #expect(across.footL != across.footR && across.lookX < 0)
}

@Test func changingDisplayResolutionAndDockKeepsPetOnSameEdge() {
    let before = CGRect(x: 1512, y: -98, width: 1920, height: 1080)
    let after = CGRect(x: -1240, y: 80, width: 1240, height: 700)
    let scale = CGSize(width: 1.25, height: 0.8)
    let old = PetController.originBounds(in: before, bodyScale: scale)
    let new = PetController.originBounds(in: after, bodyScale: scale)
    let right = CGPoint(x: old.maxX, y: old.minY)
    let pinned = PetController.relocated(right, from: old, to: new, pinned: true)
    #expect(pinned == CGPoint(x: new.maxX, y: new.minY))
    let moved = PetController.relocated(CGPoint(x: old.midX, y: old.minY + 138), from: old, to: new, pinned: false)
    #expect(moved == CGPoint(x: new.midX, y: new.minY + 138))
    let middle = CGRect(x: 0, y: 0, width: 1512, height: 982)
    #expect(PetController.exitLeft(frame: middle, displays: [before, after], x: 76) == nil)
    let frames = [middle, before]
    #expect(PetController.releaseDisplay(from: CGPoint(x: 1200, y: 200), toward: right,
                                         cursor: CGPoint(x: 1513, y: 300), frames: frames) == 1)
    #expect(PetController.releaseDisplay(from: right, toward: right,
                                         cursor: CGPoint(x: 1400, y: 300), frames: [middle]) == 0)
}

@Test func previewHitsFollowCustomBodyAndCrest() {
    for width: CGFloat in [0.8, 1.25] {
        for height: CGFloat in [0.8, 1.25] {
            var look = PetLook.default
            look.width = width; look.height = height; look.top = "bunnyEars"
            look.eyeHeight = height > 1 ? -4 : 6
            look.eyeSpacing = width > 1 ? 1.28 : 0.72
            look.feetSize = height > 1 ? 1.4 : 0.65
            let body = CGRect(x: -42 * width, y: -6, width: 84 * width, height: 72 * height + 22)
            #expect(PetContact.contains(CGPoint(x: 18, y: body.maxY + 15), body: body, look: look))
            #expect(!PetContact.contains(CGPoint(x: 0, y: body.maxY + 15), body: body, look: look))
            for size in [CGSize(width: 130, height: 108), CGSize(width: 180, height: 262)] {
                let layout = PetPreviewLayout(size: size, look: look)
                let cases: [(CGFloat, CGFloat, PetContact.Zone)] = [
                    (0, 0.84, .crown), (0, 0.45, .nose), (0.53, 0.45, .cheek),
                    (-0.91, 0.45, .paw), (0, 0.23, .belly), (-0.35, 0.08, .toes)
                ]
                for (x, y, zone) in cases {
                    let point = CGPoint(x: layout.hitBox.width / 2 + x * body.width / 2 * layout.scale,
                                        y: layout.hitBox.height - y * body.height * layout.scale)
                    #expect(layout.contact(point, look: look).zone == zone)
                }
            }
        }
    }
}

@Test func previewFadesWithoutTravelWhenMotionReduced() {
    let start = Date(timeIntervalSinceReferenceDate: 100)
    let reaction = PetPreviewReaction(.enter, date: start)
    var motion = PetPreviewMotion()
    for departure in [nil, start] {
        for i in 0...30 {
            let frame = motion.frame(now: start.addingTimeInterval(Double(i) / 30), reaction: reaction,
                                     energy: 1, pace: 1, farewell: nil, tracking: false, departure: departure, reduceMotion: true)
            #expect(frame.x == 0 && frame.pose.bob == 0)
            #expect((0...1).contains(frame.opacity))
        }
    }
    #expect(PetController.ActKind.zoomies.quietAlternative != .zoomies)
    #expect(PetController.ActKind.spin.quietAlternative != .spin)
}

@Test func pawsTrackScalingAndTippingDuringReach() {
    for reach: CGFloat in [0.3, 0.45, 0.75, 1] {
        var prop = PetProp(kind: .book, x: 0, y: 0, angle: 35)
        prop.reach = reach
        let grip = PetGrip(prop, pose: PetPose(), height: 61)
        let paw = grip.paw(1)
        let radius = hypot(paw.x - grip.renderedCenter.x, paw.y - grip.renderedCenter.y)
        #expect(abs(radius - hypot(17, 3) * grip.scale) < 0.00001)
    }
}

@MainActor @Test func interruptedPetGrabsReleaseExactlyOnce() {
    let touch = PetTouchView(frame: .zero)
    var holds = 0, taps = 0, drops = 0
    touch.onHold = { holds += 1 }
    touch.onDrop = { drops += 1 }
    touch.onTap = { taps += 1 }
    touch.beginPointer(at: .zero)
    touch.dragPointer(to: CGPoint(x: -2, y: 1))
    #expect(holds == 0)
    touch.dragPointer(to: CGPoint(x: -1100, y: 230))
    touch.recoverReleasedDrag(buttonDown: false)
    touch.recoverReleasedDrag(buttonDown: true)
    #expect(holds == 1 && drops == 0)
    touch.recoverReleasedDrag(buttonDown: false)
    touch.recoverReleasedDrag(buttonDown: false)
    touch.recoverReleasedDrag(buttonDown: false)
    #expect(drops == 1)
    touch.beginPointer(at: .zero)
    touch.dragPointer(to: CGPoint(x: 1600, y: 160))
    touch.cancelPointer()
    touch.dragPointer(to: .zero)
    touch.recoverReleasedDrag(buttonDown: false)
    touch.recoverReleasedDrag(buttonDown: false)
    #expect(holds == 2 && drops == 1 && taps == 0)
}

@Test func petCadenceKeepsInputAndTravelResponsive() {
    #expect(PetCadence.interval(occluded: false, travelling: false, asleep: false, resting: false) == 1.0 / 60)
    #expect(PetCadence.interval(occluded: false, travelling: false, asleep: false, resting: true) == 1.0 / 30)
    #expect(PetCadence.interval(occluded: false, travelling: false, asleep: true, resting: false) == 1.0 / 20)
    #expect(PetCadence.interval(occluded: true, travelling: false, asleep: false, resting: false) == 0.25)
    #expect(PetCadence.interval(occluded: true, travelling: true, asleep: false, resting: false) == 1.0 / 60)
}

@Test func settledBreathingSkipsSubpixelRedrawsOnly() {
    var shown = PetPose()
    var count = 0
    for frame in 1...300 {
        var next = PetPose()
        next.time = Double(frame) / 30
        next.squash = 0.022 * sin(next.time * 2.4)
        // Active frames always reach the display, even on a motion reversal.
        #expect(PetCadence.needsFrame(next, after: shown, resting: false))
        if PetCadence.needsFrame(next, after: shown, resting: true) {
            count += 1
            shown = next
        } else {
            #expect(abs(next.squash - shown.squash) * 90 < 0.25)
            #expect(next.time - shown.time < 0.10)
        }
    }
    #expect(count > 0 && count < 175)
    var blink = shown
    blink.lid = 0.4
    #expect(PetCadence.needsFrame(blink, after: shown, resting: true))
    var turn = shown
    turn.lookX = 0.2
    #expect(PetCadence.needsFrame(turn, after: shown, resting: true))
}
