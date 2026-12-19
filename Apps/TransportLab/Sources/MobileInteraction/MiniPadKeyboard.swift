#if os(iOS)
import AudioToolbox
import SwiftUI
import UIKit

@MainActor
final class MiniPadKeyboardFeedback {
    enum KeyKind { case character, delete, modifier }

    static let shared = MiniPadKeyboardFeedback()

    private let impact = UIImpactFeedbackGenerator(style: .light)

    private init() {
        impact.prepare()
    }

    func play(_ kind: KeyKind) {
        let intensity: CGFloat = kind == .character ? 0.55 : 0.70
        impact.impactOccurred(intensity: intensity)
        impact.prepare()
        let soundID: SystemSoundID
        switch kind {
        case .character: soundID = 1123
        case .delete: soundID = 1155
        case .modifier: soundID = 1156
        }
        AudioServicesPlaySystemSound(soundID)
    }
}

private struct MiniPadKeyStyle: ButtonStyle {
    enum Kind {
        case standard
        case function
        case primary
        case voiceActive
    }

    var icon: String?
    var title: String
    var fontSize: CGFloat
    var capHeight: CGFloat
    var radius: CGFloat
    var kind: Kind = .standard
    var showsLanguage = false
    var feedbackKind: MiniPadKeyboardFeedback.KeyKind = .character

    func makeBody(configuration: Configuration) -> some View {
        MiniPadKeyCapContent(
            icon: icon,
            title: title,
            fontSize: fontSize,
            capHeight: capHeight,
            radius: radius,
            kind: kind,
            showsLanguage: showsLanguage,
            feedbackKind: feedbackKind,
            isPressed: configuration.isPressed
        )
    }
}

private struct MiniPadKeyCapContent: View {
    var icon: String?
    var title: String
    var fontSize: CGFloat
    var capHeight: CGFloat
    var radius: CGFloat
    var kind: MiniPadKeyStyle.Kind
    var showsLanguage: Bool
    var feedbackKind: MiniPadKeyboardFeedback.KeyKind = .character
    var isPressed: Bool

    private var gradientColors: [Color] {
        if isPressed {
            switch kind {
            case .primary:
                return [Color(red: 0.36, green: 0.68, blue: 1.0), Color(red: 0.24, green: 0.54, blue: 0.96)]
            case .voiceActive:
                return [Color(red: 1.0, green: 0.36, blue: 0.38), Color(red: 0.88, green: 0.18, blue: 0.22)]
            case .standard, .function:
                return [.white.opacity(0.40), .white.opacity(0.28)]
            }
        }
        switch kind {
        case .standard:
            return [.white.opacity(0.17), .white.opacity(0.11)]
        case .function:
            return [.white.opacity(0.10), .white.opacity(0.06)]
        case .primary:
            return [Color(red: 0.294, green: 0.616, blue: 1.0), Color(red: 0.184, green: 0.482, blue: 0.941)]
        case .voiceActive:
            return [Color(red: 0.96, green: 0.25, blue: 0.28), Color(red: 0.80, green: 0.12, blue: 0.16)]
        }
    }

    private var topHighlightOpacity: Double {
        switch kind {
        case .standard: return 0.35
        case .function: return 0.22
        case .primary, .voiceActive: return 0.50
        }
    }

    var body: some View {
        Group {
            if let icon {
                Image(systemName: icon).font(.system(size: fontSize, weight: .regular))
            } else {
                Text(verbatim: title).font(.system(size: fontSize)).lineLimit(1)
            }
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity)
        .frame(height: capHeight)
        .background {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(LinearGradient(colors: gradientColors, startPoint: .top, endPoint: .bottom))
                .shadow(color: .black.opacity(0.30), radius: 0.6, x: 0, y: 1)
        }
        .overlay(alignment: .top) {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [.white.opacity(topHighlightOpacity), .clear],
                        startPoint: .top,
                        endPoint: .center
                    ),
                    lineWidth: 0.5
                )
        }
        .overlay(alignment: .bottomTrailing) {
            if showsLanguage {
                Text(verbatim: "A").font(.system(size: capHeight * 0.21))
                    .foregroundStyle(.white.opacity(0.48))
                    .padding(.trailing, capHeight * 0.10).padding(.bottom, capHeight * 0.10)
                    .accessibilityHidden(true)
            }
        }
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .onChange(of: isPressed) { wasPressed, nowPressed in
            if !wasPressed && nowPressed {
                MiniPadKeyboardFeedback.shared.play(feedbackKind)
            }
        }
    }
}

private struct MiniPadGlobeKey: View {
    let size: CGFloat
    let width: CGFloat
    let height: CGFloat
    let radius: CGFloat
    let onTap: () -> Void
    let onLongPress: () -> Void

    @State private var isPressed = false
    @State private var longPressed = false
    @State private var holdTask: Task<Void, Never>?

    var body: some View {
        MiniPadKeyCapContent(
            icon: "globe",
            title: "System keyboard",
            fontSize: size,
            capHeight: height,
            radius: radius,
            kind: .function,
            showsLanguage: false,
            feedbackKind: .modifier,
            isPressed: isPressed
        )
        .frame(width: width, height: height)
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    guard !isPressed else { return }
                    isPressed = true
                    longPressed = false
                    holdTask?.cancel()
                    holdTask = Task { @MainActor in
                        do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
                        guard !Task.isCancelled, isPressed else { return }
                        longPressed = true
                        UISelectionFeedbackGenerator().selectionChanged()
                        onLongPress()
                    }
                }
                .onEnded { value in
                    holdTask?.cancel()
                    holdTask = nil
                    let triggeredLongPress = longPressed
                    isPressed = false
                    longPressed = false
                    if !triggeredLongPress, hypot(value.translation.width, value.translation.height) < 60 {
                        onTap()
                    }
                }
        )
        .onDisappear {
            holdTask?.cancel()
            holdTask = nil
            isPressed = false
            longPressed = false
        }
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("切换输入法，长按打开系统键盘")
        .accessibilityIdentifier("miniPadKey-SystemInput")
    }
}

struct MiniPadShortcutRow: View {
    var onKey: (String, [String]) -> Void

