import Foundation

// Each pool gets a shuffled pass. Recent choices are shared across pools,
// so switching from a head pat to a cheek rub doesn't replay the same act.
struct PetRepertoire {
    typealias Kind = PetController.ActKind
    private var remaining: [[Kind]: [Kind]] = [:]
    private var recent: [Kind] = []

    mutating func draw(_ choices: [Kind]) -> Kind {
        precondition(!choices.isEmpty)
        var bag = remaining[choices] ?? []
        if bag.isEmpty {
            var seen = Set<Kind>()
            bag = choices.filter { seen.insert($0).inserted }.shuffled()
        }
        // Defer recent gestures to later in this pass. At the end of a
        // pass, borrow a fresh choice if the last card was just seen.
        let index = bag.lastIndex { !recent.contains($0) }
            ?? bag.lastIndex { $0 != recent.last }
        let kind: Kind
        if let index {
            kind = bag.remove(at: index)
        } else {
            kind = choices.filter { $0 != recent.last }.randomElement() ?? choices[0]
            bag.removeAll()
        }
        remaining[choices] = bag
        recent.append(kind)
        if recent.count > 4 { recent.removeFirst() }
        return kind
    }
}

extension PetTargets {
    // Local time keeps the two beats of a gesture together even if a
    // frame arrives late. The springs supply the follow-through.
    mutating func respond(_ kind: PetController.ActKind, progress p: Double, side s: CGFloat) {
        let e = bell(p)
        func pulse(_ start: Double, _ end: Double) -> CGFloat { bell((p - start) / (end - start)) }
        let first = pulse(0, 0.48), second = pulse(0.4, 1)
        let nearRight = s > 0
        switch kind {
        case .patBack:
            // Wait for the pat to land, then give two small pats back.
            let tap = pulse(0.22, 0.49) + pulse(0.51, 0.79)
            let paw = 105 * e + 40 * tap
            if nearRight { armR = paw } else { armL = paw }
            lookX = s * e; lookY = 0.75 * e
            lean += 7 * s * tap; sprout -= 13 * s * tap
            smile += 0.5 * e; joy = 0.9 * second
        case .crownDip:
            let dip = first + 0.55 * pulse(0.52, 0.87)
            squash += 0.13 * dip - 0.035 * pulse(0.35, 0.62)
            lookY = -0.7 * dip; lid = min(lid, 1 - 0.98 * e)
            sprout += s * (22 * first - 16 * second)
            smile += 0.5 * e; blush += 0.6 * e
        case .slowBlink:
            let shut = min(1, 1.6 * e)
            lid = min(lid, 1 - shut); lean += s * 4 * e
            smile += 0.5 * second; grin = 0.22 * second
            blush += 0.5 * e; squash += 0.04 * e
        case .tiptoe:
            squash += 0.06 * first - 0.11 * second
            lookY = e; armL = 38 * e; armR = armL
            footL = 3 * second; footR = footL
            sprout += 14 * s * second; joy = second
            smile += 0.5 * e; mouth = 0.18 * second
        case .cheekPress:
            let press = min(1, 1.4 * e)
            lean += 10 * s * press; wink = s * press
            lookX = 0.7 * s * e; blush += 0.65 * e
            smile += 0.45 * e; smirk = s * e
            squash += 0.055 * second
        case .shyPeek:
            lookX = s * (second - first); lookY = -0.75 * first
            lean += s * (6 * second - 9 * first)
            lid = min(lid, 1 - first); blush += 0.65 * e
            grin = -0.3 * first + 0.28 * second
            smile += 0.55 * second; smirk = -s * second
            if nearRight { footL = 4 * first } else { footR = 4 * first }
        case .pawSqueeze:
            let squeeze = first + 0.8 * second
            armL = 75 * squeeze; armR = armL
            squash += 0.09 * squeeze; lean += 4 * s * (first - second)
            lid = min(lid, 1 - min(1, 1.7 * e))
            smile += 0.55 * e; blush += 0.6 * squeeze; sprout -= 9 * s * e
        case .stifleLaugh:
            let laugh = pulse(0.37, 0.61) + pulse(0.62, 0.8) + pulse(0.81, 1)
            grin = -0.48 * first + 0.35 * laugh
            smile += 0.5 * e; mouth = 0.58 * laugh
            squash += 0.09 * laugh; joy = min(1, 1.6 * second)
            lean += s * (4 * first - 7 * second); blush += 0.6 * e
        case .toeRipple:
            let a = first + 0.55 * pulse(0.55, 0.86)
            let b = pulse(0.22, 0.65) + 0.5 * pulse(0.73, 1)
            footL = 8 * (nearRight ? b : a); footR = 8 * (nearRight ? a : b)
            lean += 8 * s * (b - a); lookY = -e; lookX = s * (a - b)
            smile += 0.55 * e; mouth = 0.24 * b; sprout += 14 * s * (a - b)
        case .bellyBreath:
            // A surprised inhale, a held beat, then a long happy exhale.
            let inhale = pulse(0, 0.63)
            squash -= 0.11 * inhale; squash += 0.09 * second
            wide = 0.75 * inhale; grin = -0.43 * inhale + 0.18 * second
            mouth = 0.38 * inhale; smile += 0.55 * second - 0.4 * inhale
            lid = min(lid, 1 - second); armL = 42 * inhale; armR = armL
        case .crookedSmile:
            lookX = s * 0.75 * e; smirk = s * e
            smile += 0.45 * e; grin = 0.27 * second
            lean += 5 * s * first; lid = min(lid, 1 - 0.35 * first)
        case .sproutCheck:
            // The eyes lead, the top follows, then the eyes check the other side.
            lookY = e; lookX = s * (first - second)
            sprout += 24 * s * (pulse(0.1, 0.58) - pulse(0.57, 1))
            lean -= 5 * s * (first - second); wide = 0.45 * e
            mouth = 0.15 * first; smile += 0.35 * second
        case .balance:
            lean += s * (10 * first - 4 * second)
            if nearRight { footL = 7 * first } else { footR = 7 * first }
            armL = 60 * e; armR = armL
            sprout -= 17 * s * first; lookY = -0.6 * first
            smile += 0.4 * second - 0.28 * first; grin = -0.25 * first
        case .listeningTilt:
            lean += s * (8 * first - 5 * second)
            lookX = 0.7 * s * e; lookY = 0.55 * e
            browShow = 0.6 * first; brow = -0.5 * e
            sprout -= 16 * s * e; smile += 0.4 * second
        case .quietWhistle:
            let note = first + 0.7 * second
            grin = -0.52 * note; smile -= 0.38 * note; mouth = 0.32 * note
            lid = min(lid, 1 - 0.8 * e); lookY = 0.55 * e
            lean += 5 * s * (first - second); sprout += 12 * s * note
        case .leafBow:
            let bow = pulse(0.15, 0.82)
            lookY = first - bow
            sprout += s * (28 * bow - 12 * pulse(0.66, 1))
            squash += 0.12 * bow; lid = min(lid, 1 - bow)
            smile += 0.48 * second
        case .doubleBlink:
            let blink = pulse(0.08, 0.29) + pulse(0.39, 0.67)
            lid = min(lid, 1 - blink); wide = 0.5 * second
            lean += 5 * s * second; smile += 0.45 * second
            smirk = -s * second
        case .sleepySink:
            let settle = min(1, 1.45 * e)
            squash += 0.16 * settle; lid = min(lid, 1 - settle)
            lean += s * 7 * second; sprout -= 17 * s * second
            smile += 0.35 * e; blush += 0.55 * second
        case .pawCanopy:
            let reach = min(1, 1.35 * e)
            armL = 155 * reach; armR = armL
            lookY = first; squash -= 0.09 * first
            squash += 0.07 * second; joy = second; smile += 0.5 * e
        case .patEcho:
            let echo = pulse(0.14, 0.49) + 0.6 * pulse(0.5, 0.84)
            squash += 0.13 * echo; sprout += s * (19 * first - 13 * second)
            if nearRight { armR = 155 * second } else { armL = 155 * second }
            lid = min(lid, 1 - echo); smile += 0.48 * e
        case .skySmile:
            lookX = s * (first - second); lookY = e
            browShow = first; brow = -0.55 * first
            mouth = 0.28 * first; grin = 0.4 * second
            smile += 0.55 * second; squash -= 0.065 * e
        case .kickPair:
            let tap = pulse(0.18, 0.46) + pulse(0.5, 0.82)
            footL = 7 * tap; footR = footL
            armL = 68 * e; armR = armL
            squash += 0.085 * tap; joy = e; smile += 0.55 * e
        case .bubbleLaugh:
            let pop = pulse(0.42, 0.65) + 0.7 * pulse(0.7, 0.95)
            mouth = 0.24 * first + 0.76 * pop
            grin = -0.5 * first + 0.28 * second
            smile += 0.55 * second; squash += 0.1 * pop
            sprout += 17 * s * pop; joy = second
        case .tummyTuck:
            let tuck = min(1, 1.6 * e)
            footL = 5 * tuck; footR = footL
            lookY = -first; squash += 0.15 * tuck
            armL = 38 * second; armR = armL
            blush += 0.6 * e; lid = min(lid, 1 - second); smile += 0.47 * e
        case .drumRoll:
            let beat = sin(8 * .pi * p) * e
            armL = 66 * e + 24 * beat * s; armR = 66 * e - 24 * beat * s
            lean += 5 * beat * s; lookY = -0.75 * first
            mouth = 0.38 * second; smile += 0.5 * second
        case .wiggleStop:
            let shake = sin(6 * .pi * p) * pulse(0, 0.67)
            lean += 11 * s * shake; sprout -= 18 * s * shake
            armL = 80 * second; armR = armL
            wide = second; grin = -0.38 * second; mouth = 0.22 * second
        case .heelRock:
            let rock = first - second
            lean += 10 * s * rock; armL = 52 * e; armR = armL
            footL = 7 * (nearRight ? first : second)
            footR = 7 * (nearRight ? second : first)
            lookX = -s * rock; wink = s * second; smile += 0.52 * e
        case .cheekRest:
            let rest = min(1, 1.45 * second)
            if nearRight { armR = 123 * e } else { armL = 123 * e }
            lean += s * 12 * rest; lid = min(lid, 1 - rest)
            smile += 0.43 * rest; squash += 0.06 * rest; blush += 0.52 * e
        case .peekAround:
            lean += s * (12 * first - 7 * second)
            lookX = s * (second - first); wide = second
            sprout += s * 13 * second; smile += 0.44 * second
            if nearRight { armL = 110 * first } else { armR = 110 * first }
        case .sideStretchPat:
            let reach = pulse(0.08, 0.86)
            if nearRight { armL = 163 * reach } else { armR = 163 * reach }
            lean += s * 14 * reach; squash -= 0.085 * reach
            lid = min(lid, 1 - reach); smile += 0.45 * second
        case .bashfulWave:
            let flutter = sin(6 * .pi * p) * second
            let paw = 130 * second + 20 * flutter
            if nearRight { armR = paw } else { armL = paw }
            lookY = -first; lookX = s * second
            blush += 0.62 * e; smirk = s * first
            lean -= 6 * s * first; smile += 0.47 * second
        case .pushBack:
            let push = pulse(0.23, 0.77)
            lean += s * (11 * push - 6 * first)
            if nearRight { armR = 95 * push; footL = 5 * push }
            else { armL = 95 * push; footR = 5 * push }
            browShow = first; brow = 0.62 * first
            joy = second; smile += 0.5 * second
        case .switchWink:
            wink = s * (first - second); smirk = s * (second - first)
            lookX = s * (second - first); lean += 6 * s * (first - second)
            grin = 0.22 * e; smile += 0.52 * e
        case .leafPendulum:
            let swing = sin(4 * .pi * p) * e
            sprout += 23 * s * swing; lookX = s * swing; lookY = e
            lean -= 3 * s * swing; smile += 0.25 * second
        case .tinySigh:
            squash += 0.09 * second - 0.07 * first
            armL = 26 * first; armR = armL
            lid = min(lid, 1 - 0.87 * second); mouth = 0.32 * second
            grin = -0.42 * second; sprout -= s * 14 * second
        case .daydream:
            lookX = 0.85 * s * e; lookY = 0.68 * e
            lid = min(lid, 1 - 0.55 * e); lean -= 5 * s * e
            smile += 0.33 * second; blush += 0.32 * second
        case .toeCheck:
            lookY = -e; lookX = 0.72 * s * e
            if nearRight { footR = 6 * second } else { footL = 6 * second }
            lean -= 7 * s * second; browShow = first; brow = -0.5 * first
            smile += 0.31 * second
        case .almostSneeze:
            squash -= 0.08 * first; sprout -= 17 * s * first
            mouth = 0.42 * first; grin = -0.5 * first
            lid = min(lid, 1 - first); wide = second
            lean += 4 * s * second; browShow = second; brow = -0.7 * second
        case .smallVictory:
            let lift = pulse(0.19, 0.93)
            if nearRight { armR = 121 * lift } else { armL = 121 * lift }
            squash += 0.07 * first - 0.065 * second
            smile += 0.5 * e; wink = s * second; lean -= 6 * s * second
        default: respondToTouch(kind, progress: p, side: s)
        }
    }

