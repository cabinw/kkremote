import Foundation
import CoreGraphics

enum MiniPadDragPhase: Equatable {
    case began, changed, ended, cancelled
}

enum MiniPadZone {
    case auxiliary, primary
}

struct MiniPadPanelLayout {
    let auxiliary: CGRect
    let primary: CGRect

    init(bounds: CGRect) {
        let gap = min(10, bounds.width)
        let usable = bounds.width - gap
        let ratio = (1 + sqrt(CGFloat(5))) / 2
        let leftWidth = usable / (1 + ratio)
        auxiliary = CGRect(x: bounds.minX, y: bounds.minY, width: leftWidth, height: bounds.height)
        primary = CGRect(x: auxiliary.maxX + gap, y: bounds.minY, width: usable - leftWidth, height: bounds.height)
    }

    func zone(at point: CGPoint) -> MiniPadZone? {
        if auxiliary.contains(point) { return .auxiliary }
        if primary.contains(point) { return .primary }
        return nil
    }
}

/// A touch keeps its starting panel. A resting finger can anchor any number of strokes.
struct MiniPadGestureMachine {
    struct Contact {
        let id: Int
        let zone: MiniPadZone?
        let position: CGPoint
    }

    enum Action: Equatable {
        case move(CGPoint), pan(CGPoint), click, scroll(CGPoint), scrollEnd, zoom(CGFloat)
        case drag(MiniPadDragPhase, CGPoint)
    }

    struct Movement {
        let id: Int
        let position: CGPoint
        let time: TimeInterval
    }

    private enum Mode { case pending, held, choosingDriver, pointer, panning, dragging, scrolling, zooming, suppressed }
    private var mode = Mode.pending
    private var active: Set<Int> = []
    private var anchor: Contact?
    private var driver: Contact?
    private var last = CGPoint.zero
    private var downAt: TimeInterval = 0
    private let slop: CGFloat = 5
    private let hold: TimeInterval = 0.30
    private let simultaneousInterval: TimeInterval = 0.05

    mutating func begin(_ contacts: [Contact], at time: TimeInterval) -> [Action] {
        guard !contacts.isEmpty else { return [] }
        active.formUnion(contacts.map(\.id))
        guard mode != .suppressed, active.count <= 2,
              contacts.allSatisfy({ $0.zone != nil }) else { return suppress() }

        if anchor == nil {
            anchor = contacts[0]
            last = contacts[0].position
            downAt = time
            guard contacts.count > 1 else { return [] }
        }
        guard let resting = anchor, let next = contacts.last, driver == nil,
              resting.zone != next.zone else { return suppress() }

        // A second contact can take over from single-finger pointing or dragging.
        // Release the remote mouse before accepting any zoom input.
        let releases = finish(cancelled: true)
        let nearSimultaneous = mode == .pending && time - downAt <= simultaneousInterval
        if nearSimultaneous {
            anchor = Contact(id: resting.id, zone: resting.zone, position: last)
        }
        driver = next
        mode = nearSimultaneous ? .choosingDriver : .pending
        last = next.position
        return releases
    }

    mutating func move(id: Int, to position: CGPoint, at time: TimeInterval, canPan: Bool = false) -> [Action] {
        move([Movement(id: id, position: position, time: time)], canPan: canPan)
    }