    private struct Shortcut: Identifiable {
        let id: String
        let title: String
        let width: CGFloat
        let key: String
        let modifiers: [String]

        init(_ id: String, _ title: String, _ width: CGFloat, _ key: String, _ modifiers: [String] = []) {
            self.id = id
            self.title = title
            self.width = width
            self.key = key
            self.modifiers = modifiers
        }
    }

    private static let groups: [[Shortcut]] = [
        [Shortcut("Slash", "/", 44, "/"), Shortcut("At", "@", 44, "2", ["shift"]), Shortcut("Backtick", "`", 44, "`")],
        [Shortcut("Tab", "Tab", 56, "tab"), Shortcut("Copy", "⌘C", 60, "c", ["cmd"]), Shortcut("Paste", "⌘V", 60, "v", ["cmd"])],
        [Shortcut("Escape", "Esc", 44, "escape")]
    ]

    var body: some View {
        GeometryReader { proxy in
            let scale = min(1.35, max(0.85, proxy.size.width / 669))
            let h = proxy.size.height
            ScrollView(.horizontal) {
                HStack(spacing: 17 * scale) {
                    ForEach(Self.groups.indices, id: \.self) { index in
                        HStack(spacing: 5 * scale) {
                            ForEach(Self.groups[index]) { shortcut in
                                Button(shortcut.title) {
                                    onKey(shortcut.key, shortcut.modifiers)
                                }
                                .buttonStyle(MiniPadKeyStyle(title: shortcut.title,
                                    fontSize: min(h * 0.43, (index == 0 ? 20 : 15) * scale),
                                    capHeight: min(h, 33.3 * scale), radius: 8 * scale,
                                    kind: .function))
                                .frame(width: shortcut.width * scale, height: h)
                                .accessibilityLabel(shortcut.id == "Copy" || shortcut.id == "Paste" ? shortcut.id : shortcut.title)
                                .accessibilityIdentifier("miniPadShortcut-\(shortcut.id)")
                            }
                        }
                    }
                }
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 8)
                .frame(minWidth: proxy.size.width, alignment: .center)
            }
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .scrollIndicators(.hidden)
        }
        .accessibilityIdentifier("miniPadShortcutRow")
    }
}

struct MiniPadDockItem: Identifiable, Equatable {
    let id: String
    let name: String
    let iconData: Data?
    let isSelected: Bool
}

private struct MiniPadDockIconView: View {
    let app: MiniPadDockItem
    var cornerRadius: CGFloat = 6
    var fallbackFontSize: CGFloat = 13

    var body: some View {
        if let data = app.iconData, let image = UIImage(data: data) {
            Image(uiImage: image.withRenderingMode(.alwaysOriginal))
                .resizable()
                .scaledToFit()
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(.white.opacity(0.18))
                Text(verbatim: String(app.name.prefix(1)))
                    .font(.system(size: fallbackFontSize, weight: .bold))
                    .foregroundStyle(.white)
            }
        }
    }
}

private struct MiniPadToolbarDivider: View {
    var height: CGFloat = 22

    var body: some View {
        Rectangle()
            .fill(.white.opacity(0.32))
            .frame(width: 0.5, height: height)
            .padding(.horizontal, 2)
    }
}

/// Top collapsible Yosei-style clear Liquid Glass handle -> 5-icon pill bar.
struct MiniPadTopToolbar: View {
    let expanded: Bool
    let trackpad: Bool
    let panelCollapsed: Bool
    let voiceActive: Bool
    let onExpand: () -> Void
    let onCollapse: () -> Void
    let onVoice: () -> Void
    let onTrackpad: () -> Void
    let onKeyboard: () -> Void
    let onPaste: () -> Void
    let onMore: () -> Void

