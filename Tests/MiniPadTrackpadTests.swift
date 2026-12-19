import Foundation
import CoreGraphics

@main
struct MiniPadTrackpadTests {
    typealias Machine = MiniPadGestureMachine
    typealias Action = Machine.Action

    static let right = Machine.Contact(id: 1, zone: .primary, position: CGPoint(x: 200, y: 100))
    static let left = Machine.Contact(id: 2, zone: .auxiliary, position: CGPoint(x: 30, y: 100))

    static func check(_ actual: [Action], _ expected: [Action], line: UInt = #line) {
        precondition(actual == expected, "Line \(line): expected \(expected), got \(actual)")
    }

    static func tapsAndMovement() {
        var m = Machine()
        check(m.begin([right], at: 1), [])
        check(m.move(id: 1, to: CGPoint(x: 202, y: 100), at: 1.04), [])
        check(m.end([1], at: 1.09), [.click])
        check(m.begin([right], at: 2), [])
        check(m.end([1], at: 2.5), [])
        check(m.begin([left], at: 3), [])
        check(m.end([2], at: 3.1), [])

        check(m.begin([right], at: 4), [])
        check(m.move(id: 1, to: CGPoint(x: 194, y: 105), at: 4.1), [.move(CGPoint(x: -6, y: 5))])
        // A movement already committed as pointing remains pointing across a pause or the panel edge.
        check(m.move(id: 1, to: CGPoint(x: 30, y: 105), at: 4.9), [.move(CGPoint(x: -164, y: 0))])
        check(m.end([1], at: 5), [])
    }

    static func brakeTapAndResume() {
        var m = Machine()
        check(m.begin([right], at: 1, stoppingMomentum: true), [])
        check(m.end([right.id], at: 1.08), [])
        check(m.begin([right], at: 1.1), [])
        check(m.end([right.id], at: 1.18), [.click])
        check(m.begin([left], at: 2, stoppingMomentum: true), [])
        check(m.move(id: left.id, to: CGPoint(x: 44, y: 100), at: 2.1, canPan: true),
              [.pan(CGPoint(x: 14, y: 0))])
        precondition(m.isPanning)
        check(m.begin([right], at: 2.2), [])
        precondition(!m.isPanning)
        check(m.end([left.id, right.id], at: 2.3), [])
    }

    static func singleFingerPan() {
        var m = Machine()
        check(m.begin([left], at: 1), [])
        check(m.move(id: left.id, to: CGPoint(x: 33, y: 102), at: 1.1, canPan: true), [])
        check(m.move(id: left.id, to: CGPoint(x: 43, y: 107), at: 1.2, canPan: true),
              [.pan(CGPoint(x: 13, y: 7))])
        // Even a one-point reversal should respond after crossing the initial motion threshold.
        check(m.move(id: left.id, to: CGPoint(x: 42, y: 106), at: 1.3, canPan: true),
              [.pan(CGPoint(x: -1, y: -1))])
        check(m.end([left.id], at: 1.4), [])
        check(m.move(id: left.id, to: CGPoint(x: 65, y: 90), at: 1.5, canPan: true), [])
        check(m.begin([left], at: 2), [])
        check(m.move(id: left.id, to: CGPoint(x: 30, y: 80), at: 2.1, canPan: true),
              [.pan(CGPoint(x: 0, y: -20))])
        check(m.cancelAll(), [])
        check(m.end([left.id], at: 2.3), [])
    }

    static func panningAvailabilityChanges() {
        var m = Machine()
        check(m.begin([left], at: 1), [])
        check(m.move(id: left.id, to: CGPoint(x: 80, y: 120), at: 1.1, canPan: false), [])
        // A zoom change during contact must not replay movement made at full-window fit.
        check(m.move(id: left.id, to: CGPoint(x: 80, y: 132), at: 1.2, canPan: true),
              [.pan(CGPoint(x: 0, y: 12))])
        check(m.move(id: left.id, to: CGPoint(x: 110, y: 92), at: 1.3, canPan: false), [])
        check(m.move(id: left.id, to: CGPoint(x: 100, y: 92), at: 1.4, canPan: true),
              [.pan(CGPoint(x: -10, y: 0))])
        check(m.end([left.id], at: 1.5, cancelled: true), [])
    }

