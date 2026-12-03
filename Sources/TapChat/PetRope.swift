import CoreGraphics
import Foundation

// The pet hanging from the cursor by one hand: a pendulum whose pivot is the
// cursor. Before, the swing was pushed by the cursor's acceleration worked
// out from two differences of raw mouse samples, which jumps wildly from one
// frame to the next (the mouse updates at its own rate, not the screen's), so
// a wiggle threw it about, fast and often. Here the pivot follows the cursor
// on a critically damped spring (~40 ms), whose own state gives a smooth,
// bounded acceleration; the swing is integrated in small steps, damped like
// a soft toy in air, held back softly before it would swing over its head,
// and never turns faster than a real hanging toy would.
struct PetRope {
    // From the hand to the middle of the body (points).
    static let length: CGFloat = 64
    static let gravity: CGFloat = 1700
    // How quickly the pivot catches up with the cursor (rad/s, critically damped).
    static let follow: CGFloat = 18
    static let maxPush: CGFloat = 6500      // pt/s², the most the cursor can push
    static let damping: CGFloat = 3.6       // per second
    static let maxSpin: CGFloat = 6         // rad/s
    static let limit: CGFloat = 0.95        // rad (~60°) from where it rests

    // The swing, from where it rests (+: the body to the left, as it lags
    // behind a cursor moving right), and its speed.
    var theta: CGFloat = 0
    var omega: CGFloat = 0
    private var pivot = CGPoint.zero
    private var pivotV = CGVector.zero

    init(at cursor: CGPoint = .zero) { pivot = cursor }

    mutating func start(at cursor: CGPoint) {
        self = PetRope(at: cursor)
    }

    mutating func step(cursor: CGPoint, dt: CGFloat) {
        guard dt > 0, cursor.x.isFinite, cursor.y.isFinite else { return }
        let n = max(1, Int((dt / (1.0 / 240)).rounded(.up)))
        let h = dt / CGFloat(n)
        let w = Self.follow
        for _ in 0..<n {
            // The pivot's spring: its acceleration is the push on the swing.
            var ax = w * w * (cursor.x - pivot.x) - 2 * w * pivotV.dx
            var ay = w * w * (cursor.y - pivot.y) - 2 * w * pivotV.dy
            let a = hypot(ax, ay)
            if a > Self.maxPush { ax *= Self.maxPush / a; ay *= Self.maxPush / a }
            pivotV.dx += ax * h; pivotV.dy += ay * h
            pivot.x += pivotV.dx * h; pivot.y += pivotV.dy * h
            // A pendulum on a moving pivot (y up): pulled up, it weighs more;
            // pushed sideways, it lags behind.
            let g = max(200, Self.gravity + ay)
            var alpha = -(g / Self.length) * sin(theta) + (ax / Self.length) * cos(theta) - Self.damping * omega
            // Past the limit, a soft stop (a spring) instead of swinging over.
            let over = abs(theta) - Self.limit
            if over > 0 { alpha -= (theta > 0 ? 1 : -1) * over * 900 + omega * 6 }
            omega = max(-Self.maxSpin, min(Self.maxSpin, omega + alpha * h))
            theta += omega * h
        }
        if !theta.isFinite || !omega.isFinite { theta = 0; omega = 0 }
    }
}
