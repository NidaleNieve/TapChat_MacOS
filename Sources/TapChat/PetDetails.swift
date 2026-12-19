import Foundation

extension PetController.ActKind {
    static let directGestures: [Self] = [.crestFlick, .crestBalance, .crownCushion, .peekUp, .lidChase, .winkTilt, .cheekGlow, .cheekDimple, .noseBob, .sniffTwice, .pawOffer, .pawSnap, .bellyDrum, .puffOut, .toeHide, .toeSpring]
    static let tapReplies: [Self] = [.crestTremble, .crownEcho, .eyeEcho, .cheekMelt, .noseBuzz, .pawCatch, .bellyEncore, .toeDuet]
    static let strokeGestures: [Self] = [.followSweep, .chinLift, .patBrace, .eyeRelay, .circleTrace, .cheekPillow, .palmRest, .edgeTickle, .pawSlide, .toeSweep, .tummyFlutter, .leafComb]
    static let quietFaces: [Self] = [.almostSmile, .secondThought, .longLook, .halfYawn, .proudChin, .secretChuckle]
    static let landingGestures: [Self] = [.softStep, .floorTest, .leafSteady, .regainBalance]
}

extension PetTargets {
    // All offsets are mirrored around the side being touched. Phasing each
    // part separately lets the gaze lead, then the paws, then the expression.
    mutating func detailGesture(_ kind: PetController.ActKind, progress p: Double, side s: CGFloat) {
        func beat(_ a: Double, _ b: Double) -> CGFloat { bell((p - a) / (b - a)) }
        func pair(_ near: CGFloat, _ far: CGFloat) -> (CGFloat, CGFloat) {
            s > 0 ? (near, far) : (far, near)
        }
        let e = bell(p), early = beat(0, 0.41), late = beat(0.34, 1)
        let hold = min(1, 1.5 * e), settle = beat(0.62, 1)
        let twice = early + 0.72 * beat(0.43, 0.76)
        let wave = e * CGFloat(sin(p * 4 * .pi))
        switch kind {
        case .crestFlick:
            lookY = hold; lookX = s * (early - late)
            sprout += s * (36 * early - 23 * late + 9 * settle)
            lean -= 6 * s * early; mouth = 0.26 * early; smile += 0.5 * late
        case .crestBalance:
            lookY = e; sprout += 27 * s * wave; lean -= 8 * s * wave
            (armR, armL) = pair(28 * e, 88 * e)
            (footR, footL) = pair(6 * late, 0)
            grin = -0.33 * e; smile += 0.38 * settle
        case .crownCushion:
            squash += 0.13 * early - 0.055 * late; lid = min(lid, 1 - hold)
            (armR, armL) = pair(136 * e, 122 * late)
            sprout -= 18 * s * early; smile += 0.48 * late
        case .peekUp:
            lookY = hold; lookX = s * late; lid = min(lid, 1 - early)
            wink = -s * beat(0.18, 0.7); squash -= 0.085 * late
            brow = -0.6 * late; browShow = late; smirk = s * late; smile += 0.36 * late
        case .lidChase:
            wink = s * (early - beat(0.25, 0.69) + 0.75 * settle)
            lean += 5 * s * (early - late); smile += 0.42 * e
            cheekTint = s * 0.42 * wink * s
        case .winkTilt:
            wink = s * hold; brow = -0.7 * e; browShow = e
            lean += 10 * s * late; grin = 0.28 * late; smile += 0.46 * late
            (armR, armL) = pair(0, 75 * late)
        case .cheekGlow:
            cheekTint = 0.46 * s * hold; blush += 0.22 * e
            lean += 8 * s * late; smirk = -s * early
            lid = min(lid, 1 - 0.76 * late); smile += 0.5 * late
        case .cheekDimple:
            cheekTint = 0.4 * s * twice; wink = s * twice
            grin = -0.28 * early + 0.31 * late; smirk = s * late
            lean -= 7 * s * early; smile += 0.48 * settle
        case .noseBob:
            lookY = -early; squash += 0.11 * early - 0.07 * late
            grin = -0.32 * e; mouth = 0.39 * early; wide = late
            sprout += 18 * s * late; smile += 0.4 * settle
        case .sniffTwice:
            lookX = s * (early - late); lookY = 0.65 * twice
            squash -= 0.065 * twice; grin = -0.42 * twice
            lid = min(lid, 1 - settle); smile += 0.46 * settle
        case .pawOffer:
            (armR, armL) = pair(110 * hold, 17 * late)
            lookX = s * early; lean += 7 * s * e; wink = -s * late
            smile += 0.45 * late; sprout -= s * 12 * late
        case .pawSnap:
            (armR, armL) = pair(145 * early + 70 * late, 45 * late)
            lean -= 9 * s * early; sprout += 17 * s * late
            wide = early; joy = late; smile += 0.48 * late
        case .bellyDrum:
            let drum = beat(0, 0.36) + beat(0.34, 0.7)
            (armR, armL) = pair(62 * early, 62 * beat(0.24, 0.68))
            lookY = -drum; squash += 0.078 * drum; grin = 0.24 * late
            mouth = 0.32 * late; smile += 0.51 * late
        case .puffOut:
            squash -= 0.13 * early; squash += 0.09 * late
            armL = 56 * e; armR = armL; blush += 0.55 * hold
            grin = -0.45 * early; mouth = 0.24 * early; joy = late; smile += 0.52 * late
        case .toeHide:
            (footR, footL) = pair(10 * hold, 0)
            lookX = s * early; lookY = -e; lean -= s * 11 * hold
            (armR, armL) = pair(0, 82 * late); smirk = -s * late; smile += 0.36 * late
        case .toeSpring:
            (footR, footL) = pair(10 * early, 6 * late)
            lean += 8 * s * (late - early); squash += 0.07 * early - 0.08 * late
            (armR, armL) = pair(99 * late, 59 * early); smile += 0.44 * e
        // An answer to another tap in the same spot.
        case .crestTremble:
            let tremble = CGFloat(sin(p * 7 * .pi)) * early
            sprout += 34 * s * tremble; lookY = hold; wide = early
            (armR, armL) = pair(157 * late, 0); lid = min(lid, 1 - late)
            lean += 7 * s * late; smile += 0.38 * settle
        case .crownEcho:
            squash += 0.12 * twice; sprout -= 20 * s * twice
            (armR, armL) = pair(62 * hold + 76 * twice, 18 * e)
            lookY = e; joy = late; smile += 0.5 * e
        case .eyeEcho:
            wink = s * twice; cheekTint = 0.48 * s * e
            (armR, armL) = pair(138 * late, 0)
            smirk = -s * late; smile += 0.47 * e; lean += 6 * s * late
        case .cheekMelt:
            cheekTint = 0.46 * s * hold; blush += 0.28 * e
            squash += 0.115 * late; lean += 11 * s * e; lid = min(lid, 1 - hold)
            sprout -= 20 * s * late; smile += 0.54 * e
        case .noseBuzz:
            lean += 7 * s * wave; lookX = -s * wave; lid = min(lid, 1 - early)
            grin = -0.31 * early; tongue = 0.83 * late; mouth = 0.43 * late; smile += 0.5 * late
        case .pawCatch:
            (armR, armL) = pair(154 * early + 88 * late, 77 * late)
            lookY = early; lookX = s * hold; lean += s * (11 * early - 5 * late)
            mouth = 0.35 * early; smile += 0.43 * late
        case .bellyEncore:
            let laugh = abs(wave)
            joy = hold; grin = 0.31 * e; squash += 0.09 * laugh
            mouth = 0.53 * laugh; lean += s * 9 * wave; smile += 0.51 * hold
            (footR, footL) = pair(7 * max(0, wave), 7 * max(0, -wave))
        case .toeDuet:
            (footR, footL) = pair(8 * twice, 8 * (beat(0.21, 0.46) + settle))
            armR = 6 * footL; armL = 6 * footR
            lean += 6 * s * wave; lookY = -hold; smile += 0.52 * late
        default:
            pathGesture(kind, progress: p, side: s)
        }
    }