    static func zoomHandsOffToPan() {
        for remainsZoomed in [true, false] {
            var m = Machine()
            check(m.begin([right], at: 1), [])
            check(m.begin([left], at: 1.3), [])
            // Moving up from 1× zooms in, moving down from 2× returns to fit.
            let endY: CGFloat = remainsZoomed ? -40 : 240
            let factor: CGFloat = remainsZoomed ? 2 : 0.5
            check(m.move(id: left.id, to: CGPoint(x: 32, y: endY), at: 1.4, canPan: !remainsZoomed),
                  [.zoom(factor)])
            check(m.end([right.id], at: 1.5), [])
            check(m.move(id: left.id, to: CGPoint(x: 35, y: endY + 2), at: 1.6, canPan: remainsZoomed), [])
            check(m.move(id: left.id, to: CGPoint(x: 47, y: endY - 8), at: 1.7, canPan: remainsZoomed),
                  remainsZoomed ? [.pan(CGPoint(x: 15, y: -8))] : [])
            check(m.end([left.id], at: 1.8), [])
        }
    }

    static func panHandsOffToScroll() {
        var m = Machine()
        check(m.begin([left], at: 1), [])
        check(m.move(id: left.id, to: CGPoint(x: 42, y: 106), at: 1.02, canPan: true),
              [.pan(CGPoint(x: 12, y: 6))])
        // The second finger lands during an established pan and starts scroll when it moves.
        check(m.begin([right], at: 1.04), [])
        check(m.move(id: left.id, to: CGPoint(x: 44, y: 108), at: 1.05, canPan: true), [])
        for count in 0..<3 {
            let time = 1.2 + Double(count)
            if count > 0 { check(m.begin([right], at: time), []) }
            check(m.move(id: right.id, to: CGPoint(x: 210, y: 86), at: time + 0.1, canPan: true),
                  [.scroll(CGPoint(x: 10, y: -14))])
            check(m.end([right.id], at: time + 0.2), [.scrollEnd])
            // Lifting right allows the resting left finger to resume panning without lifting.
            let targetX = CGFloat(44 + 10 * (count + 1))
            check(m.move(id: left.id, to: CGPoint(x: targetX, y: 108), at: time + 0.3, canPan: true),
                  [.pan(CGPoint(x: 10, y: 0))])
        }
        check(m.end([left.id], at: 4), [])
        check(m.begin([left], at: 5), [])
        check(m.move(id: left.id, to: CGPoint(x: 16, y: 110), at: 5.1, canPan: true),
              [.pan(CGPoint(x: -14, y: 10))])
        check(m.end([left.id], at: 5.2), [])
    }

    static func scrolling() {
        var m = Machine()
        check(m.begin([left], at: 1), [])
        check(m.begin([right], at: 1.4), [])
        check(m.move(id: 2, to: CGPoint(x: 32, y: 102), at: 1.5), [])
        check(m.move(id: 1, to: CGPoint(x: 215, y: 108), at: 1.5), [.scroll(CGPoint(x: 15, y: 8))])
        check(m.move(id: 1, to: CGPoint(x: 213, y: 103), at: 1.6), [.scroll(CGPoint(x: -2, y: -5))])
        check(m.end([2], at: 1.7), [.scrollEnd])
        // Lifting left allows right to immediately continue moving the pointer without lifting.
        check(m.move(id: 1, to: CGPoint(x: 215, y: 131), at: 1.8), [.move(CGPoint(x: 2, y: 28))])
        check(m.end([1], at: 1.9), [])
        check(m.begin([left], at: 2), [])
        check(m.begin([right], at: 2.1), [])
        check(m.end([1, 2], at: 2.2), [.secondaryClick])
    }

