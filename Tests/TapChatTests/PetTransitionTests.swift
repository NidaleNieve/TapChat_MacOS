import SwiftUI
import Testing
@testable import TapChat

@Test func propsFinishExactlyOneRelease() throws {
    for side: CGFloat in [-1, 1] {
        for reach: CGFloat in [0.05, 0.4, 1] {
            for kind: PetTransition.Kind in [.reader, .teacup] {
                var pose = PetPose()
                pose.prop = PetProp(kind: kind == .reader ? .book : .cup, x: side * 8,
                                    y: 15, angle: kind == .reader ? 0 : -25 * side, phase: 0.32, reach: reach)
                let action = PetTransition(kind, at: 0, side: side, pose: pose)
                #expect(action.prop(at: -1) == nil)
                #expect(action.prop(at: 0) == pose.prop)
                var last = try #require(pose.prop)
                for frame in 1..<40 {
                    let current = try #require(action.prop(at: Double(frame) * action.duration / 40))
                    #expect(current.phase == last.phase && current.reach <= last.reach)
                    #expect(abs(current.angle) <= abs(last.angle))
                    last = current
                }
                #expect(last.reach < 0.01 && abs(last.angle) < 0.1)
                #expect(action.prop(at: action.duration) == nil)
            }
        }
    }
}

@Test func interruptionsAreBoundedAndExpire() {
    for kind in PetTransition.Kind.allCases {
        for reduced in [false, true] {
            for side: CGFloat in [-1, 1] {
                var pose = PetPose()
                pose.mouth = 0.75
                pose.lean = 5 * side
                let action = PetTransition(kind, at: 0, side: side, pose: pose)
                for step in 0...60 {
                    var t = PetTargets()
                    action.apply(to: &t, at: action.duration * Double(step) / 60, reduced: reduced)
                    #expect(abs(t.lookX) <= 1 && abs(t.lookY) <= 1 && (0...1).contains(t.lid))
                    #expect(abs(t.lean) <= 8 && (0...1).contains(t.smile))
                    if reduced { #expect(t.lean == 0 && t.sprout == 0 && t.footL == 0 && t.footR == 0) }
                }
                var t = PetTargets()
                t.lookX = 0.65; t.smile = 0.74; t.lean = 11
                action.apply(to: &t, at: 3, reduced: reduced)
                #expect(t.lookX == 0.65 && t.smile == 0.74 && t.lean == 11)
            }
        }
    }
    #expect(PetTransition.interrupt(.tea) == .teacup)
    #expect(PetTransition.interrupt(.book) == .reader)
    #expect(PetTransition.interrupt(.bellyUp) == nil)
    #expect(PetTransition.interrupt(.hum) == .hum)
}

@Test func pageAndTeaStayInReach() {
    for frame in 0...600 {
        let p = Double(frame) / 600
        for variation in [false, true] {
            var book = PetTargets(), a = PetTargets(), b = PetTargets()
            let page = book.reading(p, stumble: variation)
            #expect((0...1).contains(page.phase) && abs(book.lookY) <= 1)
            let left = a.drinking(p, side: -1, hot: variation)
            let right = b.drinking(p, side: 1, hot: variation)
            #expect(left.angle == -right.angle && abs(right.angle) <= 25)
            #expect(a.wink == -b.wink && a.armL == b.armR)
        }
    }
    var t = PetTargets()
    #expect(t.reading(0.53, stumble: true).phase > 0.3)
    #expect(t.reading(0.53, stumble: false).phase == 0)
}

@MainActor @Test func interruptionReview() throws {
    guard let output = ProcessInfo.processInfo.environment["TAPCHAT_INTERRUPTION_REVIEW"] else { return }
    _ = NSApplication.shared
    let look = PetLook.default
    // The same cheek press follows each scene. Isolate the target poses
    // before the live controller's springs and optional speech effects.
    for (name, kind) in [("book", PetTransition.Kind.reader), ("cup", .teacup), ("yawn", .yawn), ("hum", .hum)] {
        var previous = PetPose()
        if kind == .reader { previous.prop = PetProp(kind: .book, x: 0, y: 0, phase: 0.42) }
        if kind == .teacup { previous.prop = PetProp(kind: .cup, x: 8, y: 24, angle: -25) }
        if kind == .yawn { previous.mouth = 0.89 }
        let action = PetTransition(kind, at: 0, side: 1, pose: previous)
        var poses: [PetPose] = []
        for adjusted in [false, true] {
            for seconds in [0.08, 0.17, 0.30, 0.58] {
                var t = PetTargets()
                t.contactGesture(.cheekRipple, progress: seconds / 1.23, side: 1)
                if adjusted { action.apply(to: &t, at: seconds, reduced: false) }
                var p = PetPose()
                p.prop = adjusted ? action.prop(at: seconds) : nil
                p.lookX = t.lookX; p.lookY = t.lookY; p.smile = t.smile; p.lid = t.lid
                p.blush = t.blush; p.cheekTint = t.cheekTint; p.wink = t.wink; p.wide = t.wide
                p.mouth = t.mouth; p.lean = t.lean; p.smirk = t.smirk; p.grin = t.grin
                p.brow = t.brow; p.browShow = t.browShow
                poses.append(p)
            }
        }
        let view = VStack(spacing: 0) {
            ForEach(0..<2) { row in
                HStack(spacing: 0) {
                    ForEach(0..<4) { col in
                        PetCreature(p: poses[4 * row + col], look: look, c: look.palette)
                            .frame(width: 142, height: 136, alignment: .bottom).offset(y: -14)
                    }
                }.background(row == 0 ? Color(white: 0.94) : Color(red: 0.89, green: 0.95, blue: 0.91))
            }
        }
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let image = try #require(renderer.cgImage)
        #expect(image.width == 1136 && image.height == 544)
        let png = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: output).appendingPathComponent(name + ".png"))
    }
}

@Test func repeatedGesturesKeepOriginalGripClock() {
    for kind: PetTransition.Kind in [.reader, .teacup] {
        var pose = PetPose()
        pose.prop = PetProp(kind: kind == .reader ? .book : .cup, x: 8, y: 12, angle: -21, phase: 0.43)
        let original = PetTransition(kind, at: 5, side: 1, pose: pose)
        var overlap = PetSceneOverlap()
        overlap.begin(original)
        overlap.startGesture(at: 5) // Same-frame tap or shades
        #expect(overlap.expression?.kind == kind)
        for elapsed in [0.10, 0.19, 0.31, 0.45] {
            let t = 5 + elapsed
            overlap.startGesture(at: t)
            #expect(overlap.expression == nil)
            #expect(overlap.prop(at: t, replacingWith: nil) == original.prop(at: t))
            #expect(!overlap.isEmpty)
        }
        #expect(overlap.prop(at: 5.48, replacingWith: nil) == nil)
        #expect(overlap.isEmpty)

        overlap.begin(original)
        let next = PetProp(kind: .plane, x: 4, y: 8)
        #expect(overlap.prop(at: 5.05, replacingWith: next) == next)
        #expect(overlap.prop(at: 5.06, replacingWith: nil) == nil)
    }
}

@Test func chatRequestsDoNotInterruptHiding() {
    #expect(!PetController.Mood.leaving.followsChat)
    #expect(!PetController.Mood.away.followsChat)
    #expect(PetController.Mood.idle.followsChat)
    #expect(PetController.Mood.thinking.followsChat)
}
