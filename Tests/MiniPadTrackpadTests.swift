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

    static func scrolling() {
        var m = Machine()
        check(m.begin([left], at: 1), [])
        check(m.begin([right], at: 1.4), [])
        check(m.move(id: 2, to: CGPoint(x: 32, y: 102), at: 1.5), [])
        check(m.move(id: 1, to: CGPoint(x: 215, y: 108), at: 1.5), [.scroll(CGPoint(x: 15, y: 8))])
        check(m.move(id: 1, to: CGPoint(x: 213, y: 103), at: 1.6), [.scroll(CGPoint(x: -2, y: -5))])
        check(m.end([2], at: 1.7), [.scrollEnd])
        check(m.move(id: 1, to: CGPoint(x: 215, y: 131), at: 1.8), [])
        check(m.end([1], at: 1.9), [])
        check(m.begin([left], at: 2), [])
        check(m.begin([right], at: 2.1), [])
        check(m.end([1, 2], at: 2.2), [])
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

    static func dragSelection() {
        var m = Machine()
        check(m.begin([right], at: 1), [])
        check(m.move(id: 1, to: CGPoint(x: 201, y: 100), at: 1.3), [])
        check(m.move(id: 1, to: CGPoint(x: 210, y: 101), at: 1.4),
              [.drag(.began, .zero), .drag(.changed, CGPoint(x: 10, y: 1))])
        check(m.move(id: 1, to: CGPoint(x: 215, y: 99), at: 1.5), [.drag(.changed, CGPoint(x: 5, y: -2))])
        check(m.end([1], at: 1.6), [.drag(.ended, .zero)])

        for teardown in 0..<3 {
            check(m.begin([right], at: 2), [])
            check(m.move(id: 1, to: CGPoint(x: 210, y: 100), at: 2.4),
                  [.drag(.began, .zero), .drag(.changed, CGPoint(x: 10, y: 0))])
            let released: [Action]
            switch teardown {
            case 0: released = m.end([1], at: 2.5, cancelled: true)
            case 1: released = m.cancelAll()
            default: released = m.begin([left], at: 2.5)
            }
            check(released, [.drag(.cancelled, .zero)])
            check(m.end([1, 2], at: 2.6), [])
            check(m.cancelAll(), [])
        }
    }

    static func ambiguousTouches() {
        var m = Machine()
        let extra = Machine.Contact(id: 3, zone: .primary, position: CGPoint(x: 250, y: 80))
        let gap = Machine.Contact(id: 4, zone: nil, position: CGPoint(x: 104, y: 50))
        check(m.begin([gap], at: 1), [])
        check(m.begin([right], at: 1.1), [])
        check(m.end([1, 4], at: 1.2), [])
        check(m.begin([left, right], at: 2), [])
        check(m.move(id: 1, to: CGPoint(x: 250, y: 110), at: 2.1), [])
        check(m.end([1, 2], at: 2.2), [])
        check(m.begin([right], at: 3), [])
        check(m.begin([extra], at: 3.1), [])
        check(m.end([1, 3], at: 3.2), [])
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

    static func main() {
        layout()
        tapsAndMovement()
        scrolling()
        zooming()
        dragSelection()
        ambiguousTouches()
        print("Mini pad panel geometry and gesture tests passed")
    }
}
