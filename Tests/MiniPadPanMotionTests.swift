import Foundation
import CoreGraphics

@main
struct MiniPadPanMotionTests {
    static func close(_ a: CGFloat, _ b: CGFloat, tolerance: CGFloat = 1e-6) -> Bool {
        abs(a - b) <= tolerance
    }

    /// Same physical stroke, sampled at the requested touch rate.
    static func stroke(_ motion: inout MiniPadPanMotion, velocity: CGPoint,
                       seconds: TimeInterval, hz: Int) -> CGPoint {
        motion.begin(at: 0)
        let count = Int((seconds * Double(hz)).rounded())
        let dt = seconds / Double(count)
        var distance = CGPoint.zero
        for i in 1...count {
            let d = motion.drag(by: CGPoint(x: velocity.x * dt, y: velocity.y * dt),
                                at: Double(i) * dt)
            distance.x += d.x
            distance.y += d.y
        }
        return distance
    }

    static func drain(_ motion: inout MiniPadPanMotion, from start: TimeInterval, hz: Int) -> CGPoint {
        var total = CGPoint.zero
        for frame in 1...hz {
            let d = motion.advance(to: start + Double(frame) / Double(hz))
            total.x += d.x
            total.y += d.y
        }
        precondition(!motion.isCoasting, "Glide must settle within one second")
        return total
    }

    static func precisionAndRange() {
        var motion = MiniPadPanMotion()
        let precise = stroke(&motion, velocity: CGPoint(x: 60, y: -80), seconds: 0.2, hz: 120)
        precondition(close(precise.x, 12) && close(precise.y, -16))
        precondition(!motion.release(at: 0.2), "Slow placement must stop on lift")

        let medium = stroke(&motion, velocity: CGPoint(x: 450, y: 0), seconds: 0.2, hz: 120)
        precondition((1.4...1.8).contains(medium.x / 90) && medium.y == 0)
        let fast = stroke(&motion, velocity: CGPoint(x: -900, y: 1200), seconds: 0.2, hz: 120)
        precondition(close(fast.x, -180 * 2.6) && close(fast.y, 240 * 2.6))

        precondition(motion.release(at: 0.2))
        let glide = drain(&motion, from: 0.2, hz: 120)
        precondition(glide.x < 0 && close(glide.y / glide.x, -4.0 / 3.0))
        precondition((390...400).contains(hypot(glide.x, glide.y)), "Fast flick has bounded travel")
    }

    static func timing() {
        var baseline: CGPoint?
        for hz in [30, 60, 90, 120] {
            var m = MiniPadPanMotion()
            let distance = stroke(&m, velocity: CGPoint(x: -480, y: 640), seconds: 0.3, hz: hz)
            precondition(m.release(at: 0.3))
            let glide = drain(&m, from: 0.3, hz: hz)
            let total = CGPoint(x: distance.x + glide.x, y: distance.y + glide.y)
            if let baseline {
                precondition(close(total.x, baseline.x) && close(total.y, baseline.y),
                             "Input and display rate must not determine the final position")
            }
            baseline = total
        }
        var m = MiniPadPanMotion()
        _ = stroke(&m, velocity: CGPoint(x: 900, y: 0), seconds: 0.2, hz: 120)
        precondition(!m.release(at: 0.31), "Holding before lift cancels momentum")

        _ = stroke(&m, velocity: CGPoint(x: 900, y: 0), seconds: 0.2, hz: 120)
        for i in 1...12 {
            _ = m.drag(by: CGPoint(x: 0.2, y: 0), at: 0.2 + Double(i) / 120)
        }
        precondition(!m.release(at: 0.3), "Deliberately slowing down stops the picture")

        _ = stroke(&m, velocity: CGPoint(x: 900, y: 0), seconds: 0.2, hz: 120)
        _ = m.drag(by: CGPoint(x: -6, y: 0), at: 0.21)
        precondition(m.release(at: 0.21))
        precondition(m.advance(to: 0.22).x < 0, "A reversal must not coast in the old direction")
    }

    static func interruptionAndEdges() {
        var m = MiniPadPanMotion()
        _ = stroke(&m, velocity: CGPoint(x: -500, y: 550), seconds: 0.15, hz: 60)
        precondition(m.release(at: 0.15))
        precondition(m.advance(to: 0.14) == .zero && m.advance(to: .nan) == .zero)
        precondition(m.advance(to: 0.165).x < 0)
        m.stop(horizontal: true, vertical: false)
        let slide = m.advance(to: 0.18)
        precondition(slide.x == 0 && slide.y > 0)
        m.stop(horizontal: false, vertical: true)
        precondition(!m.isCoasting && m.advance(to: 0.2) == .zero)

        _ = stroke(&m, velocity: CGPoint(x: 600, y: 0), seconds: 0.15, hz: 60)
        precondition(m.release(at: 0.15))
        m.begin(at: 0.16)
        precondition(!m.isCoasting && m.advance(to: 0.2) == .zero)
        precondition(m.drag(by: CGPoint(x: 0, y: 1), at: 0.2) == CGPoint(x: 0, y: 1))
        m.cancel()
        precondition(!m.release(at: 0.21))
        precondition(m.drag(by: CGPoint(x: 100, y: 0), at: 0.24) == .zero)
    }