    static func zooming() {
        var m = Machine()
        // The long-held primary finger alone must not press the remote mouse.
        check(m.begin([right], at: 1), [])
        check(m.begin([left], at: 1.7), [])
        check(m.move(id: 2, to: CGPoint(x: 42, y: 100), at: 1.8), [])
        check(m.move(id: 2, to: CGPoint(x: 42, y: -40), at: 1.9), [.zoom(2)])
        check(m.move(id: 1, to: CGPoint(x: 201, y: 98), at: 1.91), [])
        check(m.move(id: 2, to: CGPoint(x: 43, y: 100), at: 2), [.zoom(0.5)])
        check(m.end([2], at: 2.1), [])
        check(m.end([1], at: 2.2), [])
    }

    static func heldLeftRepeatsScroll() {
        for drift: CGFloat in [2, 11] {
            var m = Machine()
            check(m.begin([left], at: 1), [])
            check(m.move(id: left.id, to: CGPoint(x: 30 + drift, y: 100), at: 1.1), [])
            for stroke in 0..<3 {
                let time = 2.0 + Double(stroke)
                let start = CGPoint(x: 210, y: 120 + 10 * stroke)
                let finger = Machine.Contact(id: 10 + stroke, zone: .primary, position: start)
                check(m.begin([finger], at: time), [])
                check(m.move(id: finger.id, to: CGPoint(x: start.x - 8, y: start.y + 18), at: time + 0.1),
                      [.scroll(CGPoint(x: -8, y: 18))])
                check(m.end([finger.id], at: time + 0.2), [.scrollEnd])
            }
            check(m.end([left.id], at: 5), [])
        }
    }

    static func heldRightRepeatsZoom() {
        var m = Machine()
        check(m.begin([right], at: 1), [])
        check(m.move(id: right.id, to: CGPoint(x: 210, y: 100), at: 1.05), [.move(CGPoint(x: 10, y: 0))])
        // A stationary first stroke must also leave the right finger free to point and ready for the next zoom.
        check(m.begin([left], at: 1.1), [])
        check(m.end([left.id], at: 1.15), [])
        check(m.move(id: right.id, to: CGPoint(x: 215, y: 114), at: 1.3), [.move(CGPoint(x: 5, y: 14))])
        for stroke in 0..<3 {
            let time = 2.0 + Double(stroke)
            let finger = Machine.Contact(id: 10 + stroke, zone: .auxiliary, position: left.position)
            check(m.begin([finger], at: time), [])
            let upwards = stroke != 1
            let position = CGPoint(x: left.position.x, y: left.position.y + (upwards ? -140 : 140))
            check(m.move(id: finger.id, to: position, at: time + 0.1), [.zoom(upwards ? 2 : 0.5)])
            check(m.end([finger.id], at: time + 0.2), [])
        }
        check(m.end([right.id], at: 5), [])

        // Even a short two-finger chord with no movement must not click on final release.
        check(m.begin([right], at: 6), [])
        check(m.begin([left], at: 6.03), [])
        check(m.end([left.id], at: 6.06), [])
        check(m.end([right.id], at: 6.09), [])
    }

    static func simultaneousContacts() {
        for batch in [[left, right], [right, left]] {
            var m = Machine()
            check(m.begin(batch, at: 1), [])
            check(m.move(id: left.id, to: CGPoint(x: 31, y: 102), at: 1.01), [])
            check(m.move(id: right.id, to: CGPoint(x: 216, y: 110), at: 1.02), [.scroll(CGPoint(x: 16, y: 10))])
            check(m.move(id: left.id, to: CGPoint(x: 25, y: 111), at: 1.03), [])
            check(m.end([right.id], at: 1.04), [.scrollEnd])
            check(m.begin([right], at: 1.1), [])
            check(m.move(id: right.id, to: CGPoint(x: 200, y: 112), at: 1.12), [.scroll(CGPoint(x: 0, y: 12))])
            check(m.end([left.id, right.id], at: 1.2), [.scrollEnd])

            check(m.begin(batch, at: 2), [])
            check(m.move(id: right.id, to: CGPoint(x: 202, y: 102), at: 2.01), [])
            check(m.move(id: left.id, to: CGPoint(x: 30, y: -40), at: 2.02), [.zoom(2)])
            // Lifting the anchor first ends the chord. Its driver must not turn into a pointer.
            check(m.end([right.id], at: 2.03), [])
            check(m.move(id: left.id, to: CGPoint(x: 30, y: 100), at: 2.04), [])
            check(m.end([left.id], at: 2.05), [])

            check(m.begin(batch, at: 3), [])
            check(m.end([left.id], at: 3.02), [])
            check(m.end([right.id], at: 3.03), [])
        }
    }

