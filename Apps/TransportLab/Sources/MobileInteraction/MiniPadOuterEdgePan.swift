#if os(iOS)
import SwiftUI
import UIKit

/// Outer display edge-pan overlay: intercepts single-finger pans along the left
/// vertical strip and bottom horizontal strip while passing all center touches
/// directly through to the remote surface.
struct MiniPadOuterEdgePanOverlay: View {
    let zones: MiniPadOuterEdgeZones
    let enabled: Bool
    let canPan: Bool
    let onPan: (CGPoint) -> CGPoint

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var activeZone: MiniPadOuterEdgeZones.Zone?

    var body: some View {
        ZStack(alignment: .topLeading) {
            OuterEdgePanHostView(
                zones: zones,
                enabled: enabled,
                canPan: canPan,
                onPan: onPan,
                onActiveZoneChange: { next in
                    if reduceMotion {
                        activeZone = next
                    } else {
                        withAnimation(.easeOut(duration: 0.14)) {
                            activeZone = next
                        }
                    }
                }
            )
            .frame(width: zones.screenSize.width, height: zones.screenSize.height)

            if enabled {
                let leftActive = activeZone == .leftVertical
                Capsule()
                    .fill(.clear)
                    .frame(width: leftActive ? 6 : 4.5, height: leftActive ? 96 : 68)
                    .miniPadClearGlass(Capsule())
                    .overlay(
                        Capsule()
                            .strokeBorder(Color.white.opacity(leftActive ? 0.52 : 0.28), lineWidth: 0.6)
                    )
                    .shadow(color: .black.opacity(0.24), radius: 3, y: 1)
                    .opacity(canPan ? (leftActive ? 1.0 : 0.72) : 0.35)
                    .position(x: 9, y: zones.leftRect.midY)
                    .allowsHitTesting(false)
                    .accessibilityIdentifier("miniPadOuterLeftPanStrip")

                let bottomActive = activeZone == .bottomHorizontal
                HStack(spacing: 5) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(Color.white.opacity(bottomActive ? 0.85 : 0.55))
                    Capsule()
                        .fill(.clear)
                        .frame(width: bottomActive ? 136 : 96, height: bottomActive ? 7 : 5.5)
                        .miniPadClearGlass(Capsule())
                        .overlay(
                            Capsule()
                                .strokeBorder(Color.white.opacity(bottomActive ? 0.55 : 0.30), lineWidth: 0.6)
                        )
                    Image(systemName: "chevron.right")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(Color.white.opacity(bottomActive ? 0.85 : 0.55))
                }
                .shadow(color: .black.opacity(0.26), radius: 3, y: 1)
                .opacity(canPan ? (bottomActive ? 1.0 : 0.78) : 0.35)
                .position(x: zones.bottomRect.midX, y: zones.bottomRect.midY)
                .allowsHitTesting(false)
                .accessibilityIdentifier("miniPadOuterBottomPanStrip")
            }
        }
        .frame(width: zones.screenSize.width, height: zones.screenSize.height, alignment: .topLeading)
        .onChange(of: enabled) { _, isEnabled in
            if !isEnabled {
                activeZone = nil
            }
        }
    }
}

private struct OuterEdgePanHostView: UIViewRepresentable {
    let zones: MiniPadOuterEdgeZones
    let enabled: Bool
    let canPan: Bool
    let onPan: (CGPoint) -> CGPoint
    let onActiveZoneChange: (MiniPadOuterEdgeZones.Zone?) -> Void

    func makeUIView(context: Context) -> TouchView {
        TouchView(
            zones: zones,
            enabled: enabled,
            canPan: canPan,
            onPan: onPan,
            onActiveZoneChange: onActiveZoneChange
        )
    }

    func updateUIView(_ view: TouchView, context: Context) {
        view.update(
            zones: zones,
            enabled: enabled,
            canPan: canPan,
            onPan: onPan,
            onActiveZoneChange: onActiveZoneChange
        )
    }

    static func dismantleUIView(_ view: TouchView, coordinator: ()) {
        view.teardown()
    }

    final class TouchView: UIView {
        private var zones: MiniPadOuterEdgeZones
        private var enabled: Bool
        private var canPan: Bool
        private var onPan: (CGPoint) -> CGPoint
        private var onActiveZoneChange: (MiniPadOuterEdgeZones.Zone?) -> Void

        private var motion = MiniPadPanMotion()
        private var panSmoother = MiniPadPanSmoother()
        private var displayLink: CADisplayLink?
        private var coastingAxis: MiniPadOuterEdgeZones.Zone?

        private var activeTouch: UITouch?
        private var resolvedAxis: MiniPadOuterEdgeZones.Zone?
        private var startPoint: CGPoint = .zero
        private var lastPoint: CGPoint = .zero
        private var hasPanned = false
        private var didFireHaptic = false
        private let haptic = UIImpactFeedbackGenerator(style: .light)

        init(
            zones: MiniPadOuterEdgeZones,
            enabled: Bool,
            canPan: Bool,
            onPan: @escaping (CGPoint) -> CGPoint,
            onActiveZoneChange: @escaping (MiniPadOuterEdgeZones.Zone?) -> Void
        ) {
            self.zones = zones
            self.enabled = enabled
            self.canPan = canPan
            self.onPan = onPan
            self.onActiveZoneChange = onActiveZoneChange
            super.init(frame: .zero)
            isMultipleTouchEnabled = false
            isOpaque = false
            backgroundColor = .clear
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(handleResignActive),
                name: UIApplication.willResignActiveNotification,
                object: nil
            )
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        deinit {
            displayLink?.invalidate()
            NotificationCenter.default.removeObserver(self)
        }