    mutating func move(_ movements: [Movement], canPan: Bool = false) -> [Action] {
        guard mode != .suppressed, mode != .held, let first = anchor else { return [] }
        if mode == .choosingDriver, let second = driver {
            // UIKit delivers moved touches as a Set. Compare the whole event before
            // choosing roles so stationary-finger jitter or Set order cannot win.
            func intent(_ contact: Contact) -> CGFloat {
                guard let update = movements.first(where: { $0.id == contact.id }) else { return 0 }
                let dx = update.position.x - contact.position.x
                let dy = update.position.y - contact.position.y
                return contact.zone == .primary ? hypot(dx, dy) : abs(dy)
            }
            let a = intent(first), b = intent(second)
            guard max(a, b) > slop else { return [] }
            if a > b || (a == b && first.zone == .primary) {
                anchor = second
                driver = first
            }
            mode = .pending
        }
        guard let contact = driver ?? anchor,
              let update = movements.first(where: { $0.id == contact.id }) else { return [] }
        let previous = last
        last = update.position
        if driver == nil, contact.zone == .auxiliary, !canPan {
            // While fitted, keep a fresh origin for a later move without losing the anchor.
            anchor = Contact(id: contact.id, zone: contact.zone, position: last)
            mode = .pending
            return []
        }
        let origin = mode == .pending ? contact.position : previous
        let delta = CGPoint(x: last.x - origin.x, y: last.y - origin.y)
        guard delta != .zero else { return [] }
        if mode == .pending {
            if driver != nil && contact.zone == .auxiliary {
                guard abs(delta.y) > slop else { return [] }
                mode = .zooming
            } else {
                guard hypot(delta.x, delta.y) > slop else { return [] }
                if contact.zone == .auxiliary {
                    mode = .panning
                } else if driver != nil {
                    mode = .scrolling
                } else if update.time - downAt >= hold {
                    mode = .dragging
                    return [.drag(.began, .zero), .drag(.changed, delta)]
                } else {
                    mode = .pointer
                }
            }
        }
        switch mode {
        case .pointer: return [.move(delta)]
        case .panning: return [.pan(delta)]
        case .dragging: return [.drag(.changed, delta)]
        case .scrolling: return [.scroll(delta)]
        case .zooming:
            // Moving up by 140 pt doubles the local view scale.
            return delta.y == 0 ? [] : [.zoom(pow(2, -delta.y / 140))]
        case .pending, .held, .choosingDriver, .suppressed: return []
        }
    }

    mutating func end(_ ids: Set<Int>, at time: TimeInterval, cancelled: Bool = false) -> [Action] {
        guard !active.isDisjoint(with: ids) else { return [] }
        let isTap = !cancelled && mode == .pending && driver == nil && anchor?.zone == .primary
            && time - downAt < hold
        let result: [Action] = isTap ? [.click] : finish(cancelled: cancelled)
        active.subtract(ids)
        if active.isEmpty {
            self = Self()
        } else if cancelled || mode == .suppressed {
            mode = .suppressed
        } else if mode == .zooming, let driver, active.contains(driver.id) {
            // Lifting the right thumb frees the moving left finger to pan from here.
            // Its previous travel was zoom input and must not move the picture again.
            anchor = Contact(id: driver.id, zone: driver.zone, position: last)
            self.driver = nil
            mode = .pending
        } else {
            // Keep a resting anchor quiet between strokes, including scroll strokes
            // when the view is magnified. A new finger can use it immediately.
            if let driver, active.contains(driver.id) { anchor = driver }
            driver = nil
            mode = .held
        }
        return result
    }

    /// View or scene teardown can prevent any more touchesEnded events from arriving.
    mutating func cancelAll() -> [Action] {
        let result = finish(cancelled: true)
        self = Self()
        return result
    }

    private func finish(cancelled: Bool) -> [Action] {
        switch mode {
        case .dragging: return [.drag(cancelled ? .cancelled : .ended, .zero)]
        case .scrolling: return [.scrollEnd]
        default: return []
        }
    }

    private mutating func suppress() -> [Action] {
        let result = finish(cancelled: true)
        mode = .suppressed
        return result
    }
}

#if os(iOS)
import SwiftUI
import UIKit

struct MiniPadTrackpad: UIViewRepresentable {
    let onMove: (CGPoint) -> Void
    let onClick: () -> Void
    let onScroll: (CGPoint) -> Void
    let onZoom: (CGFloat) -> Void
    let onDrag: (MiniPadDragPhase, CGPoint) -> Void
    var onScrollEnd: () -> Void = {}
    var canPan = false
    var onPan: (CGPoint) -> Void = { _ in }

