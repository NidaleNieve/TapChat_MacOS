import SwiftUI
import Testing
@testable import TapChat

// Render matching moments across builds without changing the live pet's design.
@MainActor @Test func gripReview() throws {
    guard let folder = ProcessInfo.processInfo.environment["TAPCHAT_REVIEW"] else { return }
    _ = NSApplication.shared
    for (name, size, side) in [("small", 0.65, -1.0), ("regular", 1.0, 1.0), ("large", 1.4, -1.0)] {
        var look = PetLook.default
        look.handLength = size
        look.handWidth = size
        let items = [
            PetProp(kind: .book, x: 0, y: 0, phase: 0.45),
            PetProp(kind: .cup, x: 8 * side, y: 20, angle: -20 * side),
            PetProp(kind: .can, x: 16 * side, y: 90, angle: -35 * side)
        ]
        var poses: [PetBrain] = []
        for item in items {
            for reach: CGFloat in [0.5, 0.75, 1] {
                let brain = PetBrain(look: look)
                var p = PetPose()
                p.prop = item
                p.prop?.reach = reach
                p.lookY = item.kind == .can ? 1 : -0.5
                p.facing = item.kind == .book ? 0 : side * 0.4
                brain.pose = p
                poses.append(brain)
            }
        }
        let sheet = VStack(spacing: 0) {
            ForEach(0..<3) { row in
                HStack(spacing: 0) {
                    ForEach(0..<3) { col in
                        PetView(brain: poses[row * 3 + col])
                            .frame(width: 154, height: 140, alignment: .bottom).clipped()
                    }
                }
            }
        }.background(Color(white: 0.94))
        let renderer = ImageRenderer(content: sheet)
        renderer.scale = 2
        let cg = try #require(renderer.cgImage)
        #expect(cg.width == 924 && cg.height == 840)
        let png = try #require(NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent("grip-\(name).png"))
    }
}

@Test func mirroredBookGripsCoverDesignRange() {
    for length: CGFloat in [0.65, 1, 1.4] {
        for width: CGFloat in [0.65, 1, 1.4] {
            var look = PetLook.default
            look.handLength = length
            look.handWidth = width
            for angle in stride(from: CGFloat(-45), through: 45, by: 5) {
                for reach: CGFloat in [0.4, 0.5, 0.75, 1] {
                    let item = PetProp(kind: .book, x: 0, y: 0, angle: angle, reach: reach)
                    let grip = PetGrip(item, pose: PetPose(), height: 61, look: look)
                    let l = grip.paw(-1), r = grip.paw(1)
                    let a = angle * CGFloat.pi / 180
                    let distance = 34 * grip.scale
                    #expect(abs(r.x - l.x - distance * cos(a)) < 0.00001)
                    #expect(abs(r.y - l.y - distance * sin(a)) < 0.00001)
                }
            }
        }
    }
}
