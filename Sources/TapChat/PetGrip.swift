import SwiftUI

extension PetProp {
    var heldAgainstBody: Bool {
        switch kind {
        case .book, .cup, .can: true
        case .cookie: phase < 1
        default: false
        }
    }

    func usesArm(_ side: CGFloat) -> Bool {
        heldAgainstBody && (kind == .book || kind == .cup || side * x > 0)
    }
}

// Same shoulder, angle and reach for drawing the arm and attaching a string.
// The tip is the centre of the rounded end, in ground-relative points (y up).
struct PetArm {
    let shoulder, length, thickness, angle: CGFloat

    init(_ side: CGFloat, pose: PetPose, look: PetLook) {
        shoulder = side * (PetController.bodyW * look.width / 2 - 2)
        let arm = 23 * look.handLength
        length = side > 0 ? arm + (46 - arm) * pose.rope : arm
        thickness = 11 * look.handWidth
        angle = -side * (38 + (side < 0 ? pose.armL : pose.armR))
    }

    func tip(pose: PetPose, look: PetLook) -> CGPoint {
        let a = angle * .pi / 180
        let reach = length - thickness / 2
        let x = (shoulder - sin(a) * reach) * (1 + pose.squash) * max(0.16, abs(cos(pose.turn)))
        let y = 5 + (PetController.bodyH * look.height / 2 + 2.5 - cos(a) * reach) * (1 - pose.squash)
        let lean = pose.lean * .pi / 180
        return CGPoint(x: x * cos(lean) + y * sin(lean),
                       y: y * cos(lean) - x * sin(lean) + abs(sin(lean)) * PetController.bodyW * look.width * 0.42)
    }
}

// Local coordinates from the centre of the blob, y down. Held props share the
// body's transforms. Rotate each grip about the object as it tips.
struct PetGrip {
    let center: CGPoint
    let prop: PetProp

    init(_ prop: PetProp, pose: PetPose, height: CGFloat, look: PetLook = .default) {
        self.prop = prop
        let side: CGFloat = prop.x < 0 ? -1 : 1
        let mouth = CGPoint(x: pose.facing * 8 + pose.lookX * 4, y: look.mouthY - 4 - pose.lookY * 3)
        switch prop.kind {
        case .book:
            center = CGPoint(x: 0, y: min(height / 2 - 6, 24) - 1.0 * sin(prop.phase * .pi))
        case .cup:
            let sip = min(1, abs(prop.angle) / 25)
            center = CGPoint(x: mouth.x + side * (5 - 3 * sip), y: mouth.y + 15 - 9 * sip)
        case .cookie:
            center = CGPoint(x: mouth.x + side * (15 - 9 * prop.lift + (look.mouthWidth - 1) * 4 * prop.lift), y: mouth.y + 8 - 6 * prop.lift)
        case .can:
            center = CGPoint(x: side * 20, y: -height / 2 - 21)
        default:
            center = .zero
        }
    }

    var scale: CGFloat { 0.8 + 0.2 * prop.reach }
    var renderedCenter: CGPoint { CGPoint(x: center.x, y: center.y + 6 * (1 - prop.reach)) }

    func paw(_ side: CGFloat) -> CGPoint {
        let local: CGPoint
        switch prop.kind {
        case .book: local = CGPoint(x: side * 17, y: 3)
        case .cup: local = CGPoint(x: side * (prop.x * side > 0 ? 11 : 9), y: 2)
        case .can: local = CGPoint(x: side * 10, y: 1)
        default: local = CGPoint(x: side * 8, y: 3)
        }
        let a = prop.angle * .pi / 180
        return CGPoint(x: renderedCenter.x + scale * (local.x * cos(a) - local.y * sin(a)),
                       y: renderedCenter.y + scale * (local.x * sin(a) + local.y * cos(a)))
    }
}

struct PetGripView: View {
    let grip: PetGrip
    let width, height, thickness: CGFloat
    let c: PetColors

    private func shoulder(_ side: CGFloat) -> CGPoint {
        CGPoint(x: side * (width / 2 - 2), y: grip.prop.kind == .can ? -height * 0.21 : 6)
    }

