#if os(iOS)
import SwiftUI
import UIKit

struct MiniPadArrowFlowerState: Equatable {
    let anchor: CGPoint
    let selected: MiniPadArrowDirection?
}

/// Single arrow key that sends the default direction on tap (< 0.35 s) and opens a 4-way
/// Liquid Glass petal wheel when held (>= 0.35 s). Dragging >= 18 pt selects and repeats.
struct MiniPadArrowButton: View {
    var defaultDirection: MiniPadArrowDirection = .right
    let width: CGFloat
    let height: CGFloat
    var isCompact: Bool = false
    var showsCapsuleChrome: Bool = true
    var useSystemArrowIcon: Bool = false
    var foregroundStyleColor: Color = .white
    var accessibilityID: String = "miniPadShortcut-Arrow"
    let onSend: (MiniPadArrowDirection) -> Void
    let onFlowerChange: (MiniPadArrowFlowerState?) -> Void

    @StateObject private var controller = Controller()
    @State private var isPressed = false

    var body: some View {
        GeometryReader { proxy in
            Group {
                if useSystemArrowIcon {
                    Image(systemName: "arrow.right")
                        .font(.system(size: 17, weight: .semibold))
                } else {
                    Text(verbatim: defaultDirection.symbol)
                        .font(.system(size: isCompact ? 14 : 15, weight: .medium))
                }
            }
            .foregroundStyle(foregroundStyleColor)
            .frame(width: width, height: height)
            .background {
                if showsCapsuleChrome {
                    Capsule()
                        .fill(.white.opacity(isPressed ? 0.20 : 0.08))
                        .overlay {
                            Capsule()
                                .strokeBorder(.white.opacity(0.22), lineWidth: 0.5)
                        }
                } else {
                    Circle()
                        .fill(.primary.opacity(isPressed ? 0.12 : 0))
                }
            }
            .contentShape(Capsule())
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .named(MiniPadArrowFlowerOverlay.coordinateSpaceName))
                    .onChanged { value in
                        let frame = proxy.frame(in: .named(MiniPadArrowFlowerOverlay.coordinateSpaceName))
                        let center = CGPoint(x: frame.midX, y: frame.midY)
                        if !isPressed {
                            isPressed = true
                            controller.beginPress(
                                anchor: center,
                                defaultDirection: defaultDirection,
                                onSend: onSend,
                                onFlowerChange: onFlowerChange
                            )
                        }
                        controller.updateDrag(translation: value.translation)
                    }
                    .onEnded { value in
                        isPressed = false
                        controller.endPress(translation: value.translation)
                    }
            )
        }
        .frame(width: width, height: height)
        .onDisappear {
            isPressed = false
            controller.cancel()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("方向键，点按\(defaultDirection.chineseTitle)，长按选择四向")
        .accessibilityIdentifier(accessibilityID)
    }

    @MainActor
    private final class Controller: ObservableObject {
        private var pressActive = false
        private var flowerOpen = false
        private var anchor: CGPoint = .zero
        private var defaultDirection: MiniPadArrowDirection = .right
        private var selectedDirection: MiniPadArrowDirection?
        private var lastTranslation: CGSize = .zero
        private var onSend: ((MiniPadArrowDirection) -> Void)?
        private var onFlowerChange: ((MiniPadArrowFlowerState?) -> Void)?
        private var holdTask: Task<Void, Never>?
        private var repeatTask: Task<Void, Never>?

        func beginPress(
            anchor: CGPoint,
            defaultDirection: MiniPadArrowDirection,
            onSend: @escaping (MiniPadArrowDirection) -> Void,
            onFlowerChange: @escaping (MiniPadArrowFlowerState?) -> Void
        ) {
            guard !pressActive else { return }
            self.pressActive = true
            self.flowerOpen = false
            self.anchor = anchor
            self.defaultDirection = defaultDirection
            self.selectedDirection = nil
            self.lastTranslation = .zero
            self.onSend = onSend
            self.onFlowerChange = onFlowerChange

            holdTask?.cancel()
            holdTask = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
                guard let self, !Task.isCancelled, self.pressActive else { return }
                self.flowerOpen = true
                let feedback = UISelectionFeedbackGenerator()
                feedback.prepare()
                feedback.selectionChanged()
                let initialDirection = MiniPadArrowWheelMath.direction(for: self.lastTranslation)
                self.applySelection(initialDirection, haptic: false)
                self.onFlowerChange?(MiniPadArrowFlowerState(anchor: self.anchor, selected: initialDirection))
            }
        }

        func updateDrag(translation: CGSize) {
            lastTranslation = translation
            guard flowerOpen else { return }
            let nextDirection = MiniPadArrowWheelMath.direction(for: translation)
            if nextDirection != selectedDirection {
                applySelection(nextDirection, haptic: nextDirection != nil)
                onFlowerChange?(MiniPadArrowFlowerState(anchor: anchor, selected: nextDirection))
            }
        }

        func endPress(translation: CGSize) {
            holdTask?.cancel()
            holdTask = nil
            repeatTask?.cancel()
            repeatTask = nil

            let wasActive = pressActive
            let wasOpen = flowerOpen
            let send = onSend
            let flower = onFlowerChange
            let fallbackDirection = defaultDirection

            pressActive = false
            flowerOpen = false
            selectedDirection = nil
            lastTranslation = .zero

            if wasOpen {
                // Release < 18 pt cancels without sending; >= 18 pt already sent and stops repeating.
                flower?(nil)
            } else if wasActive, hypot(translation.width, translation.height) < 60 {
                send?(fallbackDirection)
            }
        }

        func cancel() {
            holdTask?.cancel()
            holdTask = nil
            repeatTask?.cancel()
            repeatTask = nil
            if flowerOpen {
                onFlowerChange?(nil)
            }
            pressActive = false
            flowerOpen = false
            selectedDirection = nil
        }

        private func applySelection(_ direction: MiniPadArrowDirection?, haptic: Bool) {
            selectedDirection = direction
            repeatTask?.cancel()
            repeatTask = nil
            guard let direction else { return }
            if haptic {
                UISelectionFeedbackGenerator().selectionChanged()
            }
            onSend?(direction)
            repeatTask = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
                while let self, !Task.isCancelled, self.flowerOpen, self.selectedDirection == direction {
                    self.onSend?(direction)
                    do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
                }
            }
        }
    }
}