    static func bothFingersMoved() {
        for reverseUpdates in [false, true] {
            for movingRight in [false, true] {
                var m = Machine()
                let first = movingRight ? right : left
                let second = movingRight ? left : right
                check(m.begin([first], at: 1), [])
                check(m.begin([second], at: 1.03), [])
                let rightY: CGFloat = movingRight ? 140 : 10
                let leftY: CGFloat = movingRight ? 10 : -140
                let rightMove = Machine.Movement(id: right.id, position: CGPoint(x: 200, y: 100 + rightY), time: 1.1)
                let leftMove = Machine.Movement(id: left.id, position: CGPoint(x: 30, y: 100 + leftY), time: 1.1)
                let updates = reverseUpdates ? [rightMove, leftMove] : [leftMove, rightMove]
                check(m.move(updates, canPan: true), movingRight ? [.scroll(CGPoint(x: 0, y: 140))] : [.zoom(2)])
                check(m.end([right.id, left.id], at: 1.2), movingRight ? [.scrollEnd] : [])
            }
        }
    }

    static func changingAnchor() {
        var m = Machine()
        check(m.begin([left], at: 1), [])
        check(m.begin([right], at: 1.4), [])
        check(m.move(id: right.id, to: CGPoint(x: 200, y: 118), at: 1.5), [.scroll(CGPoint(x: 0, y: 18))])
        check(m.end([left.id], at: 1.6), [.scrollEnd])
        // The previous driver stays down and resumes pointing without lifting, while still anchoring zoom.
        check(m.move(id: right.id, to: CGPoint(x: 202, y: 136), at: 1.8), [.move(CGPoint(x: 2, y: 18))])
        check(m.begin([left], at: 2), [])
        check(m.move(id: left.id, to: CGPoint(x: 30, y: -40), at: 2.1), [.zoom(2)])
        check(m.end([right.id], at: 2.2), [])
        check(m.begin([right], at: 2.4), [])
        check(m.move(id: right.id, to: CGPoint(x: 205, y: 115), at: 2.5), [.scroll(CGPoint(x: 5, y: 15))])
        check(m.end([left.id, right.id], at: 2.7), [.scrollEnd])
    }

    static func interruptedChord() {
        var m = Machine()
        check(m.begin([left], at: 1), [])
        check(m.begin([right], at: 1.1), [])
        check(m.move(id: right.id, to: CGPoint(x: 200, y: 110), at: 1.2), [.scroll(CGPoint(x: 0, y: 10))])
        check(m.end([left.id], at: 1.3, cancelled: true), [.scrollEnd])
        check(m.move(id: right.id, to: CGPoint(x: 240, y: 100), at: 1.4), [])
        check(m.end([right.id], at: 1.5), [])
        check(m.cancelAll(), [])
        check(m.begin([right], at: 2), [])
        check(m.end([right.id], at: 2.1), [.click])
    }

