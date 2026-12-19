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
        let width = max(0, bounds.width)
        let gap = min(10, width)
        let usable = width - gap
        let ratio = (1 + sqrt(CGFloat(5))) / 2
        let leftWidth = usable / (1 + ratio)
        auxiliary = CGRect(x: bounds.minX, y: bounds.minY, width: leftWidth, height: max(0, bounds.height))
        primary = CGRect(x: auxiliary.maxX + gap, y: bounds.minY, width: usable - leftWidth, height: max(0, bounds.height))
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
        case move(CGPoint), pan(CGPoint), click, secondaryClick, scroll(CGPoint), scrollEnd, zoom(CGFloat)
        case drag(MiniPadDragPhase, CGPoint)
    }

    struct Movement {
        let id: Int
        let position: CGPoint
        let time: TimeInterval
    }

    private enum Mode { case pending, choosingDriver, primaryTwoFinger, pointer, panning, dragging, scrolling, zooming, suppressed }
    private var mode = Mode.pending
    var isPanning: Bool { mode == .panning }
    private var allowsTap = true
    private var allowsDrag = true
    private var tapDragArmed = false
    private var lastPrimaryTapAt: TimeInterval?
    private var lastPrimaryTapPosition: CGPoint?
    private var chordDownAt: TimeInterval = 0
    private var chordAllowsSecondaryClick = false
    private var active: Set<Int> = []
    private var anchor: Contact?
    private var driver: Contact?
    private var anchorLast = CGPoint.zero
    private var driverLast = CGPoint.zero
    private var anchorOrigin = CGPoint.zero
    private var last = CGPoint.zero
    private var downAt: TimeInterval = 0
    private var simultaneousChord = false
    private let slop: CGFloat = 5
    private let twoFingerSlop: CGFloat = 10
    private let handoffSlop: CGFloat = 12
    private let tapTimeout: TimeInterval = 0.28
    private let secondaryTapTimeout: TimeInterval = 0.35
    private let dragHold: TimeInterval = 0.65
    private let tapDragWindow: TimeInterval = 0.28
    private let tapDragRadius: CGFloat = 36
    private let simultaneousInterval: TimeInterval = 0.05

    mutating func begin(_ contacts: [Contact], at time: TimeInterval, stoppingMomentum: Bool = false) -> [Action] {
        guard !contacts.isEmpty else { return [] }
        active.formUnion(contacts.map(\.id))
        guard mode != .suppressed, active.count <= 2,
              contacts.allSatisfy({ $0.zone != nil }) else { return suppress() }

        if anchor == nil {
            allowsTap = !stoppingMomentum
            allowsDrag = !stoppingMomentum
            if contacts[0].zone == .primary, !stoppingMomentum,
               let prevAt = lastPrimaryTapAt, let prevPos = lastPrimaryTapPosition,
               time - prevAt <= tapDragWindow,
               hypot(contacts[0].position.x - prevPos.x, contacts[0].position.y - prevPos.y) <= tapDragRadius {
                tapDragArmed = true
            } else {
                tapDragArmed = false
            }
            anchor = contacts[0]
            anchorLast = contacts[0].position
            anchorOrigin = contacts[0].position
            last = contacts[0].position
            downAt = time
            simultaneousChord = false
            guard contacts.count > 1 else { return [] }
        }
        guard let resting = anchor, let next = contacts.last, driver == nil else { return suppress() }

        if resting.zone == next.zone {
            guard resting.zone == .primary, (mode == .pending || mode == .pointer) else {
                return suppress()
            }
            let releases = finish(cancelled: true)
            anchor = Contact(id: resting.id, zone: resting.zone, position: anchorLast)
            driver = next
            driverLast = next.position
            anchorOrigin = anchorLast
            last = next.position
            allowsTap = false
            allowsDrag = false
            tapDragArmed = false
            chordDownAt = time
            chordAllowsSecondaryClick = true
            mode = .primaryTwoFinger
            return releases
        }

        // A second contact can take over from single-finger pointing or dragging.
        // Release the remote mouse before accepting any zoom, scroll, or right-click input.
        let canSecondary = (mode == .pending || mode == .pointer)
        let releases = finish(cancelled: true)
        simultaneousChord = time - downAt <= simultaneousInterval
        anchor = Contact(id: resting.id, zone: resting.zone, position: anchorLast)
        driver = next
        driverLast = next.position
        anchorOrigin = anchorLast
        last = next.position
        allowsTap = false
        allowsDrag = false
        tapDragArmed = false
        chordDownAt = time
        chordAllowsSecondaryClick = canSecondary
        mode = .choosingDriver
        return releases
    }

    mutating func move(id: Int, to position: CGPoint, at time: TimeInterval, canPan: Bool = false) -> [Action] {
        move([Movement(id: id, position: position, time: time)], canPan: canPan)
    }

    mutating func move(_ movements: [Movement], canPan: Bool = false) -> [Action] {
        guard mode != .suppressed, let first = anchor else { return [] }

        if mode == .primaryTwoFinger, let second = driver {
            if let aUpdate = movements.first(where: { $0.id == first.id }) {
                anchorLast = aUpdate.position
            }
            if let bUpdate = movements.first(where: { $0.id == second.id }) {
                driverLast = bUpdate.position
            }
            if hypot(anchorLast.x - first.position.x, anchorLast.y - first.position.y) > twoFingerSlop
                || hypot(driverLast.x - second.position.x, driverLast.y - second.position.y) > twoFingerSlop {
                mode = .suppressed
                chordAllowsSecondaryClick = false
            }
            return []
        }

        if mode == .choosingDriver, let second = driver {
            // UIKit delivers moved touches as a Set. Update both contacts first and
            // compare intent so stationary-finger jitter or Set order cannot win.
            if let aUpdate = movements.first(where: { $0.id == first.id }) {
                anchorLast = aUpdate.position
            }
            if let bUpdate = movements.first(where: { $0.id == second.id }) {
                driverLast = bUpdate.position
            }
            func intent(_ contact: Contact, _ current: CGPoint) -> CGFloat {
                let dx = current.x - contact.position.x
                let dy = current.y - contact.position.y
                return contact.zone == .primary ? hypot(dx, dy) : abs(dy)
            }
            let a = intent(first, anchorLast), b = intent(second, driverLast)
            guard max(a, b) > slop else { return [] }

            let anchorWins = a > b || (a == b && simultaneousChord && first.zone == .primary)
            if anchorWins {
                anchor = second
                driver = first
                let temp = anchorLast
                anchorLast = driverLast
                driverLast = temp
            }
            anchorOrigin = anchorLast
            guard let winner = driver else { return [] }
            last = driverLast
            let delta = CGPoint(x: driverLast.x - winner.position.x, y: driverLast.y - winner.position.y)
            if winner.zone == .auxiliary {
                mode = .zooming
                return delta.y == 0 ? [] : [.zoom(pow(2, -delta.y / 140))]
            } else {
                mode = .scrolling
                return delta == .zero ? [] : [.scroll(delta)]
            }
        }

        if let second = driver, mode == .zooming || mode == .scrolling {
            let prevAnchorLast = anchorLast
            var anchorStep: CGFloat = 0
            if let aUpdate = movements.first(where: { $0.id == first.id }) {
                anchorLast = aUpdate.position
                let adx = anchorLast.x - prevAnchorLast.x
                let ady = anchorLast.y - prevAnchorLast.y
                anchorStep = first.zone == .primary ? hypot(adx, ady) : abs(ady)
            }
            let prevDriverLast = driverLast
            var driverStep: CGFloat = 0
            var driverMoved = false
            if let bUpdate = movements.first(where: { $0.id == second.id }) {
                driverLast = bUpdate.position
                driverMoved = true
                let bdx = driverLast.x - prevDriverLast.x
                let bdy = driverLast.y - prevDriverLast.y
                driverStep = second.zone == .primary ? hypot(bdx, bdy) : abs(bdy)
            }

            if driverStep >= 2.5 && anchorStep < 1.5 {
                anchorOrigin = anchorLast
            }

            let tdx = anchorLast.x - anchorOrigin.x
            let tdy = anchorLast.y - anchorOrigin.y
            let anchorTravel = first.zone == .primary ? hypot(tdx, tdy) : abs(tdy)
            if anchorTravel > handoffSlop && driverStep < 2.5 && anchorStep > driverStep {
                let released = finish(cancelled: false)
                let anchorDelta = CGPoint(x: anchorLast.x - anchorOrigin.x, y: anchorLast.y - anchorOrigin.y)
                let oldAnchorLast = anchorLast
                let oldDriverLast = driverLast
                anchor = Contact(id: second.id, zone: second.zone, position: oldDriverLast)
                anchorLast = oldDriverLast
                anchorOrigin = oldDriverLast
                driver = Contact(id: first.id, zone: first.zone, position: oldAnchorLast)
                driverLast = oldAnchorLast
                last = oldAnchorLast
                if mode == .zooming {
                    mode = .scrolling
                    return released + (anchorDelta == .zero ? [] : [.scroll(anchorDelta)])
                } else {
                    mode = .zooming
                    return released + (anchorDelta.y == 0 ? [] : [.zoom(pow(2, -anchorDelta.y / 140))])
                }
            }

            guard driverMoved else { return [] }
            let previous = last
            last = driverLast
            let delta = CGPoint(x: last.x - previous.x, y: last.y - previous.y)
            guard delta != .zero else { return [] }
            switch mode {
            case .scrolling: return [.scroll(delta)]
            case .zooming: return delta.y == 0 ? [] : [.zoom(pow(2, -delta.y / 140))]
            default: return []
            }
        }

        guard driver == nil, let update = movements.first(where: { $0.id == first.id }) else { return [] }
        let previous = last
        last = update.position
        anchorLast = update.position
        if first.zone == .auxiliary, !canPan {
            // While fitted, keep a fresh origin for a later move without losing the anchor.
            anchor = Contact(id: first.id, zone: first.zone, position: last)
            anchorOrigin = last
            mode = .pending
            return []
        }
        let origin = mode == .pending ? first.position : previous
        let delta = CGPoint(x: last.x - origin.x, y: last.y - origin.y)
        guard delta != .zero else { return [] }
        if mode == .pending {
            guard hypot(delta.x, delta.y) > slop else { return [] }
            if first.zone == .auxiliary {
                mode = .panning
            } else if allowsDrag && (tapDragArmed || update.time - downAt >= dragHold) {
                mode = .dragging
                tapDragArmed = false
                return [.drag(.began, .zero), .drag(.changed, delta)]
            } else {
                mode = .pointer
            }
        }
        switch mode {
        case .pointer: return [.move(delta)]
        case .panning: return [.pan(delta)]
        case .dragging: return [.drag(.changed, delta)]
        case .pending, .choosingDriver, .primaryTwoFinger, .scrolling, .zooming, .suppressed: return []
        }
    }

    mutating func end(_ ids: Set<Int>, at time: TimeInterval, cancelled: Bool = false) -> [Action] {
        guard !active.isDisjoint(with: ids) else { return [] }
        let isTap = allowsTap && !cancelled && mode == .pending && driver == nil && anchor?.zone == .primary
            && time - downAt < tapTimeout
        let liftedPrimary = (anchor?.zone == .primary && ids.contains(anchor!.id))
            || (driver?.zone == .primary && ids.contains(driver!.id))
        let isSecondaryClick: Bool
        if !cancelled && chordAllowsSecondaryClick && time - chordDownAt < secondaryTapTimeout {
            isSecondaryClick = mode == .primaryTwoFinger || (mode == .choosingDriver && liftedPrimary)
        } else {
            isSecondaryClick = false
        }
        let wasPrimaryTwoFinger = mode == .primaryTwoFinger
        let result: [Action]
        if isTap {
            result = [.click]
        } else if isSecondaryClick {
            result = [.secondaryClick]
        } else {
            result = finish(cancelled: cancelled)
        }
        active.subtract(ids)
        if active.isEmpty {
            let savedTapAt = isTap ? time : nil
            let savedTapPos = isTap ? anchorOrigin : nil
            self = Self()
            lastPrimaryTapAt = savedTapAt
            lastPrimaryTapPosition = savedTapPos
        } else if cancelled || mode == .suppressed || wasPrimaryTwoFinger {
            mode = .suppressed
            chordAllowsSecondaryClick = false
        } else {
            let survivor: Contact
            let survivingPosition: CGPoint
            if let first = anchor, active.contains(first.id) {
                survivor = first
                survivingPosition = anchorLast
            } else if let second = driver, active.contains(second.id) {
                survivor = second
                survivingPosition = driverLast
            } else {
                mode = .suppressed
                chordAllowsSecondaryClick = false
                return result
            }
            anchor = Contact(id: survivor.id, zone: survivor.zone, position: survivingPosition)
            anchorLast = survivingPosition
            anchorOrigin = survivingPosition
            last = survivingPosition
            driver = nil
            driverLast = .zero
            mode = .pending
            allowsTap = false
            allowsDrag = false
            tapDragArmed = false
            simultaneousChord = false
            chordAllowsSecondaryClick = false
            downAt = time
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
    var onSecondaryClick: () -> Void = {}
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
        private var panSmoother = MiniPadPanSmoother()
        private var zoomSmoother = MiniPadZoomSmoother()
        private enum ActiveSmootherKind { case none, pan, zoom, other }
        private var activeSmootherKind: ActiveSmootherKind = .none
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
            configureHint(primaryHint, title: "指针", subtitle: "移动 · 轻点 · 双指/左按右点右键 · 滚动 · 长按拖拽")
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

        private func resetSmoothers() {
            panSmoother.reset()
            zoomSmoother.reset()
            activeSmootherKind = .none
        }

        @objc func cancelTouches() {
            activeTouchIDs.removeAll()
            updateHintVisibility(touching: false)
            stopMotion()
            resetSmoothers()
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
            resetSmoothers()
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
            let ids = Set(touches.map(identifier))
            activeTouchIDs.subtract(ids)
            updateHintVisibility(touching: !activeTouchIDs.isEmpty)
            let time = event?.timestamp ?? ProcessInfo.processInfo.systemUptime
            let wasPanning = machine.isPanning
            resetSmoothers()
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
            resetSmoothers()
            dispatch(machine.end(ids, at: event?.timestamp ?? ProcessInfo.processInfo.systemUptime,
                                 cancelled: true))
        }

        private func dispatch(_ events: [MiniPadGestureMachine.Action], at time: TimeInterval = ProcessInfo.processInfo.systemUptime) {
            for event in events {
                let nextKind: ActiveSmootherKind
                switch event {
                case .pan: nextKind = .pan
                case .zoom: nextKind = .zoom
                case .move, .click, .secondaryClick, .scroll, .scrollEnd, .drag: nextKind = .other
                }
                if nextKind != activeSmootherKind {
                    if activeSmootherKind == .pan || nextKind == .pan { panSmoother.reset() }
                    if activeSmootherKind == .zoom || nextKind == .zoom { zoomSmoother.reset() }
                    activeSmootherKind = nextKind
                }
                switch event {
                case let .move(delta): actions.onMove(delta)
                case let .pan(delta):
                    let smoothed = panSmoother.filter(delta: delta, at: time)
                    if smoothed != .zero { _ = actions.onPan(motion.drag(by: smoothed, at: time)) }
                case .click: actions.onClick()
                case .secondaryClick:
                    UIImpactFeedbackGenerator(style: .light).impactOccurred(intensity: 0.75)
                    actions.onSecondaryClick()
                case let .scroll(delta): actions.onScroll(delta)
                case .scrollEnd: actions.onScrollEnd()
                case let .zoom(factor):
                    if let smoothed = zoomSmoother.filter(factor: factor, at: time) { actions.onZoom(smoothed) }
                case let .drag(phase, delta):
                    if phase == .began {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred(intensity: 0.85)
                    }
                    actions.onDrag(phase, delta)
                }
            }
        }
    }
}
#endif
