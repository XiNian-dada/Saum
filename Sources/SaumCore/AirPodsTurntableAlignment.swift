import Foundation

/// Pure kinematics helpers for smoothly rotating any 3D AirPods turntable representation
/// (rendered HEVC-with-Alpha `.mov` loop, live SceneKit `.usdz` pivot, or procedural sway)
/// back to dead-on front-facing (`yaw == 0°`) before cross-dissolving into the left-wing vector glyph.
public enum AirPodsTurntableAlignment: Sendable {
    /// Rendered 360° turntable clips begin at `baseYaw = -0.24 rad`, placing dead-on front (`0 rad`)
    /// at `0.24 / (2π)` (~3.82%) of the loop duration (~0.1528 s on a 4.0 s clip).
    public static let defaultFrontFraction: Double = 0.24 / (2.0 * .pi)

    /// Returns the signed time delta (seconds) from `currentTime` to the front-facing frame
    /// within a looping video of `duration` seconds.
    ///
    /// Uses momentum-preserving hysteresis with reverse safety:
    /// - Already within ±12 ms of front: returns `0`.
    /// - Shortly past front (`cur > tgt` and within 35% of the loop): returns gentle negative delta
    ///   (never crossing `t = 0`, preventing `AVQueuePlayer` reverse boundary stalls).
    /// - Otherwise returns positive forward wrap delta across `AVPlayerLooper`'s native seam.
    public static func signedTimeDelta(
        from currentTime: Double,
        duration: Double,
        frontFraction: Double = defaultFrontFraction
    ) -> Double {
        guard duration.isFinite, currentTime.isFinite, duration > 0.05 else { return 0 }
        let cur = positiveModulo(currentTime, modulus: duration)
        let tgt = min(max(frontFraction, 0), 0.999) * duration
        let forward = positiveModulo(tgt - cur, modulus: duration)
        let backward = duration - forward
        if min(forward, backward) <= 0.012 {
            return 0
        }
        if backward <= 0.35 * duration && cur > tgt && tgt > 0.02 {
            return -backward
        }
        return forward
    }

    /// Returns the signed Y-axis rotation delta (radians) from `currentYaw` to `0 rad`.
    public static func signedYawDelta(from currentYaw: Double) -> Double {
        guard currentYaw.isFinite else { return 0 }
        let twoPi = 2.0 * .pi
        let cur = positiveModulo(currentYaw, modulus: twoPi)
        let forward = positiveModulo(twoPi - cur, modulus: twoPi)
        let backward = cur
        if min(forward, backward) <= 0.015 {
            return 0
        }
        if backward <= 0.35 * twoPi {
            return -backward
        }
        return forward
    }

    /// Normalized progress across Stage 1 (turn back to front) and Stage 2 (lift worn earbud out)
    /// before triggering Stage 3 (shrink & glide into the left wing).
    public struct SequentialHandoffProgress: Sendable, Equatable {
        public let turnProgress: Double
        public let liftProgress: Double
        public let readyForWingShrink: Bool
    }

    /// Calm, unhurried duration (seconds) for lifting worn earbud(s) out of the case once front-aligned.
    public static let earbudLiftDuration: Double = 0.52

    /// Brief breathing beat after the earbud settles out of the case before shrinking toward the left wing.
    public static let postLiftSettleBeat: Double = 0.14

    /// Calm, critically-damped duration (seconds) for Stage 3 shrink-and-glide to the left wing.
    public static let morphFlightDuration: Double = 0.96

    /// Evaluates sequential turn -> lift -> settle progress for hero showcase handoff.
    public static func sequentialPrepareProgress(
        elapsed: Double,
        turnDuration: Double,
        liftDuration: Double = earbudLiftDuration,
        settleBeat: Double = postLiftSettleBeat
    ) -> SequentialHandoffProgress {
        let safeElapsed = elapsed.isFinite ? max(0, elapsed) : 0
        let safeTurn = turnDuration.isFinite ? max(0, turnDuration) : 0
        let safeLift = liftDuration.isFinite ? max(0, liftDuration) : 0
        let safeBeat = settleBeat.isFinite ? max(0, settleBeat) : 0

        let turnProgress: Double = if safeTurn <= 0.001 {
            1.0
        } else {
            min(1.0, max(0.0, safeElapsed / safeTurn))
        }

        let liftStart = safeTurn * 0.88
        let liftProgress: Double = if safeLift <= 0.001 {
            turnProgress >= 1.0 ? 1.0 : 0.0
        } else {
            min(1.0, max(0.0, (safeElapsed - liftStart) / safeLift))
        }

        let readyAt: Double = if safeTurn <= 0.001 && safeLift <= 0.001 {
            0.0
        } else {
            max(safeTurn, liftStart + safeLift) + safeBeat
        }

        return SequentialHandoffProgress(
            turnProgress: turnProgress,
            liftProgress: liftProgress,
            readyForWingShrink: safeElapsed >= readyAt
        )
    }