    static func dragSelection() {
        // A 0.45s pause before moving should move the pointer rather than accidentally dragging.
        var m = Machine()
        check(m.begin([right], at: 0.1), [])
        check(m.move(id: 1, to: CGPoint(x: 201, y: 100), at: 0.55), [])
        check(m.move(id: 1, to: CGPoint(x: 210, y: 101), at: 0.58), [.move(CGPoint(x: 10, y: 1))])
        check(m.end([1], at: 0.65), [])

        // A true long hold (>= 0.65s) enters drag cleanly.
        check(m.begin([right], at: 1), [])
        check(m.move(id: 1, to: CGPoint(x: 201, y: 100), at: 1.5), [])
        check(m.move(id: 1, to: CGPoint(x: 210, y: 101), at: 1.7),
              [.drag(.began, .zero), .drag(.changed, CGPoint(x: 10, y: 1))])
        check(m.move(id: 1, to: CGPoint(x: 215, y: 99), at: 1.8), [.drag(.changed, CGPoint(x: 5, y: -2))])
        check(m.end([1], at: 1.9), [.drag(.ended, .zero)])

        // Double-tap still clicks twice (does not swallow the second tap).
        check(m.begin([right], at: 10), [])
        check(m.end([1], at: 10.08), [.click])
        check(m.begin([right], at: 10.20), [])
        check(m.end([1], at: 10.26), [.click])

        // Quick tap followed immediately by slide drags immediately (tap-and-a-half).
        check(m.begin([right], at: 12), [])
        check(m.end([1], at: 12.08), [.click])
        check(m.begin([right], at: 12.22), [])
        check(m.move(id: 1, to: CGPoint(x: 212, y: 100), at: 12.28),
              [.drag(.began, .zero), .drag(.changed, CGPoint(x: 12, y: 0))])
        check(m.end([1], at: 12.40), [.drag(.ended, .zero)])

        // Teardown releases active drags properly.
        for teardown in 0..<3 {
            check(m.begin([right], at: 20), [])
            check(m.move(id: 1, to: CGPoint(x: 210, y: 100), at: 20.7),
                  [.drag(.began, .zero), .drag(.changed, CGPoint(x: 10, y: 0))])
            let released: [Action]
            switch teardown {
            case 0: released = m.end([1], at: 20.8, cancelled: true)
            case 1: released = m.cancelAll()
            default: released = m.begin([left], at: 20.8)
            }
            check(released, [.drag(.cancelled, .zero)])
            if teardown == 2 {
                check(m.move(id: left.id, to: CGPoint(x: 30, y: -40), at: 20.85), [.zoom(2)])
            }
            check(m.end([1, 2], at: 20.9), [])
            check(m.cancelAll(), [])
        }

        // Post-chord surviving finger must never accidentally enter drag even after >= 0.65s.
        check(m.begin([left], at: 30), [])
        check(m.begin([right], at: 30.1), [])
        check(m.move(id: right.id, to: CGPoint(x: 215, y: 110), at: 30.2), [.scroll(CGPoint(x: 15, y: 10))])
        check(m.end([left.id], at: 30.3), [.scrollEnd])
        check(m.move(id: right.id, to: CGPoint(x: 230, y: 115), at: 31.2), [.move(CGPoint(x: 15, y: 5))])
        check(m.end([right.id], at: 31.3), [])
    }

    static func secondaryClickGestures() {
        var m = Machine()
        // 1. Hold left + tap right (single and repeated without lifting left)
        check(m.begin([left], at: 1), [])
        check(m.begin([right], at: 1.2), [])
        check(m.end([right.id], at: 1.3), [.secondaryClick])
        check(m.begin([right], at: 1.5), [])
        check(m.end([right.id], at: 1.6), [.secondaryClick])
        check(m.end([left.id], at: 1.8), [])

        // 2. Simultaneous left + right tap
        check(m.begin([left, right], at: 3), [])
        check(m.end([left.id, right.id], at: 3.12), [.secondaryClick])

        // 3. Two-finger tap on right primary pad emits exactly once
        let right2 = Machine.Contact(id: 99, zone: .primary, position: CGPoint(x: 240, y: 105))
        check(m.begin([right], at: 4), [])
        check(m.begin([right2], at: 4.04), [])
        check(m.end([right.id], at: 4.12), [.secondaryClick])
        check(m.end([right2.id], at: 4.14), [])

        // 4. Two-finger movement > 10 pt on right primary pad suppresses secondary click
        check(m.begin([right], at: 5), [])
        check(m.begin([right2], at: 5.03), [])
        check(m.move(id: right2.id, to: CGPoint(x: 255, y: 105), at: 5.08), [])
        check(m.end([right.id, right2.id], at: 5.14), [])

        // 5. Slow hold >= 0.35s does not emit secondary click
        check(m.begin([left], at: 6), [])
        check(m.begin([right], at: 6.1), [])
        check(m.end([right.id], at: 6.5), [])
        check(m.end([left.id], at: 6.6), [])
    }

