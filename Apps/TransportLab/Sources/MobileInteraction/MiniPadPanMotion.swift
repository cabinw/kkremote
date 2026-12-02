import Foundation
import CoreGraphics

/// Drives the local viewport in screen points. Finger samples and animation
/// frames must use monotonic timestamps in seconds on the same clock.
struct MiniPadPanMotion {
    private struct Coast {
        var velocity: CGPoint
        var lastFrame: TimeInterval
        let deadline: TimeInterval
    }

    private var lastTouch: TimeInterval?
    private var fingerVelocity: CGPoint?
    private var coast: Coast?

    var isCoasting: Bool { coast != nil }

    mutating func begin(at time: TimeInterval) {
        cancel()
        if time.isFinite { lastTouch = time }
    }

    mutating func cancel() {
        coast = nil
        fingerVelocity = nil
        lastTouch = nil
    }

    /// The same factor is applied to both axes, preserving the direction of
    /// diagonal strokes. Precision movements remain one screen point per point.
    mutating func drag(by delta: CGPoint, at time: TimeInterval) -> CGPoint {
        guard let previous = lastTouch, time.isFinite, time >= previous,
              delta.x.isFinite, delta.y.isFinite, delta != .zero else { return .zero }
        let elapsed = time - previous
        lastTouch = time
        // A duplicate timestamp can deliver a real final displacement, but
        // supplies no new speed information.
        if elapsed > 0 {
            // A very short or coalesced sample must not seed an enormous speed
            // that lingers after the user starts moving slowly.
            let dt = max(elapsed, 1.0 / 240, hypot(delta.x, delta.y) / 2400)
            let sample = CGPoint(x: delta.x / dt, y: delta.y / dt)
            if let old = fingerVelocity, elapsed <= 0.09 {
                let weight = 1 - exp(-elapsed / 0.028)
                fingerVelocity = CGPoint(x: filtered(old.x, sample.x, weight),
                                         y: filtered(old.y, sample.y, weight))
            } else {
                fingerVelocity = sample
            }
        }
        let gain = Self.gain(for: fingerVelocity ?? .zero)
        return CGPoint(x: delta.x * gain, y: delta.y * gain)
    }

    private func filtered(_ old: CGFloat, _ sample: CGFloat, _ weight: CGFloat) -> CGFloat {
        // Reverse immediately instead of launching in the direction of a prior stroke.
        if old * sample < 0 { return sample }
        return old + weight * (sample - old)
    }

    private static func gain(for velocity: CGPoint) -> CGFloat {
        let speed = hypot(velocity.x, velocity.y)
        let t = min(1, max(0, (speed - 100) / 900))
        return 1 + 1.6 * t * t * (3 - 2 * t)
    }

    @discardableResult
    mutating func release(at time: TimeInterval) -> Bool {
        guard let lastTouch else { return false }
        let velocity = fingerVelocity ?? .zero
        cancel()
        let age = time - lastTouch
        guard age.isFinite, age >= 0, age < 0.09 else { return false }

        // Allow one ordinary sampling interval. A finger held still before
        // lifting progressively sheds its momentum.
        let freshness = min(1, (0.09 - age) / (0.09 - 0.025))
        let speed = hypot(velocity.x, velocity.y)
        let outputSpeed = min(2200, speed * Self.gain(for: velocity)) * freshness
        guard outputSpeed >= 180 else { return false }
        let factor = outputSpeed / speed
        coast = Coast(velocity: CGPoint(x: velocity.x * factor, y: velocity.y * factor),
                      lastFrame: time, deadline: time + 0.9)
        return true
    }

    /// Integrate an exponential velocity decay over the frame interval. The
    /// distance and stopping point do not depend on the display's refresh rate.
    mutating func advance(to time: TimeInterval) -> CGPoint {
        guard var motion = coast, time.isFinite, time > motion.lastFrame else { return .zero }
        let decay: CGFloat = 5.5
        let speed = hypot(motion.velocity.x, motion.velocity.y)
        let remaining = max(0, min(motion.deadline - motion.lastFrame, log(speed / Self.stopSpeed) / decay))
        let elapsed = min(time - motion.lastFrame, remaining)
        let attenuation = exp(-decay * elapsed)
        let travel = -expm1(-decay * elapsed) / decay
        let delta = CGPoint(x: motion.velocity.x * travel, y: motion.velocity.y * travel)
        if elapsed >= remaining {
            coast = nil
        } else {
            motion.velocity.x *= attenuation
            motion.velocity.y *= attenuation
            motion.lastFrame = time
            coast = motion
        }
        return delta
    }

    private static let stopSpeed: CGFloat = 14

    /// When the viewport hits an edge, discard only its outward momentum.
    mutating func stop(horizontal: Bool, vertical: Bool) {
        guard var motion = coast else { return }
        if horizontal { motion.velocity.x = 0 }
        if vertical { motion.velocity.y = 0 }
        coast = hypot(motion.velocity.x, motion.velocity.y) > Self.stopSpeed ? motion : nil
    }
}