    /// Calm, unhurried rotation duration (`0.38 s`–`0.76 s`) scaled by normalized loop/angle distance,
    /// completing comfortably ahead of wing arrival so the mid-to-late flight glides cleanly into 2D.
    public static func turnDuration(forNormalizedDistance fraction: Double) -> Double {
        guard fraction.isFinite else { return 0.38 }
        let f = min(max(abs(fraction), 0), 1.0)
        return min(0.76, max(0.38, 0.38 + 0.58 * f))
    }

    /// Smooth ease-out playback rate for driving `AVQueuePlayer.rate` toward the front-facing frame,
    /// returning `0` once arrived (`remainingDistance <= 0.016`) or past timeout guard.
    public static func easedPlaybackRate(
        remainingDistance: Double,
        totalDistance: Double,
        elapsed: Double,
        plannedDuration: Double,
        direction: Double
    ) -> Double {
        guard remainingDistance.isFinite,
              totalDistance.isFinite,
              elapsed.isFinite,
              plannedDuration.isFinite,
              remainingDistance > 0.016,
              totalDistance > 0.012,
              elapsed < plannedDuration + 0.20 else {
            return 0
        }
        let u = min(max(elapsed / max(0.15, plannedDuration), 0), 0.96)
        let remTime = max(0.08, plannedDuration - elapsed)
        let shape = 1.55 * (1.0 - 0.55 * u)
        let speed = min(3.6, max(0.45, (remainingDistance / remTime) * shape))
        return (direction >= 0 ? 1.0 : -1.0) * speed
    }

    /// Continuous mid-flight cross-morph progress (`0` = pure 3D model, `1` = crisp 2D vector glyph).
    /// Remains `0` near center (`flight < 0.24`), never reveals front-facing 2D over a rear-facing 3D
    /// angle (`front < 0.42`) or before articulated earbud lift completes (`pose < 0.50`), blends across
    /// the shrink flight (`24%..84%`), and reaches `1` cleanly at wing arrival.
    public static func morph2DBlend(
        flightProgress: Double,
        frontAlignmentProgress: Double,
        poseProgress: Double = 1.0
    ) -> Double {
        guard flightProgress.isFinite, frontAlignmentProgress.isFinite, poseProgress.isFinite else { return 0 }
        let flightWindow = smoothstep(edge0: 0.24, edge1: 0.84, x: flightProgress)
        let frontWindow = smoothstep(edge0: 0.42, edge1: 0.95, x: frontAlignmentProgress)
        let poseWindow = smoothstep(edge0: 0.50, edge1: 0.96, x: poseProgress)
        return min(1.0, max(0.0, flightWindow * frontWindow * poseWindow))
    }

    /// Perceptually even opacity curves over pure black so the 3D-to-2D mid-flight morph never dims.
    public static func videoAndVectorOpacities(for blend: Double) -> (video: Double, vector: Double) {
        guard blend.isFinite else { return (1.0, 0.0) }
        let b = min(1.0, max(0.0, blend))
        return (video: pow(1.0 - b, 1.15), vector: pow(b, 0.82))
    }

    private static func smoothstep(edge0: Double, edge1: Double, x: Double) -> Double {
        let t = min(1.0, max(0.0, (x - edge0) / max(0.0001, edge1 - edge0)))
        return t * t * (3.0 - 2.0 * t)
    }

    private static func positiveModulo(_ value: Double, modulus: Double) -> Double {
        let r = value.truncatingRemainder(dividingBy: modulus)
        return r < 0 ? r + modulus : r
    }
}