    static func ambiguousTouches() {
        var m = Machine()
        let extra = Machine.Contact(id: 3, zone: .primary, position: CGPoint(x: 250, y: 80))
        let gap = Machine.Contact(id: 4, zone: nil, position: CGPoint(x: 104, y: 50))
        check(m.begin([gap], at: 1), [])
        check(m.begin([right], at: 1.1), [])
        check(m.end([1, 4], at: 1.2), [])
        check(m.begin([right], at: 3), [])
        check(m.begin([extra], at: 3.1), [])
        check(m.end([1, 3], at: 3.2), [.secondaryClick])
        check(m.begin([left], at: 4), [])
        check(m.begin([right], at: 4.1), [])
        check(m.move(id: 1, to: CGPoint(x: 200, y: 108), at: 4.2), [.scroll(CGPoint(x: 0, y: 8))])
        check(m.begin([extra], at: 4.3), [.scrollEnd])
        check(m.end([3], at: 4.4), [])
        check(m.end([1, 2], at: 4.5), [])
        check(m.begin([right], at: 5), [])
        check(m.end([1], at: 5.1), [.click])
    }

    static func layout() {
        for width in [320, 633, 744, 920] as [CGFloat] {
            let bounds = CGRect(x: 10, y: 8, width: width, height: 242)
            let layout = MiniPadPanelLayout(bounds: bounds)
            precondition(abs(layout.primary.width / layout.auxiliary.width - (1+sqrt(CGFloat(5)))/2) < 1e-8)
            precondition(abs(layout.primary.minX-layout.auxiliary.maxX-10) < 1e-8)
            precondition(layout.primary.maxX == bounds.maxX)
            precondition(layout.auxiliary.height == bounds.height && layout.primary.height == bounds.height)
            precondition(layout.zone(at: CGPoint(x: layout.auxiliary.maxX+5, y: bounds.midY)) == nil)
            precondition(layout.zone(at: CGPoint(x: layout.primary.midX, y: bounds.midY)) == .primary)
            precondition(layout.zone(at: CGPoint(x: layout.auxiliary.midX, y: bounds.midY)) == .auxiliary)
        }
    }

    static func zoomHandsOffToScrollWhileBothDown() {
        var m = Machine()
        check(m.begin([right], at: 1), [])
        check(m.begin([left], at: 1.2), [])
        check(m.move(id: left.id, to: CGPoint(x: 30, y: -40), at: 1.3), [.zoom(2)])
        // Tiny anchor creep while left keeps zooming must be ignored (drift cancellation).
        for step in 1...10 {
            let moveBoth = [
                Machine.Movement(id: left.id, position: CGPoint(x: 30, y: CGFloat(-40 - step * 4)), time: 1.3 + Double(step) * 0.01),
                Machine.Movement(id: right.id, position: CGPoint(x: 200 + CGFloat(step), y: 100), time: 1.3 + Double(step) * 0.01)
            ]
            let expected = pow(2, CGFloat(4) / 140)
            check(m.move(moveBoth), [.zoom(expected)])
        }
        // Now left rests and right moves > 12 pt -> hands off cleanly to scroll without lifting.
        check(m.move(id: right.id, to: CGPoint(x: 225, y: 112), at: 1.5),
              [.scroll(CGPoint(x: 15, y: 12))])
        check(m.move(id: right.id, to: CGPoint(x: 230, y: 117), at: 1.6),
              [.scroll(CGPoint(x: 5, y: 5))])
        check(m.end([left.id, right.id], at: 1.7), [.scrollEnd])
    }

    static func scrollHandsOffToZoomWhileBothDown() {
        var m = Machine()
        check(m.begin([left], at: 1), [])
        check(m.begin([right], at: 1.2), [])
        check(m.move(id: right.id, to: CGPoint(x: 212, y: 110), at: 1.3), [.scroll(CGPoint(x: 12, y: 10))])
        // Right rests, left moves vertically > 12 pt -> ends scroll and hands off to zoom without lifting.
        check(m.move(id: left.id, to: CGPoint(x: 30, y: -40), at: 1.4), [.scrollEnd, .zoom(2)])
        check(m.move(id: left.id, to: CGPoint(x: 30, y: 100), at: 1.5), [.zoom(0.5)])
        check(m.end([left.id, right.id], at: 1.6), [])
    }