    private mutating func respondToTouch(_ kind: PetController.ActKind, progress p: Double, side s: CGFloat) {
        func pulse(_ start: Double, _ end: Double) -> CGFloat { bell((p - start) / (end - start)) }
        let nearRight = s > 0
        func pair(_ near: CGFloat, _ far: CGFloat) -> (CGFloat, CGFloat) {
            nearRight ? (near, far) : (far, near)
        }
        let e = bell(p), hold = min(1, 1.45 * e)
        let first = pulse(0, 0.5), late = pulse(0.29, 1), release = pulse(0.52, 1)
        let sweep = first - release, flutter = sin(6 * .pi * p) * e
        switch kind {
        case .leafSalute:
            (armR, armL) = pair(146 * hold, 26 * release)
            lean = 8 * s * sweep; wink = s * first; sprout = -24 * s * late
            grin = 0.42 * late
        case .haloWobble:
            lookY = hold; lookX = flutter * s
            sprout = 35 * s * flutter; lean = -7 * s * flutter
            wide = first; smile += 0.5 * release
        case .chinNest:
            armR = 95 * hold; armL = 95 * hold
            squash = 0.09 * late; lid = 1 - late
            lean = 11 * s * release; smile += 0.35 * late
        case .bellyBounce:
            let bounce = abs(flutter)
            squash = 0.13 * bounce; grin = 0.45 * e
            armR = 72 * bounce; armL = armR; sprout = 17 * s * sweep
        case .drumPause:
            (armR, armL) = pair(90 * first, 90 * release)
            lookY = -hold; wide = pulse(0.36, 0.63)
            lean = 9 * s * sweep; grin = 0.38 * release
        case .curledToes:
            footR = 5 * late; footL = footR
            lid = 1 - first; sprout = -18 * s * first
            squash = 0.12 * e; grin = 0.35 * release
        case .cheekFlutter:
            (armR, armL) = pair(110 * hold + 16 * flutter, 28 * late)
            lean = 10 * s * e; wink = s * hold; smile += 0.38 * late
        case .pawPromise:
            (armR, armL) = pair(84 * hold, 49 * late)
            lean = s * 9 * late; lookX = s * hold
            squash = 0.08 * release; smile += 0.42 * e
        case .shyTurn:
            lean = -12 * s * sweep; lookX = -s * first + s * release
            lid = 1 - first; smirk = s * 0.45 * release
            (armR, armL) = pair(28 * late, 90 * first)
        case .leafFan:
            sprout += 26 * s * flutter; lookY = e; smile += 0.42 * release
            lid = min(lid, 1 - 0.8 * hold); lean -= 4 * s * flutter
        case .lookBetweenPaws:
            (armR, armL) = pair(140 * hold, 140 * hold)
            lookX = s * sweep; lookY = 0.9 * e; wide = release
            squash += 0.075 * first; grin = 0.3 * release
        case .rainHood:
            (armR, armL) = pair(163 * hold, 119 * late)
            lean -= 10 * s * e; lid = min(lid, 1 - first)
            wink = s * late; smile += 0.37 * late
        case .pillowNod:
            let nod = pulse(0, 0.42) + 0.75 * pulse(0.41, 1)
            squash += 0.11 * nod; lookY = -nod; sprout += 21 * s * nod
            lid = min(lid, 1 - hold); smile += 0.41 * e
        case .leafSurprise:
            lookY = first; wide = first; mouth = 0.43 * first
            sprout -= 32 * s * late; (armR, armL) = pair(84 * late, 84 * late)
            squash -= 0.1 * late; joy = release; smile += 0.54 * release
        case .slowReach:
            (armR, armL) = pair(158 * late, 45 * e); (footR, footL) = pair(0, 5 * late)
            lookX = s * e; lookY = hold; lean += 8 * s * late
            squash -= 0.09 * late; grin = 0.32 * release
        case .flattenAndPeek:
            squash += 0.19 * hold; (armR, armL) = pair(48 * first, 48 * first)
            lid = min(lid, 1 - hold); wink = s * release
            sprout += 18 * s * release; smile += 0.48 * e
        case .gentleShake:
            lookX = s * flutter; lean += 6 * s * flutter
            sprout -= 19 * s * flutter; lid = min(lid, 1 - hold)
            smile += 0.55 * e; blush += 0.5 * late
        case .tinyCrown:
            (armR, armL) = pair(160 * first, 160 * late)
            sprout += s * 18 * sweep; lookY = e; lean += 5 * s * sweep
            browShow = first; brow = -0.7 * first; smirk = s * release
        case .sunrise:
            squash += 0.1 * first - 0.14 * late
            (armR, armL) = pair(100 * late, 100 * late); lid = min(lid, 1 - first)
            joy = release; lookY = late; smile += 0.59 * late
        case .bicycle:
            (footR, footL) = pair(4 * (e + flutter), 4 * (e - flutter))
            lean += s * 5 * flutter; (armR, armL) = pair(77 * e, 77 * e)
            joy = hold; smile += 0.5 * e; mouth = 0.35 * e
        case .hushGiggle:
            let laugh = abs(flutter)
            (armR, armL) = pair(115 * hold, 33 * laugh); squash += 0.08 * laugh
            grin = -0.36 * first + 0.4 * release; smile += 0.5 * late
            lid = min(lid, 1 - 0.95 * hold); blush += 0.55 * late
        case .toePoint:
            (footR, footL) = pair(9 * late, 0); (armR, armL) = pair(20 * e, 92 * hold)
            lookY = -hold; lookX = s * e; lean -= 11 * s * late
            browShow = first; brow = 0.55 * first; smile += 0.49 * release
        case .tummyWave:
            squash += 0.09 * flutter; sprout -= 16 * s * flutter
            (armR, armL) = pair(65 * (e + flutter), 65 * (e - flutter))
            grin = 0.3 * hold; joy = late
        case .giggleFreeze:
            let rattle = pulse(0, 0.52) * sin(10 * .pi * p)
            lean -= 8 * s * rattle; mouth = 0.66 * first
            joy = first; wide = late; grin = -0.51 * late
            (armR, armL) = pair(71 * hold, 71 * hold); smile -= 0.32 * late
        case .squeal:
            squash += 0.14 * first - 0.12 * late
            (footR, footL) = pair(6 * release, 6 * release); (armR, armL) = pair(150 * late, 150 * late)
            mouth = 0.75 * late; joy = late; smile += 0.52 * late
        case .oneTwoThree:
            let last = pulse(0.58, 0.99)
            let a = 7 * pulse(0, 0.27) + 5 * last
            let b = 7 * pulse(0.28, 0.57) + 5 * last
            (footR, footL) = pair(a, b)
            lean += s * 6 * first; squash += 0.12 * last
            wink = s * last; smile += 0.45 * e
        case .guardBelly:
            (armR, armL) = pair(46 * hold, 46 * hold); (footR, footL) = pair(7 * first, 7 * late)
            squash += 0.13 * hold; lean -= s * 7 * e
            brow = 0.6 * first; browShow = first; joy = release
        case .roundEyes:
            lookY = -first; wide = hold; mouth = 0.47 * e
            grin = -0.47 * e; squash -= 0.08 * first
            lid = min(lid, 1 - release); blush += 0.6 * late
        case .tickleRoll:
            lean += 15 * s * sweep; (footR, footL) = pair(8 * first, 8 * late)
            sprout -= 22 * s * sweep; smile += 0.53 * e; joy = hold
            mouth = 0.5 * abs(sweep)
        case .sideBounce:
            lean -= 10 * s * first; lean += 13 * s * late
            (armR, armL) = pair(100 * late, 42 * first); wink = s * late
            squash += 0.09 * first; smile += 0.5 * release
        case .pawHandshake:
            let shake = sin(8 * .pi * p) * late
            (armR, armL) = pair(87 * hold + 17 * shake, 0); lookX = s * e
            lean += s * (7 * e + 2 * shake); smile += 0.5 * late
        case .doubleTakePat:
            lookX = s * (first - pulse(0.41, 0.59) + release)
            lean += 7 * s * release; wide = first
            smirk = s * late; browShow = first; brow = -first
        case .hideSmile:
            (armR, armL) = pair(126 * first, 118 * late); lean -= 8 * s * e
            blush += 0.65 * hold; grin = -0.3 * first + 0.4 * release
            lookY = -first; wink = -s * release
        case .shoulderRub:
            let rub = abs(flutter)
            lean += s * (8 * hold + 4 * rub); (armR, armL) = pair(73 * e, 0)
            squash += 0.06 * rub; lid = min(lid, 1 - hold); smile += 0.55 * e
        case .hugAndRelease:
            (armR, armL) = pair(112 * first + 26 * late, 112 * first + 26 * late)
            squash -= 0.08 * first; squash += 0.13 * late
            lid = min(lid, 1 - late); smile += 0.56 * late; blush += 0.57 * late
        case .peekUnderArm:
            (armR, armL) = pair(149 * hold, 26 * e); lean += s * 13 * e
            lookX = -s * late; lookY = -e; wide = late
            smirk = -s * release; smile += 0.34 * release
        case .oppositeTap:
            (armR, armL) = pair(0, 108 * late); (footR, footL) = pair(5 * late, 0)
            lookX = -s * late; lean -= s * 8 * late
            smile += 0.45 * e; wink = s * first; sprout += 17 * s * first
        case .bashfulShuffle:
            (footR, footL) = pair(4 * first, 4 * release); lean += 5 * s * sweep
            lookY = -hold; lookX = s * release; blush += 0.65 * hold
            grin = -0.3 * first; smile += 0.43 * release
        case .softKiss:
            lean += s * 11 * e; lookX = s * first
            grin = -0.55 * hold; mouth = 0.25 * late; smile -= 0.34 * hold
            lid = min(lid, 1 - hold); blush += 0.55 * release
        case .watchSpeck:
            lookX = s * sweep; lookY = e * sin(3 * .pi * p)
            lean += 5 * s * sweep; wide = first; mouth = 0.17 * late
        case .countBeats:
            let beat = abs(flutter)
            (footR, footL) = pair(4 * beat, 0); sprout += 14 * s * beat
            lookY = -0.6 * e; smile += 0.3 * late; lid = min(lid, 1 - 0.6 * e)
        case .sleepCatch:
            lid = min(lid, 1 - first); squash += 0.1 * first - 0.06 * release
            lean -= 11 * s * first; wide = release; mouth = 0.27 * release
            sprout += 22 * s * release
        case .tinyShrug:
            (armR, armL) = pair(76 * first, 69 * late); browShow = hold; brow = -e
            smirk = -s * late; lean -= 5 * s * sweep; lookY = 0.65 * e
        case .dustFoot:
            (footR, footL) = pair(8 * hold, 0); lean -= 10 * s * e
            lookY = -e; (armR, armL) = pair(22 * abs(flutter), 75 * hold)
            grin = -0.21 * first; smile += 0.3 * release
        case .leafListen:
            sprout += 34 * s * first - 11 * s * release
            lean += 7 * s * late; lookX = s * hold
            browShow = late; brow = -0.7 * late; mouth = 0.19 * first
        case .privateJoke:
            lookX = -s * first; smirk = s * hold; grin = 0.31 * late
            smile += 0.45 * late; squash += 0.047 * abs(flutter)
            lid = min(lid, 1 - release)
        case .traceArc:
            (armR, armL) = pair(140 * e, 0); lookY = e; lookX = s * sweep
            lean += s * 7 * first; sprout -= 14 * s * late; smile += 0.26 * release
        case .deepFocus:
            lookY = -0.48 * hold; browShow = e; brow = 0.66 * hold
            smile -= 0.35 * first; grin = -0.22 * e; lean += 4 * s * late
            lid = min(lid, 1 - release)
        case .slowUnfold:
            squash += 0.08 * first - 0.1 * late
            (armR, armL) = pair(95 * late, 66 * release); lid = min(lid, 1 - first)
            sprout += 15 * s * release; smile += 0.38 * release
        default: detailGesture(kind, progress: p, side: s)
        }
    }
}