    private func pawPosition(_ side: CGFloat) -> CGPoint {
        let start = shoulder(side), end = grip.paw(side)
        // By the time the paw is opaque it should already meet the prop.
        let reach = min(1, grip.prop.reach / 0.4)
        return CGPoint(x: start.x + (end.x - start.x) * reach,
                       y: start.y + (end.y - start.y) * reach)
    }

    var body: some View {
        let sides: [CGFloat] = [-1, 1].filter { grip.prop.usesArm($0) }
        ZStack {
            ForEach(sides, id: \.self) { side in
                let paw = pawPosition(side)
                let raised = grip.prop.kind == .can
                let start = shoulder(side)
                let bend = CGPoint(x: raised ? side * (width / 2 + 11 * grip.prop.reach) : start.x,
                                   y: raised ? paw.y + 9 : paw.y + 5)
                Path { path in
                    path.move(to: start)
                    path.addQuadCurve(to: paw, control: bend)
                }
                .stroke(c.limb, style: StrokeStyle(lineWidth: thickness, lineCap: .round))
                .frame(width: width, height: height)
                .offset(x: width / 2, y: height / 2)
                .opacity(min(1, max(0, (grip.prop.reach - 0.15) * 4)))
            }
            PetPropView(prop: grip.prop)
                .scaleEffect(grip.scale)
                .opacity(grip.prop.reach)
                .offset(x: grip.renderedCenter.x, y: grip.renderedCenter.y)
            ForEach(sides, id: \.self) { side in
                let paw = pawPosition(side)
                Circle().fill(LinearGradient(colors: [c.limb, c.foot], startPoint: .top, endPoint: .bottom))
                    .frame(width: thickness, height: thickness)
                    .offset(x: paw.x, y: paw.y)
                    .opacity(min(1, max(0, (grip.prop.reach - 0.15) * 4)))
            }
        }
    }
}

extension PetPose {
    // Keep the actual paw on the fixed window pivot, including custom
    // body sizes. Blend the correction in as the pet reaches up.
    func grabCorrection(_ look: PetLook) -> CGPoint {
        guard rope > 0 else { return .zero }
        let paw = tip(1, look)
        let x = PetController.hand.x - PetController.size.width / 2
        let y = PetController.hand.y - PetController.floor
        return CGPoint(x: (x - paw.x) * rope, y: (y - paw.y - bob - lift) * rope)
    }

    func tip(_ side: CGFloat, _ look: PetLook) -> CGPoint {
        PetArm(side, pose: self, look: look).tip(pose: self, look: look)
    }
}

struct PetLooseProp: View {
    let prop: PetProp
    let pose: PetPose
    let look: PetLook

    var body: some View {
        let side: CGFloat = prop.x < 0 ? -1 : 1
        let hand = pose.tip(side, look)
        ZStack(alignment: .bottom) {
            switch prop.kind {
            case .balloon:
                let release = min(1, prop.phase * 10)
                let end = CGPoint(x: hand.x + (prop.x - hand.x) * release,
                                  y: hand.y + (prop.y - 40 - hand.y) * release)
                let knot = CGPoint(x: prop.x - 14 * sin(prop.angle * .pi / 180),
                                   y: prop.y + 13 - 14 * cos(prop.angle * .pi / 180))
                string(from: end, to: knot)
                PetPropView(prop: prop).offset(x: prop.x, y: -prop.y)
            case .yoyo:
                let y = max(0, hand.y - prop.y - 11)
                string(from: hand, to: CGPoint(x: hand.x, y: y + 5.5))
                PetPropView(prop: prop).offset(x: hand.x, y: -y)
            case .plane where prop.inHand:
                PetPropView(prop: prop).offset(x: hand.x, y: -hand.y + 2)
            default:
                PetPropView(prop: prop).offset(x: prop.x, y: -prop.y)
            }
        }
    }

    private func string(from a: CGPoint, to b: CGPoint) -> some View {
        let dx = b.x - a.x, dy = b.y - a.y
        return Capsule().fill(Color(white: 0.45))
            .frame(width: 1, height: max(1, hypot(dx, dy)))
            .rotationEffect(.radians(atan2(dx, dy)), anchor: .bottom)
            .offset(x: a.x, y: -a.y)
    }
}