    static func zoomLiftLeftContinuesPointerWithoutDragOrClick() {
        var m = Machine()
        check(m.begin([right], at: 1), [])
        check(m.begin([left], at: 1.5), [])
        check(m.move(id: left.id, to: CGPoint(x: 30, y: -40), at: 1.6), [.zoom(2)])
        check(m.end([left.id], at: 1.7), [])
        // Immediate slide on right moves pointer (no click on lift, no accidental drag even though right downAt was 1.0).
        check(m.move(id: right.id, to: CGPoint(x: 210, y: 105), at: 1.8), [.move(CGPoint(x: 10, y: 5))])
        check(m.end([right.id], at: 1.9), [])
    }

    static func scrollLiftRightContinuesPanWithoutLift() {
        var m = Machine()
        check(m.begin([left], at: 1), [])
        check(m.begin([right], at: 1.2), [])
        check(m.move(id: right.id, to: CGPoint(x: 215, y: 110), at: 1.3), [.scroll(CGPoint(x: 15, y: 10))])
        check(m.end([right.id], at: 1.4), [.scrollEnd])
        // Left stays down and immediately pans without lifting when canPan is true.
        check(m.move(id: left.id, to: CGPoint(x: 42, y: 106), at: 1.5, canPan: true), [.pan(CGPoint(x: 12, y: 6))])
        check(m.end([left.id], at: 1.6), [])
    }

    static func scrollLiftLeftContinuesPointerWithoutDragOrClick() {
        var m = Machine()
        check(m.begin([right], at: 1), [])
        check(m.begin([left], at: 1.5), [])
        check(m.move(id: right.id, to: CGPoint(x: 215, y: 110), at: 1.6), [.scroll(CGPoint(x: 15, y: 10))])
        check(m.end([left.id], at: 1.7), [.scrollEnd])
        // Right stays down and immediately moves pointer without click or drag.
        check(m.move(id: right.id, to: CGPoint(x: 225, y: 115), at: 1.8), [.move(CGPoint(x: 10, y: 5))])
        check(m.end([right.id], at: 1.9), [])
    }

    static func twoFingerDelayedSecondTouchStillChoosesEitherDriver() {
        var m = Machine()
        check(m.begin([left], at: 1), [])
        check(m.begin([right], at: 1.6), [])
        // Earlier left finger can still win choosingDriver long after simultaneousInterval.
        check(m.move(id: left.id, to: CGPoint(x: 30, y: -40), at: 1.7), [.zoom(2)])
        check(m.end([left.id, right.id], at: 1.8), [])

        check(m.begin([right], at: 2), [])
        check(m.begin([left], at: 2.6), [])
        check(m.move(id: right.id, to: CGPoint(x: 214, y: 106), at: 2.7), [.scroll(CGPoint(x: 14, y: 6))])
        check(m.end([left.id, right.id], at: 2.8), [.scrollEnd])
    }

    static func main() {
        layout()
        tapsAndMovement()
        singleFingerPan()
        brakeTapAndResume()
        panningAvailabilityChanges()
        panHandsOffToScroll()
        zoomHandsOffToPan()
        scrolling()
        zooming()
        heldLeftRepeatsScroll()
        heldRightRepeatsZoom()
        simultaneousContacts()
        bothFingersMoved()
        changingAnchor()
        interruptedChord()
        dragSelection()
        secondaryClickGestures()
        ambiguousTouches()
        zoomHandsOffToScrollWhileBothDown()
        scrollHandsOffToZoomWhileBothDown()
        zoomLiftLeftContinuesPointerWithoutDragOrClick()
        scrollLiftRightContinuesPanWithoutLift()
        scrollLiftLeftContinuesPointerWithoutDragOrClick()
        twoFingerDelayedSecondTouchStillChoosesEitherDriver()
        print("Mini pad panel geometry and gesture tests passed")
    }
}
