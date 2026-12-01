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

    /// Calm, unhurried rotation duration (`0.42 s`–`0.96 s`) scaled by normalized loop/angle distance.
    public static func turnDuration(forNormalizedDistance fraction: Double) -> Double {
        guard fraction.isFinite else { return 0.42 }
        let f = min(max(abs(fraction), 0), 1.0)
        return min(0.96, max(0.42, 0.42 + 0.85 * f))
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
        let speed = min(3.2, max(0.45, (remainingDistance / remTime) * shape))
        return (direction >= 0 ? 1.0 : -1.0) * speed
    }

    private static func positiveModulo(_ value: Double, modulus: Double) -> Double {
        let r = value.truncatingRemainder(dividingBy: modulus)
        return r < 0 ? r + modulus : r
    }
}
