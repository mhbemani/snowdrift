import Foundation
import simd

private func smoothStep(_ t: Float) -> Float {
    let k = min(1, max(0, t))
    return k * k * (3 - 2 * k)
}

extension Visit {
    /// Separate from the snowman's permanent look. A tumbling head keeps the last expression.
    struct Face: Equatable {
        var gaze = SIMD2<Float>.zero    // change from the original turn (global x), pitch (y down)
        var open: Float = 1
    }
}

extension Visit.SnowLook {
    /// The ball rides the twig up, then leaves from `hand`. Finish the follow-through before
    /// handing the same snowman to the standing animation, whatever its resting arm angle.
    func throwPose(at t: Float, reduceMotion: Bool) -> Visit.Pose {
        let beats = Visit.throwBeats
        let release = Float(beats.release)
        if t < release {
            let lift = reduceMotion ? 1 : smoothStep((t - Float(beats.popIn)) / 0.3)
            return .throwing(angle: Self.windUp + (front.angle - Self.windUp) * (1 - lift), holding: true)
        }
        let recovery = smoothStep((t - Float(beats.impact)) / 0.3)
        guard !reduceMotion, recovery < 1 else { return .rest }
        let swing = smoothStep((t - release) / 0.15)
        let angle = Self.windUp + (0.42 - Self.windUp) * swing
        return .throwing(angle: angle + (front.angle - angle) * recovery, holding: false)
    }
}

extension Visit.Snowman {
    /// The plow already sampled the pointer in global points. Only a standing snowman reacts.
    mutating func react(now: Double, dt: Float, pointer: SIMD2<Float>?, moving: Bool, reduceMotion: Bool) {
        guard !reduceMotion else {
            face = Visit.Face()
            gazeVelocity = .zero
            nearby = false
            waveAt = -10
            return
        }

        // A quick close, a short hold and a slower reopen. Schedule by age, not frames, and
        // skip missed blinks after sleep instead of replaying them.
        let age = now - born, blink = Float(age - blinkAge)
        if blink >= 0.2 { blinkAge = age + Double.random(in: 3...7) }
        let closed = max(0, min(1, blink / 0.06, (0.2 - blink) / 0.1))
        face.open = 1 - 0.82 * closed

        var goal = SIMD2<Float>.zero
        var greet = false
        if let pointer {
            let d = pointer - (p - SIMD2(0, look.headUp))
            let distance = simd_length(d)
            // A soft edge to the field of view, and a dead centre so crossing the nose doesn't
            // whip the face around. Keep the original head angle when nobody is nearby.
            if distance < 240 {
                let attention = min(1, (240 - distance) / 100)
                let direction = d / max(48, distance)
                goal = (direction - SIMD2(look.turn, 0)) * attention
            }
            // Wider exit radius and a cooldown prevent repeated waves at the boundary.
            if distance > 135 { nearby = false }
            if !nearby, distance < 100 {
                nearby = true
                greet = moving && age >= 0.5 && now - waveAt >= 3
            }
        } else { nearby = false }
        if greet || now >= nextWave {
            waveAt = now
            nextWave = now + Double.random(in: 6...9)
        }

        // Unit-mass spring (stiffness 100, damping 10). Settle exactly so identical sprite
        // lists can bypass Core Animation while the pointer is still or out of range.
        guard goal != face.gaze || gazeVelocity != .zero else { return }
        gazeVelocity += ((goal - face.gaze) * 100 - gazeVelocity * 10) * dt
        face.gaze += gazeVelocity * dt
        if simd_length_squared(goal - face.gaze) < 0.000025 && simd_length_squared(gazeVelocity) < 0.0025 {
            face.gaze = goal
            gazeVelocity = .zero
        }
    }

    /// Raise the same twig from its own resting angle, wave twice and lower it gently.
    func pose(at now: Double) -> Visit.Pose {
        let t = Float(now - waveAt)
        guard case .standing = state, t >= 0, t < 1.2 else { return .rest }
        let lift = min(1, t / 0.2, (1.2 - t) / 0.2)
        let wave = sin(5 * Float.pi * (t - 0.2))
        return .wave(smoothStep(lift) * (1 + 0.2 * wave))
    }
}