struct MiniPadArrowFlowerOverlay: View {
    static let coordinateSpaceName = "miniPadArrowSpace"

    let state: MiniPadArrowFlowerState
    let containerSize: CGSize

    private let diameter: CGFloat = 150

    private var clampedCenter: CGPoint {
        let radius = diameter / 2
        let edgeMargin: CGFloat = 8
        let minX = radius + edgeMargin
        let maxX = max(minX, containerSize.width - radius - edgeMargin)
        let minY = radius + edgeMargin
        let maxY = max(minY, containerSize.height - radius - edgeMargin)
        let idealX = state.anchor.x
        // Position the 150 pt flower 12 pt above the ~34 pt strip button center.
        let idealY = state.anchor.y - 17 - 12 - radius
        return CGPoint(
            x: min(max(idealX, minX), maxX),
            y: min(max(idealY, minY), maxY)
        )
    }

    var body: some View {
        let center = clampedCenter
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                petal(.up)
                Spacer(minLength: 0)
            }
            HStack(spacing: 0) {
                petal(.left)
                Circle()
                    .fill(.white.opacity(0.60))
                    .frame(width: 8, height: 8)
                    .frame(width: 44, height: 44)
                petal(.right)
            }
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                petal(.down)
                Spacer(minLength: 0)
            }
        }
        .padding(8)
        .frame(width: diameter, height: diameter)
        .miniPadGlass(Circle())
        .position(center)
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("四向方向键浮层")
        .accessibilityIdentifier("miniPadArrowFlower")
    }

    private func petal(_ direction: MiniPadArrowDirection) -> some View {
        let selected = state.selected == direction
        return Text(verbatim: direction.symbol)
            .font(.system(size: 22, weight: .medium))
            .foregroundStyle(selected ? .black : .white)
            .frame(width: 44, height: 44)
            .background {
                if selected {
                    Circle().fill(.white.opacity(0.85))
                }
            }
    }
}
#endif
