import Foundation

// A short overlap on the existing animation clock. Never queues another
// action. Another touch, a drag, sleep or a new scene can replace it.
struct PetTransition {
    typealias Act = PetController.ActKind
    enum Kind: CaseIterable {
        case reader, teacup, yawn, hum, headphones, nap, spin
        case approval, stop, success, listening, close
    }

    let kind: Kind
    let start: Double
    let side: CGFloat
    let held: PetProp?
    let mouth: CGFloat
    let lean: CGFloat

    init(_ kind: Kind, at time: Double, side: CGFloat, pose: PetPose) {
        self.kind = kind
        start = time
        self.side = side
        mouth = pose.mouth
        lean = max(-8, min(8, pose.lean))
        switch (kind, pose.prop?.kind) {
        case (.reader, .book), (.teacup, .cup): held = pose.prop
        default: held = nil
        }
    }

    static func interrupt(_ kind: Act) -> Kind? {
        switch kind {
        case .book: .reader
        case .tea: .teacup
        case .yawn: .yawn
        case .hum: .hum
        case .vibe: .headphones
        case .nap: .nap
        default: nil
        }
    }

    var duration: Double {
        switch kind {
        case .reader, .teacup: 0.47
        case .yawn, .nap: 0.74
        case .hum, .headphones, .spin: 0.59
        case .listening, .close: 0.46
        case .approval, .stop: 0.92
        case .success: 1.32
        }
    }

    // Preserve the exact page and current grip strength. The cup rights
    // itself as the paws lower it, even if the interruption was mid-sip.
    func prop(at time: Double) -> PetProp? {
        let p = (time - start) / duration
        guard (0..<1).contains(p), var item = held else { return nil }
        let q = max(0, (p - 0.28) / 0.72)
        item.reach *= 1 - q * q * (3 - 2 * q)
        if kind == .teacup { item.angle *= 1 - p * p * (3 - 2 * p) }
        return item
    }

    func apply(to t: inout PetTargets, at time: Double, reduced: Bool) {
        let p = (time - start) / duration
        guard (0..<1).contains(p) else { return }
        let e = bell(p), early = bell(p / 0.54), late = bell((p - 0.32) / 0.68)
        let fade = CGFloat(1 - p * p * (3 - 2 * p))
        let motion: CGFloat = reduced ? 0 : 1
        func blend(_ x: CGFloat, _ y: CGFloat, _ amount: CGFloat) -> CGFloat { x + (y - x) * amount }
        switch kind {
        case .reader, .teacup:
            t.lookX = blend(t.lookX, 0.86 * side, e)
            t.lookY = blend(t.lookY, kind == .reader ? 0.84 : 0.43, e)
            t.wide = max(t.wide, 0.7 * early)
            t.browShow = max(t.browShow, 0.62 * early); t.brow -= 0.42 * early
            t.smile = blend(t.smile, 0.72, late)
            t.lean -= motion * 3 * side * early
        case .yawn:
            t.mouth = max(t.mouth, mouth * fade)
            t.lid = min(t.lid, 1 - 0.72 * mouth * fade)
            t.wink = blend(t.wink, -side * 0.86, late)
            t.smile = blend(t.smile, 0.76, late)
        case .hum:
            t.grin = blend(t.grin, -0.34, early)
            t.cheekTint = blend(t.cheekTint, side * 0.38, e)
            t.blush = max(t.blush, 0.8 * e)
            t.lookX = blend(t.lookX, -0.65 * side, early)
            t.smile = blend(t.smile, 0.83, late)
        case .headphones:
            let tap = 5 * motion * bell((p - 0.22) / 0.59)
            if side > 0 { t.footR = max(t.footR, tap) } else { t.footL = max(t.footL, tap) }
            t.sprout -= 9 * side * motion * late
            t.smirk = blend(t.smirk, side * 0.55, late)
        case .nap:
            t.sprout += 17 * side * motion * fade
            t.lid = min(t.lid, 1 - fade)
            t.wink = blend(t.wink, side * 0.86, late)
            t.lookY = blend(t.lookY, 0.45, late)
        case .spin:
            t.cheekTint = blend(t.cheekTint, 0.32 * side, early)
            t.sprout += motion * side * (14 * early - 8 * late)
        case .approval:
            t.lookX = blend(t.lookX, side, min(1, 1.65 * e))
            t.lookY = blend(t.lookY, -0.38, e)
            t.lean += motion * side * 4 * late
            t.browShow = max(t.browShow, e); t.brow = blend(t.brow, -0.56, e)
        case .stop:
            t.lid = min(t.lid, 1 - 0.87 * early)
            t.squash += 0.052 * motion * late
            t.grin = blend(t.grin, -0.26, early); t.mouth = max(t.mouth, 0.18 * early)
            t.smile = blend(t.smile, 0.52, late)
        case .success:
            t.lookX = blend(t.lookX, 0.46 * side, early)
            t.lookY = blend(t.lookY, -0.53, late)
            t.smile = blend(t.smile, 0.91, min(1, 1.5 * e))
            t.lid = min(t.lid, 1 - 0.78 * late)
            t.lean = blend(t.lean, lean, fade * motion)
            t.squash += motion * 0.054 * late
        case .listening, .close:
            t.lean = blend(t.lean, lean, fade * motion)
            t.lookX = blend(t.lookX, side * 0.58, fade)
            if kind == .close { t.armL *= 1 - e; t.armR *= 1 - e }
        }
    }
}

extension PetTargets {
    // The second page occasionally catches, and the reader finds the line again.
    mutating func reading(_ progress: Double, stumble: Bool) -> PetProp {
        let page = (progress * 3).truncatingRemainder(dividingBy: 1)
        let middle = (1.0 / 3 ..< 2.0 / 3).contains(progress)
        let catchPage = stumble && middle
        let slip = catchPage ? bell((page - 0.49) / 0.2) : 0
        let phase = min(1, max(0, (page - 0.7) / 0.25)) + 0.35 * slip
        let scan = min(1, page / 0.67)
        let check = !stumble && middle ? bell((page - 0.28) / 0.26) : 0
        lookX = 0.51 * sin(4 * .pi * scan) - 0.22 * slip
        lookY = -0.4 - 0.45 * scan + 0.36 * check + 0.23 * slip
        browShow = 0.64 * slip; brow = -0.55 * slip
        armL = 55 * bell(progress); armR = armL
        smile = 0.4; mouth = max(mouth, 0.06); wide = 0.2
        return PetProp(kind: .book, x: 0, y: 0, phase: phase)
    }

    mutating func drinking(_ p: Double, side: CGFloat, hot: Bool) -> PetProp {
        let blow = hot ? bell((p - 0.15) / 0.19) : 0
        let sip = max(bell((p - (hot ? 0.34 : 0.25)) / 0.2), bell((p - 0.6) / 0.2))
        let steam = hot ? bell((p - 0.26) / 0.1) : 0
        let tilt = max(sip, 0.43 * blow)
        armL = 60 * bell(p) + tilt * 20; armR = armL
        lid = min(lid, 1 - 0.85 * sip); blush = 0.6 + 0.3 * sip
        smile = 0.5 - 0.34 * blow; lookY = -0.3 - 0.34 * blow
        wink = side * steam; mouth = max(mouth, 0.21 * blow); grin = -0.42 * blow
        return PetProp(kind: .cup, x: 8 * side, y: 12 + tilt * 12, angle: -tilt * 25 * side)
    }
}