    static func oneEuroFilterAndSmoothers() {
        var oneEuro = MiniPadOneEuroFilter(minCutoff: 3.5, beta: 0.025)
        precondition(close(oneEuro.filter(10, at: 1.0), 10))
        precondition(close(oneEuro.filter(.nan, at: 1.1), 10))
        precondition(close(oneEuro.filter(.infinity, at: 1.2), 10))
        oneEuro.reset()
        precondition(close(oneEuro.filter(4, at: 2.0), 4))

        // +-1 pt high-frequency capacitive thumb tremor is strongly damped.
        var panSmoother = MiniPadPanSmoother()
        var tremorExcursion: CGFloat = 0
        var tremorPos = CGPoint.zero
        let tremorPattern: [CGPoint] = [
            CGPoint(x: 1, y: -1), CGPoint(x: -1, y: 1),
            CGPoint(x: -1, y: 1), CGPoint(x: 1, y: -1)
        ]
        for i in 0..<40 {
            let delta = tremorPattern[i % tremorPattern.count]
            let d = panSmoother.filter(delta: delta, at: Double(i + 1) / 120.0)
            tremorPos.x += d.x
            tremorPos.y += d.y
            tremorExcursion = max(tremorExcursion, hypot(tremorPos.x, tremorPos.y))
        }
        precondition(tremorExcursion < 0.2, "Thumb +-1 pt tremor must be damped, got \(tremorExcursion)")

        // Steady directional drag & fast flick preserve travel with near-zero lag.
        panSmoother.reset()
        var total = CGPoint.zero
        for i in 1...60 {
            let d = panSmoother.filter(delta: CGPoint(x: 8, y: -4), at: Double(i) / 120.0)
            total.x += d.x
            total.y += d.y
        }
        precondition(total.x > 460 && total.x <= 480.1, "Steady drag X travel preserved, got \(total.x)")
        precondition(total.y < -230 && total.y >= -240.1, "Steady drag Y travel preserved, got \(total.y)")

        // Zoom smoother: tracks steady zoom-in, never wobbles when holding still with +-1 pt tremor,
        // and reverses cleanly past hysteresis.
        var zoomSmoother = MiniPadZoomSmoother()
        precondition(zoomSmoother.filter(factor: 0, at: 0.1) == nil)
        precondition(zoomSmoother.filter(factor: .nan, at: 0.2) == nil)

        var scale: CGFloat = 1.0
        for i in 1...60 {
            let factor = pow(2, (140.0 / 60.0) / 140.0)
            if let smoothed = zoomSmoother.filter(factor: factor, at: Double(i) / 120.0) {
                precondition(smoothed >= 1.0, "Steady zoom-in must remain monotonic")
                scale *= smoothed
            }
        }
        precondition(scale > 1.75 && scale < 2.05, "Zoom-in progresses smoothly, got \(scale)")

        // Settle then apply +-1.0 pt tremor: must never wobble +/- back and forth.
        var t = 61.0 / 120.0
        for _ in 1...30 {
            if let smoothed = zoomSmoother.filter(factor: 1.0, at: t) {
                precondition(smoothed >= 1.0, "Settling zoom-in must remain monotonic")
                scale *= smoothed
            }
            t += 1.0 / 120.0
        }
        precondition(scale > 1.95 && scale < 2.02, "Zoom-in converges to ~2x, got \(scale)")
        for i in 1...30 {
            let jitterPt: CGFloat = i.isMultiple(of: 2) ? 1.0 : -1.0
            let jitterFactor = pow(2, jitterPt / 140.0)
            if let out = zoomSmoother.filter(factor: jitterFactor, at: t) {
                precondition(out >= 1.0, "Holding still with +-1 pt jitter must not reverse zoom: \(out)")
            }
            t += 1.0 / 120.0
        }

        // Intentional reversal past hysteresis zooms back down.
        let beforeReverse = scale
        for _ in 1...20 {
            let downFactor = pow(2, -2.0 / 140.0)
            if let out = zoomSmoother.filter(factor: downFactor, at: t) {
                scale *= out
            }
            t += 1.0 / 120.0
        }
        precondition(scale < beforeReverse * 0.9, "Intentional zoom reversal must zoom back out")
    }

    static func main() {
        precisionAndRange()
        timing()
        interruptionAndEdges()
        oneEuroFilterAndSmoothers()
        print("Mini Pad pan gain, release velocity, frame timing and interruption tests passed")
    }
}