        func update(
            zones: MiniPadOuterEdgeZones,
            enabled: Bool,
            canPan: Bool,
            onPan: @escaping (CGPoint) -> CGPoint,
            onActiveZoneChange: @escaping (MiniPadOuterEdgeZones.Zone?) -> Void
        ) {
            let wasEnabled = self.enabled
            let wasCanPan = self.canPan
            self.zones = zones
            self.enabled = enabled
            self.canPan = canPan
            self.onPan = onPan
            self.onActiveZoneChange = onActiveZoneChange
            if !enabled || (wasEnabled && wasCanPan != canPan && !canPan) {
                cancelActiveTouch()
                stopMotion()
            }
        }

        func teardown() {
            cancelActiveTouch()
            stopMotion()
        }

        override func willMove(toWindow newWindow: UIWindow?) {
            if newWindow == nil {
                teardown()
            }
            super.willMove(toWindow: newWindow)
        }

        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
            guard enabled, !isHidden, alpha > 0.01, isUserInteractionEnabled else { return nil }
            guard bounds.contains(point) else { return nil }
            return zones.zone(at: point) != .passThrough ? self : nil
        }

        @objc private func handleResignActive() {
            teardown()
        }

        private func stopMotion() {
            displayLink?.invalidate()
            displayLink = nil
            coastingAxis = nil
            motion.cancel()
        }

        private func cancelActiveTouch() {
            let hadAxis = resolvedAxis != nil
            activeTouch = nil
            resolvedAxis = nil
            startPoint = .zero
            lastPoint = .zero
            hasPanned = false
            didFireHaptic = false
            panSmoother.reset()
            if hadAxis {
                onActiveZoneChange(nil)
            }
        }

        @objc private func advancePan(_ link: CADisplayLink) {
            guard window != nil, enabled, canPan, !UIAccessibility.isReduceMotionEnabled else {
                stopMotion()
                return
            }
            var delta = motion.advance(to: link.targetTimestamp)
            switch coastingAxis {
            case .leftVertical:
                delta.x = 0
            case .bottomHorizontal:
                delta.y = 0
            default:
                delta = .zero
            }
            if delta != .zero {
                let applied = onPan(delta)
                motion.stop(
                    horizontal: abs(applied.x - delta.x) > 0.001,
                    vertical: abs(applied.y - delta.y) > 0.001
                )
            }
            if !motion.isCoasting {
                stopMotion()
            }
        }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard enabled, activeTouch == nil, let touch = touches.first else { return }
            let point = touch.location(in: self)
            let zone = zones.zone(at: point)
            guard zone != .passThrough else { return }

            stopMotion()
            panSmoother.reset()
            let time = event?.timestamp ?? touch.timestamp
            motion.begin(at: time)

            activeTouch = touch
            startPoint = point
            lastPoint = point
            hasPanned = false
            didFireHaptic = false
            haptic.prepare()

            if zone == .leftVertical || zone == .bottomHorizontal {
                resolvedAxis = zone
                onActiveZoneChange(zone)
            } else {
                resolvedAxis = nil
            }
        }

        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard enabled, let touch = activeTouch, touches.contains(touch) else { return }
            let point = touch.location(in: self)
            let rawDelta = CGPoint(x: point.x - lastPoint.x, y: point.y - lastPoint.y)
            lastPoint = point
            let time = event?.timestamp ?? touch.timestamp

            if resolvedAxis == nil {
                let totalDelta = CGPoint(x: point.x - startPoint.x, y: point.y - startPoint.y)
                guard let axis = MiniPadOuterEdgeZones.resolvedCornerAxis(delta: totalDelta) else {
                    return
                }
                resolvedAxis = axis
                onActiveZoneChange(axis)
                motion.begin(at: time)
                panSmoother.reset()
            }

            guard let axis = resolvedAxis, canPan else { return }
            let axisDelta: CGPoint
            switch axis {
            case .leftVertical:
                axisDelta = CGPoint(x: 0, y: rawDelta.y)
            case .bottomHorizontal:
                axisDelta = CGPoint(x: rawDelta.x, y: 0)
            default:
                return
            }

            if !didFireHaptic && axisDelta != .zero {
                didFireHaptic = true
                haptic.impactOccurred(intensity: 0.35)
            }

            let smoothed = panSmoother.filter(delta: axisDelta, at: time)
            guard smoothed != .zero else { return }
            let gained = motion.drag(by: smoothed, at: time)
            let constrained: CGPoint
            switch axis {
            case .leftVertical:
                constrained = CGPoint(x: 0, y: gained.y)
            case .bottomHorizontal:
                constrained = CGPoint(x: gained.x, y: 0)
            default:
                constrained = .zero
            }
            if constrained != .zero {
                hasPanned = true
                _ = onPan(constrained)
            }
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard let touch = activeTouch, touches.contains(touch) else { return }
            let time = event?.timestamp ?? touch.timestamp
            let lockedAxis = resolvedAxis
            let wasPanning = hasPanned && lockedAxis != nil
            cancelActiveTouch()

            if wasPanning, enabled, canPan, !UIAccessibility.isReduceMotionEnabled, motion.release(at: time) {
                coastingAxis = lockedAxis
                let link = CADisplayLink(target: self, selector: #selector(advancePan))
                displayLink = link
                link.add(to: .main, forMode: .common)
            } else {
                motion.cancel()
            }
        }

        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard let touch = activeTouch, touches.contains(touch) else { return }
            cancelActiveTouch()
            stopMotion()
        }
    }
}
#endif