extension PetController.ActKind {
    static let headTouches: [Self] = [.leafBow, .doubleBlink, .sleepySink, .pawCanopy, .patEcho, .skySmile,
        .leafSalute, .haloWobble, .chinNest, .leafFan, .lookBetweenPaws, .rainHood, .pillowNod, .leafSurprise, .slowReach, .flattenAndPeek, .gentleShake, .tinyCrown, .sunrise]
    static let bellyTouches: [Self] = [.kickPair, .bubbleLaugh, .tummyTuck, .drumRoll, .wiggleStop, .heelRock,
        .bellyBounce, .drumPause, .curledToes, .bicycle, .hushGiggle, .toePoint, .tummyWave, .giggleFreeze, .squeal, .oneTwoThree, .guardBelly, .roundEyes, .tickleRoll]
    static let sideTouches: [Self] = [.cheekRest, .peekAround, .sideStretchPat, .bashfulWave, .pushBack, .switchWink,
        .cheekFlutter, .pawPromise, .shyTurn, .sideBounce, .pawHandshake, .doubleTakePat, .hideSmile, .shoulderRub, .hugAndRelease, .peekUnderArm, .oppositeTap, .bashfulShuffle, .softKiss]
    static let idleExpressions: [Self] = quietFaces + [.leafPendulum, .tinySigh, .daydream, .toeCheck, .almostSneeze, .smallVictory,
        .watchSpeck, .countBeats, .sleepCatch, .tinyShrug, .dustFoot, .leafListen, .privateJoke, .traceArc, .deepFocus, .slowUnfold]
    static let contactExpressions: [Self] = [.leafSpring, .leafCatch, .cheekRipple, .winkAndWave, .noseScrunch, .popEyes, .pawTap, .pawTwirl, .bellyPop, .giggleHiccup, .toeFlick, .heelClick]
    static let touchExpressions = headTouches + bellyTouches + sideTouches + contactExpressions + directGestures + tapReplies + strokeGestures