    var body: some View {
        Group {
            if !expanded {
                Button {
                    MiniPadKeyboardFeedback.shared.play(.modifier)
                    onExpand()
                } label: {
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [
                                    .white.opacity(0.42),
                                    .white.opacity(0.08),
                                    .white.opacity(0.20)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .frame(width: 54, height: 11)
                        .miniPadClearGlass(Capsule(), interactive: true)
                        .overlay {
                            Capsule()
                                .strokeBorder(
                                    LinearGradient(
                                        colors: [.white.opacity(0.65), .white.opacity(0.25)],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    ),
                                    lineWidth: 0.8
                                )
                        }
                        .shadow(color: .black.opacity(0.26), radius: 4, y: 1.5)
                        .frame(width: 84, height: 34)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("展开顶部工具栏")
                .accessibilityIdentifier("miniPadTopBarHandle")
                .transition(.scale(scale: 0.90).combined(with: .opacity))
            } else {
                HStack(spacing: 8) {
                    topIconButton(
                        icon: "waveform",
                        label: voiceActive ? "停止电脑语音输入" : "电脑语音输入",
                        tint: voiceActive ? .red : .primary,
                        highlighted: voiceActive,
                        highlightColor: Color.red.opacity(0.18),
                        ringColor: Color.red.opacity(0.28),
                        id: "miniPadTopVoice",
                        action: onVoice
                    )
                    topIconButton(
                        icon: "cursorarrow",
                        label: "切换到触控板",
                        tint: .primary,
                        highlighted: trackpad && !panelCollapsed,
                        highlightColor: Color.primary.opacity(0.12),
                        ringColor: Color.primary.opacity(0.16),
                        id: "miniPadTopTrackpad",
                        action: onTrackpad
                    )
                    topIconButton(
                        icon: "keyboard",
                        label: "切换到键盘",
                        tint: .primary,
                        highlighted: !trackpad && !panelCollapsed,
                        highlightColor: Color.primary.opacity(0.12),
                        ringColor: Color.primary.opacity(0.16),
                        id: "miniPadTopKeyboard",
                        action: onKeyboard
                    )
                    topIconButton(
                        icon: "doc.on.clipboard",
                        label: "粘贴",
                        tint: .primary,
                        highlighted: false,
                        highlightColor: .clear,
                        ringColor: .clear,
                        id: "miniPadTopPaste",
                        action: onPaste
                    )
                    topIconButton(
                        icon: "ellipsis",
                        label: "会话与更多",
                        tint: .primary,
                        highlighted: false,
                        highlightColor: .clear,
                        ringColor: .clear,
                        id: "miniPadMore",
                        action: onMore
                    )
                }
                .padding(.horizontal, 12)
                .frame(height: 48)
                .miniPadClearGlass(Capsule(), interactive: true)
                .overlay {
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [.white.opacity(0.18), .clear, .white.opacity(0.06)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .allowsHitTesting(false)
                }
                .overlay {
                    Capsule()
                        .strokeBorder(
                            LinearGradient(
                                colors: [.white.opacity(0.65), .white.opacity(0.22)],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 0.8
                        )
                        .allowsHitTesting(false)
                }
                .shadow(color: .black.opacity(0.24), radius: 14, y: 6)
                .gesture(
                    DragGesture(minimumDistance: 12)
                        .onEnded { value in
                            if value.translation.height < -14 {
                                onCollapse()
                            }
                        }
                )
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("miniPadTopToolbar")
                .transition(.scale(scale: 0.88).combined(with: .opacity))
            }
        }
    }

    private func topIconButton(
        icon: String,
        label: String,
        tint: Color,
        highlighted: Bool,
        highlightColor: Color,
        ringColor: Color,
        id: String,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            MiniPadKeyboardFeedback.shared.play(.modifier)
            action()
        } label: {
            Image(systemName: icon)
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 44, height: 42)
                .background {
                    if highlighted {
                        Circle()
                            .fill(highlightColor)
                            .overlay(
                                Circle()
                                    .strokeBorder(ringColor, lineWidth: 0.6)
                            )
                            .frame(width: 36, height: 36)
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }
}

/// Interactive desktop minimap preview showing the visible viewport rectangle & cursor inside a frosted glass collar.
struct MiniPadViewportMinimap: View {
    let thumbnail: UIImage?
    let wallpaperJPEG: Data?
    let visibleRect: CGRect
    let cursorNormalized: CGPoint?
    let size: CGSize
    let cornerRadius: CGFloat
    let onPanToNormalized: (CGPoint) -> Void
    let onResetViewport: () -> Void

    @State private var isDragging = false

    var body: some View {
        let bezel: CGFloat = cornerRadius >= 9 ? 2.5 : 2.0
        let outerShape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let innerSize = CGSize(width: max(8, size.width - bezel * 2), height: max(8, size.height - bezel * 2))
        let innerRadius = max(3, cornerRadius - bezel)
        let innerShape = RoundedRectangle(cornerRadius: innerRadius, style: .continuous)
        let boxRadius = max(2.5, innerRadius * 0.45)
        let boxW = max(8, min(innerSize.width - 2, visibleRect.width * innerSize.width))
        let boxH = max(8, min(innerSize.height - 2, visibleRect.height * innerSize.height))
        let boxX = max(1, min(innerSize.width - 1 - boxW, visibleRect.minX * innerSize.width))
        let boxY = max(1, min(innerSize.height - 1 - boxH, visibleRect.minY * innerSize.height))
        let viewportBox = CGRect(x: boxX, y: boxY, width: boxW, height: boxH)

        ZStack {
            outerShape
                .fill(.clear)
                .frame(width: size.width, height: size.height)
                .miniPadToolbarGlass(outerShape, elevated: true, interactive: false)

            ZStack(alignment: .topLeading) {
                minimapBackdrop(innerSize: innerSize)
                    .frame(width: innerSize.width, height: innerSize.height)

                Path { path in
                    path.addRect(CGRect(origin: .zero, size: innerSize))
                    path.addRoundedRect(
                        in: viewportBox,
                        cornerSize: CGSize(width: boxRadius, height: boxRadius),
                        style: .continuous
                    )
                }
                .fill(Color.black.opacity(0.45), style: FillStyle(eoFill: true))
                .allowsHitTesting(false)

                RoundedRectangle(cornerRadius: boxRadius, style: .continuous)
                    .strokeBorder(.white, lineWidth: isDragging ? 2.1 : 1.75)
                    .shadow(color: .black.opacity(0.55), radius: 1.5)
                    .frame(width: viewportBox.width, height: viewportBox.height)
                    .position(x: viewportBox.midX, y: viewportBox.midY)
                    .allowsHitTesting(false)

                if let cursorNormalized {
                    Circle()
                        .fill(.white)
                        .overlay(Circle().stroke(.black.opacity(0.55), lineWidth: 0.6))
                        .frame(width: 4.5, height: 4.5)
                        .shadow(color: .black.opacity(0.55), radius: 1)
                        .position(
                            x: max(2, min(innerSize.width - 2, cursorNormalized.x * innerSize.width)),
                            y: max(2, min(innerSize.height - 2, cursorNormalized.y * innerSize.height))
                        )
                        .allowsHitTesting(false)
                }
            }
            .frame(width: innerSize.width, height: innerSize.height)
            .clipShape(innerShape)
            .overlay {
                innerShape
                    .strokeBorder(.black.opacity(0.35), lineWidth: 0.5)
                    .allowsHitTesting(false)
            }
        }
        .frame(width: size.width, height: size.height)
        .scaleEffect(isDragging ? 1.04 : 1.0)
        .animation(.spring(response: 0.22, dampingFraction: 0.78), value: isDragging)
        .contentShape(outerShape)
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    isDragging = true
                    let nx = max(0, min(1, (value.location.x - bezel) / max(1, innerSize.width)))
                    let ny = max(0, min(1, (value.location.y - bezel) / max(1, innerSize.height)))
                    onPanToNormalized(CGPoint(x: nx, y: ny))
                }
                .onEnded { _ in
                    isDragging = false
                }
        )
        .highPriorityGesture(
            TapGesture(count: 2)
                .onEnded {
                    MiniPadKeyboardFeedback.shared.play(.modifier)
                    onResetViewport()
                }
        )
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("桌面视图窗，拖动移动画面，双击重置缩放")
        .accessibilityIdentifier("miniPadViewportPreview")
    }

    @ViewBuilder
    private func minimapBackdrop(innerSize: CGSize) -> some View {
        if let thumbnail {
            Image(uiImage: thumbnail)
                .resizable()
                .scaledToFill()
        } else if let wallpaperJPEG, let image = UIImage(data: wallpaperJPEG) {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
        } else {
            ZStack(alignment: .top) {
                LinearGradient(
                    colors: [
                        Color(red: 0.14, green: 0.17, blue: 0.25),
                        Color(red: 0.08, green: 0.09, blue: 0.14)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                RadialGradient(
                    colors: [.white.opacity(0.08), .clear],
                    center: .center,
                    startRadius: 0,
                    endRadius: max(innerSize.width, innerSize.height) * 0.7
                )
                Rectangle()
                    .fill(.white.opacity(0.14))
                    .frame(height: 2.5)
            }
        }
    }
}

private struct MiniPadYoseiDockCapsule: View {
    let dockExpanded: Bool
    let dockApps: [MiniPadDockItem]
    let barHeight: CGFloat
    let innerHeight: CGFloat
    let gridFontSize: CGFloat
    let stackFrontSize: CGFloat
    let stackMidSize: CGFloat
    let stackBackSize: CGFloat
    let stackOffsets: (CGFloat, CGFloat)
    let expandedIconSize: CGFloat
    let expandedIconSpacing: CGFloat
    let buttonWidth: CGFloat
    let dividerHeight: CGFloat
    let onToggleDock: () -> Void
    let onSelectApp: (MiniPadDockItem) -> Void
    let onAllApps: () -> Void

    private var previewApps: [MiniPadDockItem] {
        Array(dockApps.prefix(3))
    }

    private var collapsedStackWidth: CGFloat {
        let count = previewApps.count
        if count >= 3 {
            return stackBackSize + stackOffsets.1
        }
        if count == 2 {
            return stackMidSize + stackOffsets.0
        }
        return stackFrontSize
    }

    var body: some View {
        Group {
            if !dockExpanded {
                Button {
                    MiniPadKeyboardFeedback.shared.play(.modifier)
                    onToggleDock()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "square.grid.3x2")
                            .font(.system(size: gridFontSize, weight: .semibold))
                            .foregroundStyle(.white)

                        collapsedCardStack
                    }
                    .padding(.horizontal, 10)
                    .frame(height: innerHeight)
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("展开 Dock")
                .accessibilityIdentifier("miniPadDockToggle")
            } else {
                HStack(spacing: 0) {
                    Button {
                        MiniPadKeyboardFeedback.shared.play(.modifier)
                        onToggleDock()
                    } label: {
                        Image(systemName: "square.grid.3x2")
                            .font(.system(size: gridFontSize, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: buttonWidth, height: innerHeight)
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("收起 Dock")
                    .accessibilityIdentifier("miniPadDockToggle")

                    if !dockApps.isEmpty {
                        HStack(spacing: expandedIconSpacing) {
                            ForEach(dockApps) { app in
                                Button {
                                    MiniPadKeyboardFeedback.shared.play(.modifier)
                                    onSelectApp(app)
                                } label: {
                                    MiniPadDockIconView(
                                        app: app,
                                        cornerRadius: max(5, expandedIconSize * 0.24),
                                        fallbackFontSize: max(10, expandedIconSize * 0.44)
                                    )
                                    .frame(width: expandedIconSize, height: expandedIconSize)
                                    .overlay(alignment: .bottom) {
                                        if app.isSelected {
                                            Circle()
                                                .fill(.white)
                                                .frame(width: 4, height: 4)
                                                .offset(y: 4)
                                        }
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(app.name)
                                .accessibilityIdentifier("miniPadDockApp-\(app.id)")
                            }
                        }
                        .padding(.leading, 2)
                        .padding(.trailing, 6)
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("miniPadDockApps")
                    }

                    MiniPadToolbarDivider(height: dividerHeight)

                    Button {
                        MiniPadKeyboardFeedback.shared.play(.modifier)
                        onAllApps()
                    } label: {
                        Image(systemName: "square.grid.3x3")
                            .font(.system(size: gridFontSize, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: buttonWidth, height: innerHeight)
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("全部应用")
                    .accessibilityIdentifier("miniPadAllApps")
                }
                .padding(.horizontal, 2)
            }
        }
        .padding(2)
        .frame(height: barHeight)
        .miniPadToolbarGlass(Capsule(), elevated: false, interactive: true)
        .animation(.spring(response: 0.30, dampingFraction: 0.84), value: dockExpanded)
    }

    @ViewBuilder
    private var collapsedCardStack: some View {
        let cards = previewApps
        if cards.isEmpty {
            RoundedRectangle(cornerRadius: max(4, stackFrontSize * 0.25), style: .continuous)
                .fill(.white.opacity(0.18))
                .overlay {
                    Image(systemName: "macwindow")
                        .font(.system(size: max(9, stackFrontSize * 0.45), weight: .medium))
                        .foregroundStyle(.white.opacity(0.85))
                }
                .frame(width: stackFrontSize, height: stackFrontSize)
        } else {
            ZStack(alignment: .leading) {
                if cards.count >= 3 {
                    stackedCard(cards[2], size: stackBackSize, opacity: 0.80)
                        .offset(x: stackOffsets.1)
                        .zIndex(1)
                }
                if cards.count >= 2 {
                    stackedCard(cards[1], size: stackMidSize, opacity: 0.90)
                        .offset(x: stackOffsets.0)
                        .zIndex(2)
                }
                stackedCard(cards[0], size: stackFrontSize, opacity: 1.0)
                    .zIndex(3)
            }
            .frame(width: collapsedStackWidth, height: stackFrontSize, alignment: .leading)
        }
    }

    private func stackedCard(_ app: MiniPadDockItem, size: CGFloat, opacity: Double) -> some View {
        let radius = max(4, size * 0.25)
        return MiniPadDockIconView(
            app: app,
            cornerRadius: radius,
            fallbackFontSize: max(9, size * 0.46)
        )
        .frame(width: size, height: size)
        .opacity(opacity)
        .overlay {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(.white.opacity(0.24), lineWidth: 0.5)
        }
        .shadow(color: .black.opacity(0.36), radius: 2.5, x: 1.5, y: 0.5)
    }
}

/// Two-layer Yosei-inspired Liquid Glass bottom toolbar:
/// lower Z-layer scrollable Dock + shortcut strip with smooth right-edge fade,
/// upper Z-layer permanently pinned mode toggle, collapse button, and desktop minimap.
struct MiniPadBottomToolbar: View {
    let dockExpanded: Bool
    let trackpad: Bool
    let stickyModifiers: MiniPadStickyModifiers
    let dockApps: [MiniPadDockItem]
    var compact: Bool = false
    var sourceAspect: CGFloat? = nil
    var visibleNormalizedRect: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1)
    var cursorNormalized: CGPoint? = nil
    var minimapImage: UIImage? = nil
    var wallpaperJPEG: Data? = nil
    let onToggleDock: () -> Void
    let onSelectApp: (MiniPadDockItem) -> Void
    let onAllApps: () -> Void
    let onKey: (String, [String]) -> Void
    let onStickyTap: (String) -> Void
    let onStickyLock: (String) -> Void
    let onToggleTrackpad: (Bool) -> Void
    let onCollapse: () -> Void
    var onPanToNormalized: (CGPoint) -> Void = { _ in }
    var onResetViewport: () -> Void = {}

    var body: some View {
        MiniPadYoseiTwoLayerToolbar(
            dockExpanded: dockExpanded,
            trackpad: trackpad,
            stickyModifiers: stickyModifiers,
            dockApps: dockApps,
            compact: compact,
            isOuter: false,
            sourceAspect: sourceAspect,
            visibleNormalizedRect: visibleNormalizedRect,
            cursorNormalized: cursorNormalized,
            minimapImage: minimapImage,
            wallpaperJPEG: wallpaperJPEG,
            onToggleDock: onToggleDock,
            onSelectApp: onSelectApp,
            onAllApps: onAllApps,
            onKey: onKey,
            onStickyTap: onStickyTap,
            onStickyLock: onStickyLock,
            onToggleTrackpad: onToggleTrackpad,
            onCollapse: onCollapse,
            onPanToNormalized: onPanToNormalized,
            onResetViewport: onResetViewport
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("miniPadBottomToolbar")
    }
}

/// Compact 36 pt two-layer Yosei-inspired bottom toolbar for Duo outer display forms.
struct MiniPadOuterBottomToolbar: View {
    let dockExpanded: Bool
    let trackpad: Bool
    let stickyModifiers: MiniPadStickyModifiers
    let dockApps: [MiniPadDockItem]
    var sourceAspect: CGFloat? = nil
    var visibleNormalizedRect: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1)
    var cursorNormalized: CGPoint? = nil
    var minimapImage: UIImage? = nil
    var wallpaperJPEG: Data? = nil
    let onToggleDock: () -> Void
    let onSelectApp: (MiniPadDockItem) -> Void
    let onAllApps: () -> Void
    let onKey: (String, [String]) -> Void
    let onStickyTap: (String) -> Void
    let onStickyLock: (String) -> Void
    let onToggleTrackpad: (Bool) -> Void
    let onCollapse: () -> Void
    var onPanToNormalized: (CGPoint) -> Void = { _ in }
    var onResetViewport: () -> Void = {}

    var body: some View {
        MiniPadYoseiTwoLayerToolbar(
            dockExpanded: dockExpanded,
            trackpad: trackpad,
            stickyModifiers: stickyModifiers,
            dockApps: dockApps,
            compact: true,
            isOuter: true,
            sourceAspect: sourceAspect,
            visibleNormalizedRect: visibleNormalizedRect,
            cursorNormalized: cursorNormalized,
            minimapImage: minimapImage,
            wallpaperJPEG: wallpaperJPEG,
            onToggleDock: onToggleDock,
            onSelectApp: onSelectApp,
            onAllApps: onAllApps,
            onKey: onKey,
            onStickyTap: onStickyTap,
            onStickyLock: onStickyLock,
            onToggleTrackpad: onToggleTrackpad,
            onCollapse: onCollapse,
            onPanToNormalized: onPanToNormalized,
            onResetViewport: onResetViewport
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("miniPadOuterBottomToolbar")
    }
}

private struct MiniPadYoseiTwoLayerToolbar: View {
    let dockExpanded: Bool
    let trackpad: Bool
    let stickyModifiers: MiniPadStickyModifiers
    let dockApps: [MiniPadDockItem]
    let compact: Bool
    let isOuter: Bool
    let sourceAspect: CGFloat?
    let visibleNormalizedRect: CGRect
    let cursorNormalized: CGPoint?
    let minimapImage: UIImage?
    let wallpaperJPEG: Data?
    let onToggleDock: () -> Void
    let onSelectApp: (MiniPadDockItem) -> Void
    let onAllApps: () -> Void
    let onKey: (String, [String]) -> Void
    let onStickyTap: (String) -> Void
    let onStickyLock: (String) -> Void
    let onToggleTrackpad: (Bool) -> Void
    let onCollapse: () -> Void
    let onPanToNormalized: (CGPoint) -> Void
    let onResetViewport: () -> Void

    private var barHeight: CGFloat { isOuter ? 36 : 44 }
    private var innerHeight: CGFloat { barHeight - 4 }
    private var circleSize: CGFloat { barHeight }
    private var rightGap: CGFloat { isOuter ? 5 : 6 }
    private var previewGap: CGFloat { isOuter ? 6 : 8 }
    private var fadeWidth: CGFloat { isOuter ? 24 : 34 }
    private var capsuleSpacing: CGFloat { isOuter ? 5 : (compact ? 6 : 8) }
    private var escWidth: CGFloat { isOuter ? 40 : (compact ? 46 : 50) }
    private var switcherWidth: CGFloat { isOuter ? 35 : (compact ? 42 : 44) }
    private var modifierWidth: CGFloat { isOuter ? 26 : (compact ? 34 : 38) }
    private var arrowWidth: CGFloat { isOuter ? 25 : (compact ? 32 : 36) }
    private var quickWideWidth: CGFloat { isOuter ? 30 : (compact ? 34 : 40) }
    private var quickNarrowWidth: CGFloat { isOuter ? 22 : (compact ? 26 : 32) }
    private var keyFontSize: CGFloat { isOuter ? 12.5 : (compact ? 14 : 15) }
    private var symbolFontSize: CGFloat { isOuter ? 13.5 : (compact ? 16.5 : 17.5) }
    private var rightIconFontSize: CGFloat { isOuter ? 15 : 18.5 }

    var body: some View {
        let minimapWidth = MiniPadMinimapMath.previewWidth(
            forHeight: barHeight,
            sourceAspect: sourceAspect,
            minWidth: isOuter ? 32 : 38,
            maxWidth: isOuter ? 42 : 52
        )
        let pinnedRightWidth = circleSize * 2 + rightGap + previewGap + minimapWidth

        GeometryReader { proxy in
            let totalWidth = max(pinnedRightWidth + 40, proxy.size.width)
            let opaqueEnd = max(0, min(1, (totalWidth - pinnedRightWidth - fadeWidth) / totalWidth))
            let transparentStart = max(opaqueEnd, min(1, (totalWidth - pinnedRightWidth + 2) / totalWidth))
            let span = max(0, transparentStart - opaqueEnd)

            ZStack(alignment: .trailing) {
                // Lower Z-layer: horizontally scrollable left capsules masked with an eased fade curve
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: capsuleSpacing) {
                        // 1. Esc capsule
                        Button {
                            MiniPadKeyboardFeedback.shared.play(.modifier)
                            onKey("escape", [])
                        } label: {
                            Text("esc")
                                .font(.system(size: isOuter ? 13 : (compact ? 15.5 : 16.5), weight: .semibold, design: .rounded))
                                .foregroundStyle(.white)
                                .frame(width: escWidth, height: innerHeight)
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .padding(2)
                        .frame(height: barHeight)
                        .miniPadToolbarGlass(Capsule(), elevated: false, interactive: true, lighter: isOuter)
                        .accessibilityLabel("退出")
                        .accessibilityIdentifier("miniPadShortcut-Escape")

                        // 2. Yosei Dock capsule
                        MiniPadYoseiDockCapsule(
                            dockExpanded: dockExpanded,
                            dockApps: dockApps,
                            barHeight: barHeight,
                            innerHeight: innerHeight,
                            gridFontSize: isOuter ? 13.5 : 16.5,
                            stackFrontSize: isOuter ? 20 : 27,
                            stackMidSize: isOuter ? 18 : 25,
                            stackBackSize: isOuter ? 16 : 23,
                            stackOffsets: isOuter ? (4.5, 8) : (6, 11),
                            expandedIconSize: isOuter ? 24 : 29,
                            expandedIconSpacing: isOuter ? 6 : 8,
                            buttonWidth: isOuter ? 28 : 34,
                            dividerHeight: isOuter ? 18 : 22,
                            onToggleDock: onToggleDock,
                            onSelectApp: onSelectApp,
                            onAllApps: onAllApps
                        )

                        // 3. Window / Desktop Switcher capsule
                        Button {
                            MiniPadKeyboardFeedback.shared.play(.modifier)
                            onAllApps()
                        } label: {
                            Image(systemName: "macwindow")
                                .font(.system(size: symbolFontSize, weight: .medium))
                                .foregroundStyle(.white)
                                .frame(width: switcherWidth, height: innerHeight)
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .padding(2)
                        .frame(height: barHeight)
                        .miniPadToolbarGlass(Capsule(), elevated: false, interactive: true, lighter: isOuter)
                        .accessibilityLabel("切换窗口或桌面")
                        .accessibilityIdentifier("miniPadWindowSwitcher")

                        // 4. Modifiers capsule (Tab, Ctrl, Opt, Shift, Cmd)
                        HStack(spacing: 0) {
                            toolbarKey("", icon: "arrow.right.to.line", id: "Tab", label: "Tab", width: modifierWidth) { onKey("tab", []) }
                            stickyKey(icon: "control", modifier: "ctrl", id: "Control", label: "Control 修饰键")
                            stickyKey(icon: "option", modifier: "opt", id: "Option", label: "Option 修饰键")
                            stickyKey(icon: "shift", modifier: "shift", id: "Shift", label: "Shift 修饰键")
                            stickyKey(icon: "command", modifier: "cmd", id: "Command", label: "Command 修饰键")
                        }
                        .padding(2)
                        .frame(height: barHeight)
                        .miniPadToolbarGlass(Capsule(), elevated: false, interactive: true, lighter: isOuter)

                        // 5. Four-way arrows capsule
                        HStack(spacing: 0) {
                            toolbarKey("", icon: "arrow.left", id: "ArrowLeft", label: "左", width: arrowWidth) { onKey("left", []) }
                            toolbarKey("", icon: "arrow.up", id: "ArrowUp", label: "上", width: arrowWidth) { onKey("up", []) }
                            toolbarKey("", icon: "arrow.down", id: "ArrowDown", label: "下", width: arrowWidth) { onKey("down", []) }
                            toolbarKey("", icon: "arrow.right", id: "ArrowRight", label: "右", width: arrowWidth) { onKey("right", []) }
                        }
                        .padding(2)
                        .frame(height: barHeight)
                        .miniPadToolbarGlass(Capsule(), elevated: false, interactive: true, lighter: isOuter)

                        // 6. Quick Actions & Coding Shortcuts capsule
                        let cmdComboWidth: CGFloat = isOuter ? 34 : (compact ? 40 : 44)
                        HStack(spacing: 0) {
                            toolbarKey("", icon: "arrow.uturn.backward", id: "Undo", label: "撤销", width: quickWideWidth) { onKey("z", ["cmd"]) }
                            toolbarKey("⌘C", id: "Copy", label: "复制", width: cmdComboWidth) { onKey("c", ["cmd"]) }
                            toolbarKey("⌘V", id: "Paste", label: "粘贴", width: cmdComboWidth) { onKey("v", ["cmd"]) }
                            MiniPadToolbarDivider(height: isOuter ? 18 : 22)
                            toolbarKey("⇧⇥", id: "ShiftTab", label: "切换模式", width: quickWideWidth) { onKey("tab", ["shift"]) }
                            MiniPadToolbarDivider(height: isOuter ? 18 : 22)
                            toolbarKey("/", id: "Slash", label: "斜杠", width: quickNarrowWidth) { onKey("/", []) }
                            toolbarKey("@", id: "At", label: "艾特", width: quickNarrowWidth) { onKey("2", ["shift"]) }
                            toolbarKey("⇧↵", id: "ShiftReturn", label: "换行", width: quickWideWidth) { onKey("return", ["shift"]) }
                            toolbarKey("", icon: "return.left", id: "Return", label: "回车", width: quickWideWidth) { onKey("return", []) }
                        }
                        .padding(2)
                        .frame(height: barHeight)
                        .miniPadToolbarGlass(Capsule(), elevated: false, interactive: true, lighter: isOuter)
                    }
                    .padding(.trailing, pinnedRightWidth + fadeWidth + 10)
                }
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                .frame(width: totalWidth, height: barHeight, alignment: .leading)
                .mask {
                    LinearGradient(
                        stops: [
                            .init(color: .black, location: 0),
                            .init(color: .black, location: opaqueEnd),
                            .init(color: .black.opacity(0.78), location: opaqueEnd + span * 0.35),
                            .init(color: .black.opacity(0.34), location: opaqueEnd + span * 0.68),
                            .init(color: .black.opacity(0.08), location: opaqueEnd + span * 0.90),
                            .init(color: .clear, location: transparentStart),
                            .init(color: .clear, location: 1)
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                }
                .zIndex(0)

                // Soft Z-layer depth feather behind pinned right controls
                LinearGradient(
                    colors: [.clear, Color(red: 0.08, green: 0.09, blue: 0.12).opacity(0.36)],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .frame(width: pinnedRightWidth + 16, height: barHeight)
                .allowsHitTesting(false)
                .zIndex(0.5)

                // Upper Z-layer: permanently pinned right circular controls + live viewport minimap
                HStack(spacing: 0) {
                    Button {
                        MiniPadKeyboardFeedback.shared.play(.modifier)
                        onToggleTrackpad(!trackpad)
                    } label: {
                        Image(systemName: trackpad ? "keyboard" : "rectangle.split.2x1")
                            .font(.system(size: rightIconFontSize, weight: .medium))
                            .foregroundStyle(trackpad ? Color(red: 0.839, green: 0.922, blue: 1.0) : .white)
                            .frame(width: circleSize, height: circleSize)
                            .background {
                                if trackpad {
                                    Circle()
                                        .fill(Color(red: 0.435, green: 0.706, blue: 1.0).opacity(0.24))
                                        .overlay(
                                            Circle()
                                                .strokeBorder(Color(red: 0.435, green: 0.706, blue: 1.0).opacity(0.65), lineWidth: 0.8)
                                        )
                                }
                            }
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .miniPadToolbarGlass(Circle(), elevated: true, interactive: true, lighter: isOuter)
                    .accessibilityLabel(trackpad ? "切换到键盘" : "切换到触控板")
                    .accessibilityIdentifier("miniPadInputMode")

                    Spacer().frame(width: rightGap)

                    Button {
                        MiniPadKeyboardFeedback.shared.play(.modifier)
                        onCollapse()
                    } label: {
                        Image(systemName: "keyboard.chevron.compact.down")
                            .font(.system(size: rightIconFontSize, weight: .medium))
                            .foregroundStyle(.white)
                            .frame(width: circleSize, height: circleSize)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .miniPadToolbarGlass(Circle(), elevated: true, interactive: true, lighter: isOuter)
                    .accessibilityLabel("收起键盘面板")
                    .accessibilityIdentifier("miniPadCollapsePanel")

                    Spacer().frame(width: previewGap)

                    MiniPadViewportMinimap(
                        thumbnail: minimapImage,
                        wallpaperJPEG: wallpaperJPEG,
                        visibleRect: visibleNormalizedRect,
                        cursorNormalized: cursorNormalized,
                        size: CGSize(width: minimapWidth, height: barHeight),
                        cornerRadius: isOuter ? 8 : 10,
                        onPanToNormalized: onPanToNormalized,
                        onResetViewport: onResetViewport
                    )
                }
                .frame(width: pinnedRightWidth, height: barHeight, alignment: .trailing)
                .background(Color.black.opacity(0.001))
                .zIndex(1)
            }
            .frame(width: totalWidth, height: barHeight)
        }
        .frame(height: barHeight)
    }

    private func toolbarKey(_ title: String, icon: String? = nil, id: String, label: String, width: CGFloat, action: @escaping () -> Void) -> some View {
        Button {
            MiniPadKeyboardFeedback.shared.play(.modifier)
            action()
        } label: {
            Group {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: symbolFontSize, weight: .medium))
                } else {
                    Text(verbatim: title)
                        .font(.system(size: keyFontSize, weight: .medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
            }
            .foregroundStyle(.white)
            .frame(width: width, height: innerHeight)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityIdentifier("miniPadShortcut-\(id)")
    }

    private func stickyKey(icon: String, modifier: String, id: String, label: String) -> some View {
        let state = stickyModifiers.state(for: modifier)
        let active = state != .off
        return Button {
            MiniPadKeyboardFeedback.shared.play(.modifier)
            onStickyTap(modifier)
        } label: {
            Image(systemName: icon)
                .font(.system(size: symbolFontSize, weight: .medium))
                .foregroundStyle(active ? Color(red: 0.839, green: 0.922, blue: 1.0) : .white)
                .frame(width: modifierWidth, height: innerHeight)
                .background {
                    if active {
                        Capsule()
                            .fill(Color(red: 0.435, green: 0.706, blue: 1.0).opacity(0.28))
                            .overlay(
                                Capsule()
                                    .strokeBorder(Color(red: 0.435, green: 0.706, blue: 1.0).opacity(0.60), lineWidth: 0.6)
                            )
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.45)
                .onEnded { _ in onStickyLock(modifier) }
        )
        .accessibilityLabel(label)
        .accessibilityIdentifier("miniPadShortcut-\(id)")
    }
}

struct MiniPadKeyboard: View {
    var onKey: (String, [String]) -> Void
    var onText: (String) -> Void
    var onSystemInput: () -> Void
    var onDictate: () -> Void
    var onSwitchInputSource: () -> Void = {}
    var voiceActive: Bool = false
    var voiceLevel: Double = 0

    private enum Layer { case letters, numbers, symbols }
    private enum Shift { case off, once, locked }
    @State private var layer = Layer.letters
    @State private var shift = Shift.off
    @State private var lastShift: TimeInterval?

    private var rows: [[Character]] {
        switch layer {
        case .letters: return [Array("qwertyuiop"), Array("asdfghjkl"), Array("zxcvbnm")]
        case .numbers: return [Array("1234567890"), Array("-/:;()$&@"), Array(".,?!'\"#")]
        case .symbols: return [Array("[]{}#%^*+="), Array("_\\|~<>€£¥"), Array(".,?!'`•")]
        }
    }

    var body: some View {
        GeometryReader { proxy in
            // Key locations are fractions of the reference keyboard after excluding its accessory and Dock rows.
            let sx = proxy.size.width / 669
            let sy = proxy.size.height / 242
            let scale = min(sx, sy)
            ZStack(alignment: .topLeading) {
                ForEach(0..<3, id: \.self) { row in
                    ForEach(Array(rows[row].enumerated()), id: \.offset) { column, character in
                        let letter = String(character)
                        let title = layer == .letters && shift != .off ? letter.uppercased() : letter
                        let start: CGFloat = [18, 50, 114.3][row]
                        cap(title, id: letter, size: 27, width: 55, x: start + CGFloat(column) * 64.2,
                            y: [0, 63.7, 127.7][row], sx: sx, sy: sy, scale: scale, kind: .standard) {
                            type(letter, displayed: title)
                        }
                    }
                }
                cap(layer == .numbers ? "#+=" : "123", icon: layer == .letters ? shiftIcon : nil,
                    id: layer == .letters ? "Shift" : "Symbols", size: 21, width: 74.3,
                    x: 18, y: 127.7, sx: sx, sy: sy, scale: scale, kind: .function) { toggleShift() }
                cap("Delete", icon: "delete.left", id: "Delete", size: 22, width: 74.3,
                    x: 576.7, y: 127.7, sx: sx, sy: sy, scale: scale, kind: .function,
                    feedbackKind: .delete) { onKey("backspace", []) }
                cap(layer == .letters ? "123" : "ABC", id: "Layout", size: 20, width: 81,
                    x: 18, y: 191.3, sx: sx, sy: sy, scale: scale, kind: .function) {
                    layer = layer == .letters ? .numbers : .letters
                    shift = .off
                    lastShift = nil
                }
                MiniPadGlobeKey(
                    size: 22 * scale,
                    width: 51 * sx,
                    height: 49.5 * sy,
                    radius: 12 * scale,
                    onTap: onSwitchInputSource,
                    onLongPress: onSystemInput
                )
                .position(x: (108 + 51.0 / 2) * sx, y: (191.3 + 24.75) * sy)
                cap("", id: "Space", size: 20, width: 333, x: 168, y: 191.3,
                    sx: sx, sy: sy, scale: scale, kind: .standard) { onKey(" ", []) }
                cap(voiceActive ? "停止电脑语音输入" : "电脑语音输入",
                    icon: voiceActive ? "mic.fill" : "mic",
                    id: "Dictate",
                    size: 22,
                    width: 51,
                    x: 510,
                    y: 191.3,
                    sx: sx,
                    sy: sy,
                    scale: scale,
                    kind: voiceActive ? .voiceActive : .function,
                    accessibilityLabel: voiceActive ? "停止电脑语音输入" : "电脑语音输入",
                    voiceGlowLevel: voiceActive ? voiceLevel : nil,
                    action: onDictate)
                cap("Return", icon: "return.left", id: "Return", size: 22, width: 81, x: 570,
                    y: 191.3, sx: sx, sy: sy, scale: scale, kind: .primary) { onKey("return", []) }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("miniPadKeyboard")
    }

    private func cap(_ title: String, icon: String? = nil, id: String, size: CGFloat, width: CGFloat,
                     x: CGFloat, y: CGFloat, sx: CGFloat, sy: CGFloat, scale: CGFloat,
                     kind: MiniPadKeyStyle.Kind = .standard,
                     feedbackKind: MiniPadKeyboardFeedback.KeyKind? = nil,
                     accessibilityLabel: String? = nil,
                     voiceGlowLevel: Double? = nil,
                     action: @escaping () -> Void) -> some View {
        let resolvedFeedback = feedbackKind ?? (kind == .standard ? .character : .modifier)
        return Button(title, action: action)
            .buttonStyle(MiniPadKeyStyle(icon: icon, title: title, fontSize: size * scale, capHeight: 49.5 * sy,
                radius: 12 * scale, kind: kind, showsLanguage: id == "Space", feedbackKind: resolvedFeedback))
            .frame(width: width * sx, height: 49.5 * sy)
            .overlay {
                if let voiceGlowLevel {
                    RoundedRectangle(cornerRadius: 12 * scale, style: .continuous)
                        .strokeBorder(Color.red.opacity(0.45 + 0.45 * min(1, max(0, voiceGlowLevel))), lineWidth: 1.5)
                        .allowsHitTesting(false)
                }
            }
            .position(x: (x + width / 2) * sx, y: (y + 24.75) * sy)
            .accessibilityLabel(accessibilityLabel ?? (icon == nil && !title.isEmpty ? title : id))
            .accessibilityIdentifier("miniPadKey-\(id)")
    }

    private var shiftIcon: String {
        switch shift {
        case .off: return "shift"
        case .once: return "shift.fill"
        case .locked: return "capslock.fill"
        }
    }

    private func toggleShift() {
        if layer != .letters { layer = layer == .numbers ? .symbols : .numbers; return }
        let now = ProcessInfo.processInfo.systemUptime
        if shift == .once, let lastShift, now - lastShift < 0.4 {
            shift = .locked
        } else {
            shift = shift == .off ? .once : .off
        }
        lastShift = now
    }

    private func type(_ key: String, displayed: String) {
        lastShift = nil
        if layer == .letters {
            onKey(key, shift == .off ? [] : ["shift"])
            if shift == .once { shift = .off }
        } else if let base = Self.shiftedKeys[key] {
            onKey(base, ["shift"])
        } else if key.first?.isASCII == true {
            onKey(key, [])
        } else {
            onText(displayed)
        }
    }

    private static let shiftedKeys = Dictionary(uniqueKeysWithValues:
        zip("~!@#$%^&*()_+{}|:\"<>?", "`1234567890-=[]\\;',./").map { (String($0), String($1)) })
}
#endif
