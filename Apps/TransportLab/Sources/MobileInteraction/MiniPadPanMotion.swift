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

/// Classic 1D 1-Euro adaptive low-pass filter for smoothing touch deltas without
/// sluggish lag during fast motions.
struct MiniPadOneEuroFilter {
    let minCutoff: CGFloat
    let beta: CGFloat
    let dCutoff: CGFloat

    private var xPrev: CGFloat?
    private var dxPrev: CGFloat = 0
    private var tPrev: TimeInterval?

    init(minCutoff: CGFloat, beta: CGFloat, dCutoff: CGFloat = 1.0) {
        self.minCutoff = minCutoff
        self.beta = beta
        self.dCutoff = dCutoff
    }

    mutating func reset() {
        xPrev = nil
        dxPrev = 0
        tPrev = nil
    }

    mutating func filter(_ value: CGFloat, at time: TimeInterval) -> CGFloat {
        guard value.isFinite, time.isFinite else { return xPrev ?? 0 }
        guard let prevX = xPrev, let prevTime = tPrev else {
            xPrev = value
            dxPrev = 0
            tPrev = time
            return value
        }
        let dt = CGFloat(min(0.25, max(1.0 / 240.0, time - prevTime)))
        let dx = (value - prevX) / dt
        let alphaD = Self.alpha(cutoff: dCutoff, dt: dt)
        let dxHat = alphaD * dx + (1 - alphaD) * dxPrev
        let cutoff = minCutoff + beta * abs(dxHat)
        let alphaX = Self.alpha(cutoff: cutoff, dt: dt)
        let xHat = alphaX * value + (1 - alphaX) * prevX
        xPrev = xHat
        dxPrev = dxHat
        tPrev = time
        return xHat
    }

    private static func alpha(cutoff: CGFloat, dt: CGFloat) -> CGFloat {
        guard cutoff > 0, dt > 0 else { return 1 }
        let tau = 1.0 / (2.0 * CGFloat.pi * cutoff)
        return 1.0 / (1.0 + tau / dt)
    }
}

/// Smooths left-pad panning deltas with 1-Euro filtering and micro-tremor
/// suppression at very low velocity while preserving steady drag travel.
struct MiniPadPanSmoother {
    private var filterX = MiniPadOneEuroFilter(minCutoff: 3.5, beta: 0.025)
    private var filterY = MiniPadOneEuroFilter(minCutoff: 3.5, beta: 0.025)
    private var raw = CGPoint.zero
    private var lastFiltered = CGPoint.zero
    private var emitted = CGPoint.zero
    private var lastTime: TimeInterval?

    mutating func reset() {
        filterX.reset()
        filterY.reset()
        raw = .zero
        lastFiltered = .zero
        emitted = .zero
        lastTime = nil
    }

    mutating func filter(delta: CGPoint, at time: TimeInterval) -> CGPoint {
        guard delta.x.isFinite, delta.y.isFinite, time.isFinite else { return .zero }
        let dt: CGFloat
        if let prev = lastTime {
            dt = CGFloat(min(0.25, max(1.0 / 240.0, time - prev)))
        } else {
            let seedTime = time - 1.0 / 120.0
            _ = filterX.filter(0, at: seedTime)
            _ = filterY.filter(0, at: seedTime)
            dt = 1.0 / 120.0
        }
        lastTime = time

        raw.x += delta.x
        raw.y += delta.y
        let fx = filterX.filter(raw.x, at: time)
        let fy = filterY.filter(raw.y, at: time)
        let filteredStep = hypot(fx - lastFiltered.x, fy - lastFiltered.y)
        lastFiltered = CGPoint(x: fx, y: fy)

        let out = CGPoint(x: fx - emitted.x, y: fy - emitted.y)
        let dist = hypot(out.x, out.y)
        let filteredSpeed = filteredStep / dt
        if dist < 0.15 || (filteredSpeed < 35 && dist < 0.35) {
            return .zero
        }
        emitted = CGPoint(x: fx, y: fy)
        return out
    }
}

/// Smooths two-finger vertical zoom factors in log2 space with reversal
/// hysteresis and an output deadband so resting a finger stays rock solid.
struct MiniPadZoomSmoother {
    private var filter = MiniPadOneEuroFilter(minCutoff: 1.8, beta: 0.012)
    private var rawLog2: CGFloat = 0
    private var gatedLog2: CGFloat = 0
    private var direction: CGFloat = 0
    private var emittedLog2: CGFloat = 0
    private var hasStarted = false

    private let reversalDeadband: CGFloat = 1.2 / 140.0
    private let outputDeadband: CGFloat = 0.0008

    mutating func reset() {
        filter.reset()
        rawLog2 = 0
        gatedLog2 = 0
        direction = 0
        emittedLog2 = 0
        hasStarted = false
    }

    mutating func filter(factor: CGFloat, at time: TimeInterval) -> CGFloat? {
        guard factor.isFinite, factor > 0, time.isFinite else { return nil }
        let deltaLog2 = log2(factor)
        guard deltaLog2.isFinite else { return nil }

        if !hasStarted {
            hasStarted = true
            _ = filter.filter(0, at: time - 1.0 / 120.0)
        }

        rawLog2 += deltaLog2
        if direction == 0 {
            if rawLog2 != 0 {
                direction = rawLog2 > 0 ? 1 : -1
                gatedLog2 = rawLog2
            }
        } else if direction > 0 {
            if rawLog2 >= gatedLog2 {
                gatedLog2 = rawLog2
            } else if gatedLog2 - rawLog2 > reversalDeadband {
                direction = -1
                gatedLog2 = rawLog2 + reversalDeadband
            }
        } else {
            if rawLog2 <= gatedLog2 {
                gatedLog2 = rawLog2
            } else if rawLog2 - gatedLog2 > reversalDeadband {
                direction = 1
                gatedLog2 = rawLog2 - reversalDeadband
            }
        }

        let filteredLog2 = filter.filter(gatedLog2, at: time)
        let outDeltaLog2 = filteredLog2 - emittedLog2
        guard abs(outDeltaLog2) >= outputDeadband else { return nil }
        emittedLog2 = filteredLog2
        return pow(2, outDeltaLog2)
    }
}
