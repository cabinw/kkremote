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
    var isPanning: Bool { mode == .panning }
    private var allowsTap = true
    private var active: Set<Int> = []
    private var anchor: Contact?
    private var driver: Contact?
    private var last = CGPoint.zero
    private var downAt: TimeInterval = 0
    private let slop: CGFloat = 5
    private let hold: TimeInterval = 0.30
    private let simultaneousInterval: TimeInterval = 0.05

    mutating func begin(_ contacts: [Contact], at time: TimeInterval, stoppingMomentum: Bool = false) -> [Action] {
        guard !contacts.isEmpty else { return [] }
        active.formUnion(contacts.map(\.id))
        guard mode != .suppressed, active.count <= 2,
              contacts.allSatisfy({ $0.zone != nil }) else { return suppress() }

        if anchor == nil {
            allowsTap = !stoppingMomentum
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
        let isTap = allowsTap && !cancelled && mode == .pending && driver == nil && anchor?.zone == .primary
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
    var onPan: (CGPoint) -> CGPoint = { _ in .zero }

    func makeUIView(context: Context) -> TouchView { TouchView(actions: self) }
    func updateUIView(_ view: TouchView, context: Context) { view.actions = self }
    static func dismantleUIView(_ view: TouchView, coordinator: ()) { view.cancelTouches() }

    final class TouchView: UIView, UIGestureRecognizerDelegate {
        var actions: MiniPadTrackpad {
            didSet {
                if oldValue.canPan != actions.canPan {
                    stopMotion()
                    if actions.canPan { motion.begin(at: ProcessInfo.processInfo.systemUptime) }
                }
            }
        }
        private var motion = MiniPadPanMotion()
        private var displayLink: CADisplayLink?
        private let outsideTouch = UITapGestureRecognizer()
        private var machine = MiniPadGestureMachine()
        private let auxiliary = CAGradientLayer()
        private let primary = CAGradientLayer()
        private let auxiliaryHint = UILabel()
        private let primaryHint = UILabel()
        private var activeTouchIDs: Set<Int> = []
        private var previousBounds = CGRect.zero

        init(actions: MiniPadTrackpad) {
            self.actions = actions
            super.init(frame: .zero)
            isMultipleTouchEnabled = true
            isOpaque = false
            isAccessibilityElement = true
            accessibilityIdentifier = "miniPadTrackpad"
            accessibilityLabel = "Split trackpad"
            accessibilityHint = "Use the right pad to move, tap, or hold and drag. Slide slowly on the left pad for precision, or flick to travel. Touch the pad to stop. Hold left and slide right to scroll. Hold right and slide left vertically to zoom."
            accessibilityTraits = [.allowsDirectInteraction]
            let glassColors = [
                UIColor.white.withAlphaComponent(0.11).cgColor,
                UIColor.white.withAlphaComponent(0.055).cgColor
            ]
            for panel in [auxiliary, primary] {
                panel.colors = glassColors
                panel.startPoint = CGPoint(x: 0.5, y: 0)
                panel.endPoint = CGPoint(x: 0.5, y: 1)
                panel.borderColor = UIColor.white.withAlphaComponent(0.18).cgColor
                panel.borderWidth = 0.5
                panel.cornerRadius = 22
                panel.cornerCurve = .continuous
                layer.addSublayer(panel)
            }
            configureHint(auxiliaryHint, title: "视图", subtitle: "两指缩放 · 拖动平移")
            configureHint(primaryHint, title: "指针", subtitle: "移动 · 轻点 · 两指滚动 · 按住拖拽")
            outsideTouch.delegate = self
            NotificationCenter.default.addObserver(self, selector: #selector(cancelTouches),
                name: UIApplication.willResignActiveNotification, object: nil)
        }

        private func configureHint(_ label: UILabel, title: String, subtitle: String) {
            let text = NSMutableAttributedString(
                string: "\(title)\n",
                attributes: [
                    .font: UIFont.systemFont(ofSize: 13, weight: .semibold),
                    .foregroundColor: UIColor.white.withAlphaComponent(0.85)
                ]
            )
            text.append(NSAttributedString(
                string: subtitle,
                attributes: [
                    .font: UIFont.systemFont(ofSize: 11.5, weight: .regular),
                    .foregroundColor: UIColor.white.withAlphaComponent(0.55)
                ]
            ))
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = .center
            paragraph.lineSpacing = 3
            text.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: text.length))
            label.attributedText = text
            label.numberOfLines = 0
            label.isUserInteractionEnabled = false
            label.isAccessibilityElement = false
            addSubview(label)
        }

        private func updateHintVisibility(touching: Bool) {
            let targetAlpha: CGFloat = touching ? 0.25 : 1.0
            if UIAccessibility.isReduceMotionEnabled {
                auxiliaryHint.alpha = targetAlpha
                primaryHint.alpha = targetAlpha
            } else {
                UIView.animate(withDuration: 0.15, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                    self.auxiliaryHint.alpha = targetAlpha
                    self.primaryHint.alpha = targetAlpha
                }
            }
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
            auxiliaryHint.frame = layout.auxiliary.insetBy(dx: 10, dy: 10)
            primaryHint.frame = layout.primary.insetBy(dx: 12, dy: 10)
        }

        override func willMove(toWindow newWindow: UIWindow?) {
            if newWindow !== window {
                window?.removeGestureRecognizer(outsideTouch)
                cancelTouches()
            }
            super.willMove(toWindow: newWindow)
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            window?.addGestureRecognizer(outsideTouch)
        }

        // Stop the picture before a touch on the video, Dock, or shortcut bar is handled.
        // This observer declines every touch; the original control keeps its normal gesture.
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            if displayLink != nil, touch.view?.isDescendant(of: self) != true { stopMotion() }
            return false
        }

        @objc func cancelTouches() {
            activeTouchIDs.removeAll()
            updateHintVisibility(touching: false)
            stopMotion()
            dispatch(machine.cancelAll())
        }

        private func stopMotion() {
            displayLink?.invalidate()
            displayLink = nil
            motion.cancel()
        }

        @objc private func advancePan(_ link: CADisplayLink) {
            guard window != nil, actions.canPan, !UIAccessibility.isReduceMotionEnabled else {
                stopMotion()
                return
            }
            let delta = motion.advance(to: link.targetTimestamp)
            if delta != .zero {
                let applied = actions.onPan(delta)
                motion.stop(horizontal: abs(applied.x - delta.x) > 0.001,
                            vertical: abs(applied.y - delta.y) > 0.001)
            }
            if !motion.isCoasting { stopMotion() }
        }

        private func identifier(_ touch: UITouch) -> Int { Int(bitPattern: ObjectIdentifier(touch)) }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
            activeTouchIDs.formUnion(touches.map(identifier))
            updateHintVisibility(touching: !activeTouchIDs.isEmpty)
            let layout = MiniPadPanelLayout(bounds: bounds)
            let contacts = touches.map { touch in
                let position = touch.location(in: self)
                return MiniPadGestureMachine.Contact(id: identifier(touch), zone: layout.zone(at: position), position: position)
            }
            let time = event?.timestamp ?? ProcessInfo.processInfo.systemUptime
            let stoppingMomentum = displayLink != nil
            stopMotion()
            motion.begin(at: time)
            dispatch(machine.begin(contacts, at: time, stoppingMomentum: stoppingMomentum))
        }

        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
            let updates = touches.map {
                MiniPadGestureMachine.Movement(id: identifier($0), position: $0.location(in: self), time: $0.timestamp)
            }
            let time = event?.timestamp ?? updates.first?.time ?? ProcessInfo.processInfo.systemUptime
            dispatch(machine.move(updates, canPan: actions.canPan), at: time)
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
            // Account for the release location when no last move event was delivered.
            touchesMoved(touches, with: event)
            let ids = Set(touches.map(identifier))
            activeTouchIDs.subtract(ids)
            updateHintVisibility(touching: !activeTouchIDs.isEmpty)
            let time = event?.timestamp ?? ProcessInfo.processInfo.systemUptime
            let wasPanning = machine.isPanning
            dispatch(machine.end(ids, at: time))
            guard !machine.isPanning else { return } // Only the panning finger's lift can start a coast.
            if wasPanning, actions.canPan, !UIAccessibility.isReduceMotionEnabled, motion.release(at: time) {
                let link = CADisplayLink(target: self, selector: #selector(advancePan))
                displayLink = link
                link.add(to: .main, forMode: .common)
            } else {
                // A zoom can leave one finger down, ready to start a fresh pan.
                motion.begin(at: time)
            }
        }

        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
            let ids = Set(touches.map(identifier))
            activeTouchIDs.subtract(ids)
            updateHintVisibility(touching: !activeTouchIDs.isEmpty)
            stopMotion()
            dispatch(machine.end(ids, at: event?.timestamp ?? ProcessInfo.processInfo.systemUptime,
                                 cancelled: true))
        }

        private func dispatch(_ events: [MiniPadGestureMachine.Action], at time: TimeInterval = ProcessInfo.processInfo.systemUptime) {
            for event in events {
                switch event {
                case let .move(delta): actions.onMove(delta)
                case let .pan(delta): _ = actions.onPan(motion.drag(by: delta, at: time))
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