    func makeUIView(context: Context) -> TouchView { TouchView(actions: self) }
    func updateUIView(_ view: TouchView, context: Context) { view.actions = self }
    static func dismantleUIView(_ view: TouchView, coordinator: ()) { view.cancelTouches() }

    final class TouchView: UIView {
        var actions: MiniPadTrackpad
        private var machine = MiniPadGestureMachine()
        private let auxiliary = CALayer()
        private let primary = CALayer()
        private var previousBounds = CGRect.zero

        init(actions: MiniPadTrackpad) {
            self.actions = actions
            super.init(frame: .zero)
            isMultipleTouchEnabled = true
            isOpaque = false
            isAccessibilityElement = true
            accessibilityIdentifier = "miniPadTrackpad"
            accessibilityLabel = "Split trackpad"
            accessibilityHint = "Use the right pad to move, tap, or hold and drag. Slide on the left pad to pan a magnified view. Hold left and slide right to scroll. Hold right and slide left vertically to zoom."
            accessibilityTraits = [.allowsDirectInteraction]
            for panel in [auxiliary, primary] {
                panel.backgroundColor = UIColor(red: 233 / 255, green: 235 / 255, blue: 238 / 255, alpha: 1).cgColor
                panel.borderColor = UIColor(red: 174 / 255, green: 181 / 255, blue: 190 / 255, alpha: 1).cgColor
                panel.borderWidth = 1
                panel.cornerRadius = 13
                panel.cornerCurve = .continuous
                layer.addSublayer(panel)
            }
            NotificationCenter.default.addObserver(self, selector: #selector(cancelTouches),
                name: UIApplication.willResignActiveNotification, object: nil)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard bounds != previousBounds else { return }
            cancelTouches()
            previousBounds = bounds
            let layout = MiniPadPanelLayout(bounds: bounds)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            auxiliary.frame = layout.auxiliary
            primary.frame = layout.primary
            CATransaction.commit()
        }

        override func willMove(toWindow newWindow: UIWindow?) {
            if newWindow == nil { cancelTouches() }
            super.willMove(toWindow: newWindow)
        }

        @objc func cancelTouches() { dispatch(machine.cancelAll()) }

        private func identifier(_ touch: UITouch) -> Int { Int(bitPattern: ObjectIdentifier(touch)) }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
            let layout = MiniPadPanelLayout(bounds: bounds)
            let contacts = touches.map { touch in
                let position = touch.location(in: self)
                return MiniPadGestureMachine.Contact(id: identifier(touch), zone: layout.zone(at: position), position: position)
            }
            dispatch(machine.begin(contacts, at: event?.timestamp ?? ProcessInfo.processInfo.systemUptime))
        }

        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
            let updates = touches.map {
                MiniPadGestureMachine.Movement(id: identifier($0), position: $0.location(in: self), time: $0.timestamp)
            }
            dispatch(machine.move(updates, canPan: actions.canPan))
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
            // Account for the release location when no last move event was delivered.
            touchesMoved(touches, with: event)
            dispatch(machine.end(Set(touches.map(identifier)), at: event?.timestamp ?? ProcessInfo.processInfo.systemUptime))
        }

        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
            dispatch(machine.end(Set(touches.map(identifier)), at: event?.timestamp ?? ProcessInfo.processInfo.systemUptime,
                                 cancelled: true))
        }

        private func dispatch(_ events: [MiniPadGestureMachine.Action]) {
            for event in events {
                switch event {
                case let .move(delta): actions.onMove(delta)
                case let .pan(delta): actions.onPan(delta)
                case .click: actions.onClick()
                case let .scroll(delta): actions.onScroll(delta)
                case .scrollEnd: actions.onScrollEnd()
                case let .zoom(factor): actions.onZoom(factor)
                case let .drag(phase, delta): actions.onDrag(phase, delta)
                }
            }
        }
    }
}
#endif