    private mutating func pathGesture(_ kind: PetController.ActKind, progress p: Double, side s: CGFloat) {
        func beat(_ a: Double, _ b: Double) -> CGFloat { bell((p - a) / (b - a)) }
        func pair(_ near: CGFloat, _ far: CGFloat) -> (CGFloat, CGFloat) {
            s > 0 ? (near, far) : (far, near)
        }
        let e = bell(p), early = beat(0, 0.45), late = beat(0.33, 1)
        let hold = min(1, 1.45 * e), settle = beat(0.65, 1)
        switch kind {
        case .followSweep:
            sprout += s * (36 * early - 16 * late + 7 * settle)
            lean += 9 * s * beat(0.08, 0.65); lookX = s * hold; lookY = e
            smile += 0.42 * late; wink = -s * settle
        case .chinLift:
            lookY = hold; lid = min(lid, 1 - 0.92 * e)
            squash -= 0.115 * e; grin = 0.26 * late; smile += 0.5 * hold
            armR = 34 * late; armL = armR
        case .patBrace:
            squash += 0.14 * early - 0.07 * late; sprout -= 23 * s * early
            armR = 86 * early; armL = armR; lid = min(lid, 1 - early)
            wide = late; mouth = 0.29 * late; smile += 0.38 * settle
        case .eyeRelay:
            let pass = late - early
            lookX = s * pass; wink = s * pass; cheekTint = 0.42 * s * pass
            smirk = -s * pass; lean += 7 * s * pass; smile += 0.47 * e
        case .circleTrace:
            let orbit = beat(0, 0.84), angle = p * .pi * 2.5
            lookX = s * CGFloat(sin(angle)) * orbit; lookY = CGFloat(cos(angle)) * orbit
            lean += 9 * lookX; sprout -= s * 23 * CGFloat(cos(angle)) * orbit
            grin = -0.38 * early; mouth = 0.25 * early
            lid = min(lid, 1 - settle); smile += 0.48 * settle
        case .cheekPillow:
            (armR, armL) = pair(114 * hold, 0)
            lean += 12 * s * late; cheekTint = 0.42 * s * late
            wink = s * early; lid = min(lid, 1 - late); smile += 0.45 * e
        case .palmRest:
            squash += 0.1 * early - 0.065 * late; lid = min(lid, 1 - hold)
            sprout += 15 * s * late; lean += 5 * s * e; smile += 0.48 * e
            blush += 0.45 * late
        case .edgeTickle:
            (footR, footL) = pair(9 * early, 0)
            (armR, armL) = pair(94 * early, 47 * late)
            lookY = -late; lookX = s * late; lean -= 10 * s * early
            wink = s * late; smile += 0.49 * settle
        case .pawSlide:
            (armR, armL) = pair(160 * beat(0, 0.69), 96 * late)
            lean -= 7 * s * early; lookY = e; lookX = s * (early - late)
            joy = late; smile += 0.47 * late
        case .toeSweep:
            (footR, footL) = pair(9 * late, 9 * early)
            lean += 8 * s * (early - late); sprout += s * 19 * (late - early)
            lookX = s * (late - early); lookY = -e; grin = 0.33 * e
        case .tummyFlutter:
            let flutter = CGFloat(sin(p * 5 * .pi)) * e
            squash += 0.075 * abs(flutter); mouth = 0.43 * abs(flutter)
            (armR, armL) = pair(68 * e + 38 * flutter, 68 * e - 38 * flutter)
            lean += 6 * s * flutter; joy = e; smile += 0.48 * hold
        case .leafComb:
            sprout += 39 * s * beat(0, 0.76) - 19 * s * settle
            lid = min(lid, 1 - e); squash += 0.065 * early
            (armR, armL) = pair(128 * settle, 0)
            smile += 0.42 * late; lookY = settle
        // Quiet idle expressions and landings stay on the existing floor.
        case .almostSmile:
            lookX = -s * early; grin = -0.21 * early + 0.32 * late
            smirk = s * e; smile += 0.52 * late - 0.24 * early
            cheekTint = 0.36 * s * late; lid = min(lid, 1 - settle)
        case .secondThought:
            let doubt = beat(0.26, 0.68)
            smile += 0.41 * (early + settle) - 0.32 * doubt
            grin = -0.41 * doubt; wide = doubt; mouth = 0.34 * doubt
            lean += 7 * s * doubt; brow = -0.68 * doubt; browShow = doubt
        case .longLook:
            lookX = s * (beat(0, 0.72) - beat(0.65, 0.88))
            lean += 8 * s * beat(0.14, 0.8); smirk = s * late; smile += 0.34 * settle
        case .halfYawn:
            let yawn = beat(0.07, 0.58)
            mouth = 0.67 * yawn; lid = min(lid, 1 - yawn)
            (armR, armL) = pair(87 * yawn, 0); squash -= 0.09 * yawn
            grin = -0.39 * e; smile += 0.31 * settle - 0.32 * yawn; wink = -s * late
        case .proudChin:
            lookY = 0.76 * late; squash -= 0.09 * late
            smirk = s * e; lid = min(lid, 1 - 0.42 * late)
            armR = 28 * e; armL = armR; smile += 0.38 * late
        case .secretChuckle:
            let laugh = beat(0.16, 0.43) + beat(0.49, 0.76)
            blush += 0.58 * laugh; lookX = -s * early
            lid = min(lid, 1 - 0.89 * laugh); grin = 0.29 * e
            squash += 0.06 * laugh; smile += 0.43 * hold
        case .softStep:
            (footR, footL) = pair(6 * early, 3 * beat(0.2, 0.61))
            lean -= 6 * s * early; squash += 0.07 * beat(0.18, 0.65)
            lookY = -early; smile += 0.4 * late; lid = min(lid, 1 - late)
        case .floorTest:
            let test = beat(0.18, 0.47) + beat(0.49, 0.76)
            lookY = -hold; lookX = s * e; (footR, footL) = pair(7 * test, 0)
            lean -= 7 * s * e; browShow = early; brow = -0.6 * early
            smile += 0.48 * settle
        case .leafSteady:
            sprout += s * (32 * early - 14 * late); lookY = hold
            (armR, armL) = pair(174 * beat(0.13, 0.84), 32 * early)
            lean -= 6 * s * late; smile += 0.42 * settle; wink = s * late
        case .regainBalance:
            let sway = early - 0.52 * late
            lean += 12 * s * sway; sprout -= 22 * s * sway
            (armR, armL) = pair(70 * late, 112 * early)
            (footR, footL) = pair(6 * late, 8 * early)
            wide = early; grin = -0.33 * early; smile += 0.46 * settle
        default:
            contactGesture(kind, progress: p, side: s)
        }
    }
}
