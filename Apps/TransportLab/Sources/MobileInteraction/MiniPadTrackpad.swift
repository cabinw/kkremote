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

/// A touch owns its starting panel until it lifts. The first contact in a chord is the anchor.
struct MiniPadGestureMachine {
    struct Contact {
        let id: Int
        let zone: MiniPadZone?
        let position: CGPoint
    }

    enum Action: Equatable {
        case move(CGPoint), click, scroll(CGPoint), scrollEnd, zoom(CGFloat)
        case drag(MiniPadDragPhase, CGPoint)
    }

    private enum Mode { case pending, pointer, dragging, scrolling, zooming, suppressed }
    private var mode = Mode.pending
    private var active: Set<Int> = []
    private var anchor: Contact?
    private var driver: Contact?
    private var last = CGPoint.zero
    private var downAt: TimeInterval = 0
    private let slop: CGFloat = 5
    private let hold: TimeInterval = 0.30

    mutating func begin(_ contacts: [Contact], at time: TimeInterval) -> [Action] {
        guard !contacts.isEmpty else { return [] }
        for contact in contacts { active.insert(contact.id) }
        // Contacts arriving together have no reliable press order. Extra fingers
        // and touches in the gap must not turn into a click after the others lift.
        guard contacts.count == 1, active.count <= 2, mode == .pending,
              let contact = contacts.first, let zone = contact.zone else { return suppress() }
        if let anchor {
            guard driver == nil, anchor.zone != zone else { return suppress() }
            driver = contact
        } else {
            anchor = contact
            downAt = time
        }
        last = contact.position
        return []
    }

    mutating func move(id: Int, to position: CGPoint, at time: TimeInterval) -> [Action] {
        guard mode != .suppressed, let anchor, active.contains(id) else { return [] }
        let moving = driver ?? anchor
        // UIKit may update both touches in the same unordered event. Only the
        // second contact in a chord drives motion; anchor jitter cannot change it.
        guard id == moving.id else { return [] }
        var delta = CGPoint(x: position.x - last.x, y: position.y - last.y)
        guard delta != .zero else { return [] }

        if mode == .pending {
            delta = CGPoint(x: position.x - moving.position.x, y: position.y - moving.position.y)
            if driver != nil, anchor.zone == .primary {
                guard abs(delta.y) > slop else { return [] }
                mode = .zooming
            } else {
                guard hypot(delta.x, delta.y) > slop else { return [] }
                if driver != nil {
                    mode = .scrolling
                } else if anchor.zone == .auxiliary {
                    return suppress()
                } else if time - downAt >= hold {
                    mode = .dragging
                    last = position
                    return [.drag(.began, .zero), .drag(.changed, delta)]
                } else {
                    mode = .pointer
                }
            }
        }
        last = position
        switch mode {
        case .pointer: return [.move(delta)]
        case .dragging: return [.drag(.changed, delta)]
        case .scrolling: return [.scroll(delta)]
        case .zooming:
            // Moving up by 140 pt doubles the local view scale.
            return delta.y == 0 ? [] : [.zoom(pow(2, -delta.y / 140))]
        case .pending, .suppressed: return []
        }
    }

    mutating func end(_ ids: Set<Int>, at time: TimeInterval, cancelled: Bool = false) -> [Action] {
        guard !active.isDisjoint(with: ids) else { return [] }
        let result: [Action]
        if !cancelled, mode == .pending, driver == nil, anchor?.zone == .primary,
           time - downAt < hold {
            result = [.click]
        } else {
            result = finish(cancelled: cancelled)
        }
        active.subtract(ids)
        mode = active.isEmpty ? .pending : .suppressed
        if active.isEmpty { anchor = nil; driver = nil }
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
            accessibilityHint = "Use the right pad to move, tap, or hold and drag. Hold left and slide right to scroll. Hold right and slide left vertically to zoom."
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
            for touch in touches {
                dispatch(machine.move(id: identifier(touch), to: touch.location(in: self), at: touch.timestamp))
            }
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