    var hasOwnExpression: Bool {
        switch self {
        case .patBack, .crownDip, .slowBlink, .tiptoe, .cheekPress, .shyPeek, .pawSqueeze,
             .stifleLaugh, .toeRipple, .bellyBreath: true
        case .leafBow, .doubleBlink, .sleepySink, .pawCanopy, .patEcho, .skySmile: true
        case .kickPair, .bubbleLaugh, .tummyTuck, .drumRoll, .wiggleStop, .heelRock: true
        case .cheekRest, .peekAround, .sideStretchPat, .bashfulWave, .pushBack, .switchWink: true
        case .leafSalute, .haloWobble, .chinNest, .bellyBounce, .drumPause, .curledToes, .cheekFlutter, .pawPromise, .shyTurn: true
        case .leafFan, .lookBetweenPaws, .rainHood, .pillowNod, .leafSurprise, .slowReach, .flattenAndPeek, .gentleShake, .tinyCrown, .sunrise: true
        case .bicycle, .hushGiggle, .toePoint, .tummyWave, .giggleFreeze, .squeal, .oneTwoThree, .guardBelly, .roundEyes, .tickleRoll: true
        case .sideBounce, .pawHandshake, .doubleTakePat, .hideSmile, .shoulderRub, .hugAndRelease, .peekUnderArm, .oppositeTap, .bashfulShuffle, .softKiss: true
        default: Self.contactExpressions.contains(self) || Self.directGestures.contains(self) || Self.tapReplies.contains(self) || Self.strokeGestures.contains(self)
        }
    }
}

extension PetPose {
    mutating func easeExpression(_ target: PetTargets, dt: CGFloat) {
        ease(&wink, target.wink, 18, dt)
        ease(&cheekTint, target.cheekTint, 13, dt)
        ease(&grin, target.grin, 14, dt)
        ease(&smirk, target.smirk, 12, dt)
    }
}

extension PetController.ActKind {
    var quietAlternative: Self {
        switch self {
        case .circleTrace, .noseBuzz, .crestTremble, .bellyEncore, .tummyFlutter: .cheekGlow
        case .patBrace, .toeSpring, .regainBalance, .crestFlick: .almostSmile
        case .backflip, .bigJump, .jumpingJacks, .skipRope, .cheer, .tinyBounce, .zoomies: .skySmile
        case .spin, .dance, .propeller, .floaty, .rainbow, .bellyUp: .crookedSmile
        case .wiggle, .trip, .tickleRoll, .giggleFreeze: .cheekPress
        default: self
        }
    }
}
