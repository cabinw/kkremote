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
        }
    }

    private var topHighlightOpacity: Double {
        switch kind {
        case .standard: return 0.35
        case .function: return 0.22
        case .primary: return 0.50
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
        [Shortcut("Escape", "Esc", 44, "escape"), Shortcut("Interrupt", "⌃C", 44, "c", ["ctrl"])]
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

struct MiniPadToolbarHandleBar: View {
    let expanded: Bool
    let hasActiveState: Bool
    var pillWidth: CGFloat = 108
    var pillHeight: CGFloat = 6
    let onToggle: () -> Void
    var onSetExpanded: ((Bool) -> Void)? = nil

    private var sheenColor: Color {
        if !expanded && hasActiveState {
            return Color(red: 0.55, green: 0.78, blue: 1.0).opacity(0.85)
        }
        return .white.opacity(expanded ? 0.72 : 0.56)
    }

    var body: some View {
        Button(action: onToggle) {
            ZStack {
                Color.clear
                Capsule(style: .continuous)
                    .fill(Color(red: 0.08, green: 0.09, blue: 0.12).opacity(0.45))
                    .overlay {
                        Capsule(style: .continuous)
                            .fill(sheenColor)
                    }
                    .overlay {
                        Capsule(style: .continuous)
                            .strokeBorder(.white.opacity(0.42), lineWidth: 0.5)
                    }
                    .frame(width: pillWidth, height: pillHeight)
                    .shadow(color: .black.opacity(0.45), radius: 4, y: 1)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .highPriorityGesture(
            DragGesture(minimumDistance: 10)
                .onEnded { value in
                    if value.translation.height < -12 {
                        onSetExpanded?(true)
                    } else if value.translation.height > 12 {
                        onSetExpanded?(false)
                    }
                }
        )
        .accessibilityLabel(expanded ? "收起工具栏" : "展开工具栏")
        .accessibilityIdentifier("miniPadToolbarToggle")
    }
}

struct MiniPadFloatingToolbar: View {
    let trackpad: Bool
    let stickyModifiers: MiniPadStickyModifiers
    let dockApps: [MiniPadDockItem]
    var showsDockCapsule: Bool = true
    var compact: Bool = false
    var defaultArrowDirection: MiniPadArrowDirection = .right
    let onKey: (String, [String]) -> Void
    let onStickyTap: (String) -> Void
    let onStickyLock: (String) -> Void
    let onSelectApp: (MiniPadDockItem) -> Void
    let onAllApps: () -> Void
    let onToggleTrackpad: (Bool) -> Void
    let onCollapse: () -> Void
    let onMore: () -> Void
    var onArrowFlowerChange: (MiniPadArrowFlowerState?) -> Void = { _ in }
    var accessibilityID: String = "miniPadFloatingToolbar"

    private var escWidth: CGFloat { compact ? 44 : 56 }
    private var wideKeyWidth: CGFloat { compact ? 38 : 44 }
    private var narrowKeyWidth: CGFloat { compact ? 34 : 38 }
    private var arrowWidth: CGFloat { compact ? 36 : 38 }
    private var stickyWidth: CGFloat { compact ? 34 : 40 }
    private var modeSegmentWidth: CGFloat { compact ? 40 : 42 }
    private var actionButtonWidth: CGFloat { 36 }
    private var keyFontSize: CGFloat { compact ? 14 : 15 }

    var body: some View {
        MiniPadGlassContainer(spacing: compact ? 7 : 10) {
            // 1. esc capsule
            Button {
                MiniPadKeyboardFeedback.shared.play(.modifier)
                onKey("escape", [])
            } label: {
                Text("esc")
                    .font(.system(size: keyFontSize, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: escWidth, height: 40)
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .padding(2)
            .frame(height: 44)
            .miniPadGlass(Capsule(), interactive: true)
            .accessibilityLabel("退出")
            .accessibilityIdentifier("miniPadShortcut-Escape")

            // 2. Dock capsule (landscape only)
            if showsDockCapsule {
                HStack(spacing: 0) {
                    Button(action: onAllApps) {
                        Image(systemName: "square.grid.3x3")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(.white)
                            .frame(width: 36, height: 40)
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("全部应用")
                    .accessibilityIdentifier("miniPadAllApps")

                    if !dockApps.isEmpty {
                        HStack(spacing: 5) {
                            ForEach(Array(dockApps.prefix(6))) { app in
                                Button {
                                    onSelectApp(app)
                                } label: {
                                    dockIconView(app)
                                        .frame(width: 26, height: 26)
                                        .overlay(alignment: .bottom) {
                                            if app.isSelected {
                                                Circle()
                                                    .fill(.white)
                                                    .frame(width: 4, height: 4)
                                                    .offset(y: 4)
                                            }
                                        }
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(app.name)
                            }
                        }
                        .padding(.leading, 2)
                        .padding(.trailing, 6)
                    }
                }
                .padding(2)
                .frame(height: 44)
                .miniPadGlass(Capsule(), interactive: true)
            }

            // 3. Vibe capsule
            HStack(spacing: 0) {
                toolbarKey("⇧⇥", id: "ShiftTab", label: "切换模式", width: wideKeyWidth) { onKey("tab", ["shift"]) }
                toolbarKey("⌃C", id: "Interrupt", label: "中断", width: wideKeyWidth) { onKey("c", ["ctrl"]) }
                capsuleDivider
                toolbarKey("/", id: "Slash", label: "斜杠", width: narrowKeyWidth) { onKey("/", []) }
                toolbarKey("@", id: "At", label: "艾特", width: narrowKeyWidth) { onKey("2", ["shift"]) }
                toolbarKey("⇧↵", id: "ShiftReturn", label: "换行", width: wideKeyWidth) { onKey("return", ["shift"]) }
                capsuleDivider
                MiniPadArrowButton(
                    defaultDirection: defaultArrowDirection,
                    width: arrowWidth,
                    height: 40,
                    isCompact: compact,
                    onSend: {
                        MiniPadKeyboardFeedback.shared.play(.modifier)
                        onKey($0.keyName, [])
                    },
                    onFlowerChange: onArrowFlowerChange
                )
            }
            .padding(2)
            .frame(height: 44)
            .miniPadGlass(Capsule(), interactive: true)

            Spacer(minLength: 0)

            // 4. Sticky modifiers capsule
            HStack(spacing: 0) {
                stickyKey("⌃", modifier: "ctrl", id: "Control", label: "Control 修饰键")
                stickyKey("⌥", modifier: "opt", id: "Option", label: "Option 修饰键")
                stickyKey("⌘", modifier: "cmd", id: "Command", label: "Command 修饰键")
            }
            .padding(2)
            .frame(height: 44)
            .miniPadGlass(Capsule(), interactive: true)

            // 5. Keyboard / Trackpad toggle capsule
            Button {
                onToggleTrackpad(!trackpad)
            } label: {
                HStack(spacing: 0) {
                    Image(systemName: "keyboard")
                        .font(.system(size: compact ? 14 : 16, weight: .medium))
                        .foregroundStyle(trackpad ? .white : .black)
                        .frame(width: modeSegmentWidth, height: 40)
                        .background {
                            if !trackpad {
                                Capsule().fill(.white.opacity(0.85))
                            }
                        }
                    Image(systemName: "rectangle.split.2x1")
                        .font(.system(size: compact ? 14 : 16, weight: .medium))
                        .foregroundStyle(trackpad ? .black : .white)
                        .frame(width: modeSegmentWidth, height: 40)
                        .background {
                            if trackpad {
                                Capsule().fill(.white.opacity(0.85))
                            }
                        }
                }
            }
            .buttonStyle(.plain)
            .padding(2)
            .frame(height: 44)
            .miniPadGlass(Capsule(), interactive: true)
            .accessibilityLabel(trackpad ? "切换到键盘" : "切换到触控板")
            .accessibilityIdentifier("miniPadInputMode")

            // 6. Collapse + More capsule
            HStack(spacing: 0) {
                Button(action: onCollapse) {
                    Image(systemName: "chevron.down")
                        .font(.system(size: compact ? 14 : 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: actionButtonWidth, height: 40)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("收起键盘面板")
                .accessibilityIdentifier("miniPadCollapsePanel")

                capsuleDivider

                Button(action: onMore) {
                    Image(systemName: "ellipsis")
                        .font(.system(size: compact ? 15 : 16, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: actionButtonWidth, height: 40)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("会话与更多")
                .accessibilityIdentifier("miniPadMore")
            }
            .padding(2)
            .frame(height: 44)
            .miniPadGlass(Capsule(), interactive: true)
        }
        .frame(height: 44)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(accessibilityID)
    }

    private func toolbarKey(_ title: String, id: String, label: String, width: CGFloat, action: @escaping () -> Void) -> some View {
        Button {
            MiniPadKeyboardFeedback.shared.play(.modifier)
            action()
        } label: {
            Text(verbatim: title)
                .font(.system(size: keyFontSize, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: width, height: 40)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityIdentifier("miniPadShortcut-\(id)")
    }

    private func stickyKey(_ title: String, modifier: String, id: String, label: String) -> some View {
        let state = stickyModifiers.state(for: modifier)
        let active = state != .off
        return Button {
            MiniPadKeyboardFeedback.shared.play(.modifier)
            onStickyTap(modifier)
        } label: {
            Text(verbatim: title)
                .font(.system(size: keyFontSize, weight: .medium))
                .foregroundStyle(active ? Color(red: 0.839, green: 0.922, blue: 1.0) : .white)
                .frame(width: stickyWidth, height: 40)
                .background {
                    if active {
                        Capsule()
                            .fill(Color(red: 0.435, green: 0.706, blue: 1.0).opacity(0.25))
                            .overlay(Capsule().strokeBorder(Color(red: 0.435, green: 0.706, blue: 1.0).opacity(0.50), lineWidth: 0.5))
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

    private var capsuleDivider: some View {
        Rectangle()
            .fill(.white.opacity(0.25))
            .frame(width: 0.5, height: 22)
            .padding(.horizontal, 2)
    }

    @ViewBuilder
    private func dockIconView(_ app: MiniPadDockItem) -> some View {
        if let data = app.iconData, let image = UIImage(data: data) {
            Image(uiImage: image.withRenderingMode(.alwaysOriginal))
                .resizable()
                .scaledToFit()
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(.white.opacity(0.18))
                Text(verbatim: String(app.name.prefix(1)))
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white)
            }
        }
    }
}

struct MiniPadLandscapeToolbar: View {
    let trackpad: Bool
    let stickyModifiers: MiniPadStickyModifiers
    let dockApps: [MiniPadDockItem]
    var defaultArrowDirection: MiniPadArrowDirection = .right
    let onKey: (String, [String]) -> Void
    let onStickyTap: (String) -> Void
    let onStickyLock: (String) -> Void
    let onSelectApp: (MiniPadDockItem) -> Void
    let onAllApps: () -> Void
    let onToggleTrackpad: (Bool) -> Void
    var onCollapse: () -> Void = {}
    let onMore: () -> Void
    var onArrowFlowerChange: (MiniPadArrowFlowerState?) -> Void = { _ in }

    var body: some View {
        MiniPadFloatingToolbar(
            trackpad: trackpad,
            stickyModifiers: stickyModifiers,
            dockApps: dockApps,
            showsDockCapsule: true,
            compact: false,
            defaultArrowDirection: defaultArrowDirection,
            onKey: onKey,
            onStickyTap: onStickyTap,
            onStickyLock: onStickyLock,
            onSelectApp: onSelectApp,
            onAllApps: onAllApps,
            onToggleTrackpad: onToggleTrackpad,
            onCollapse: onCollapse,
            onMore: onMore,
            onArrowFlowerChange: onArrowFlowerChange,
            accessibilityID: "miniPadLandscapeToolbar"
        )
    }
}

struct MiniPadOuterCompactStrip: View {
    let trackpad: Bool
    let stickyModifiers: MiniPadStickyModifiers
    var defaultArrowDirection: MiniPadArrowDirection = .right
    let onKey: (String, [String]) -> Void
    let onStickyTap: (String) -> Void
    let onStickyLock: (String) -> Void
    let onToggleTrackpad: (Bool) -> Void
    let onCollapse: () -> Void
    var onArrowFlowerChange: (MiniPadArrowFlowerState?) -> Void = { _ in }

    var body: some View {
        HStack(spacing: 6) {
            Button {
                MiniPadKeyboardFeedback.shared.play(.modifier)
                onKey("escape", [])
            } label: {
                Text("esc")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 42, height: 30)
            }
            .buttonStyle(.plain)
            .padding(2)
            .frame(height: 34)
            .miniPadGlass(Capsule(), interactive: true)
            .accessibilityLabel("退出")
            .accessibilityIdentifier("miniPadShortcut-Escape")

            HStack(spacing: 0) {
                compactKey("⇧⇥", id: "ShiftTab", label: "切换模式", width: 34) { onKey("tab", ["shift"]) }
                compactKey("⌃C", id: "Interrupt", label: "中断", width: 34) { onKey("c", ["ctrl"]) }
                compactKey("/", id: "Slash", label: "斜杠", width: 26) { onKey("/", []) }
                compactKey("@", id: "At", label: "艾特", width: 26) { onKey("2", ["shift"]) }
                compactKey("⇧↵", id: "ShiftReturn", label: "换行", width: 34) { onKey("return", ["shift"]) }
                MiniPadArrowButton(
                    defaultDirection: defaultArrowDirection,
                    width: 30,
                    height: 30,
                    isCompact: true,
                    onSend: {
                        MiniPadKeyboardFeedback.shared.play(.modifier)
                        onKey($0.keyName, [])
                    },
                    onFlowerChange: onArrowFlowerChange
                )
            }
            .padding(2)
            .frame(height: 34)
            .miniPadGlass(Capsule(), interactive: true)

            Spacer(minLength: 2)

            HStack(spacing: 0) {
                let cmdActive = stickyModifiers.cmd != .off || stickyModifiers.ctrl != .off || stickyModifiers.opt != .off
                Button {
                    MiniPadKeyboardFeedback.shared.play(.modifier)
                    onStickyTap("cmd")
                } label: {
                    Text(verbatim: "⌘")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(cmdActive ? Color(red: 0.839, green: 0.922, blue: 1.0) : .white)
                        .frame(width: 32, height: 30)
                        .background {
                            if cmdActive {
                                Capsule().fill(Color(red: 0.435, green: 0.706, blue: 1.0).opacity(0.25))
                            }
                        }
                }
                .buttonStyle(.plain)
                .contextMenu {
                    Button("⌃ Control") { onStickyTap("ctrl") }
                    Button("⌥ Option") { onStickyTap("opt") }
                    Button(stickyModifiers.cmd == .locked ? "解锁 ⌘" : "锁定 ⌘") { onStickyLock("cmd") }
                }
                .accessibilityLabel("Command 修饰键")
                .accessibilityIdentifier("miniPadShortcut-Command")

                Button {
                    onToggleTrackpad(!trackpad)
                } label: {
                    Image(systemName: trackpad ? "keyboard" : "rectangle.split.2x1")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.white)
                        .frame(width: 34, height: 30)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(trackpad ? "切换到键盘" : "切换到触控板")
                .accessibilityIdentifier("miniPadInputMode")

                Button(action: onCollapse) {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 30, height: 30)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("收起键盘面板")
                .accessibilityIdentifier("miniPadCollapsePanel")
            }
            .padding(2)
            .frame(height: 34)
            .miniPadGlass(Capsule(), interactive: true)
        }
        .frame(height: 34)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("miniPadOuterCompactStrip")
    }

    private func compactKey(_ title: String, id: String, label: String, width: CGFloat, action: @escaping () -> Void) -> some View {
        Button {
            MiniPadKeyboardFeedback.shared.play(.modifier)
            action()
        } label: {
            Text(verbatim: title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: width, height: 30)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityIdentifier("miniPadShortcut-\(id)")
    }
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
            .fill(.white.opacity(0.25))
            .frame(width: 0.5, height: height)
            .padding(.horizontal, 2)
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
                            .font(.system(size: gridFontSize, weight: .medium))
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
                            .font(.system(size: gridFontSize, weight: .medium))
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
                            .font(.system(size: gridFontSize, weight: .medium))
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
        .miniPadGlass(Capsule(), interactive: true)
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
                .strokeBorder(.black.opacity(0.35), lineWidth: 0.5)
        }
        .shadow(color: .black.opacity(0.32), radius: 2, x: 1, y: 0)
    }
}

private struct MiniPadScrollFadeMask: ViewModifier {
    let active: Bool

    func body(content: Content) -> some View {
        if active {
            content.mask {
                LinearGradient(
                    stops: [
                        .init(color: .black, location: 0.0),
                        .init(color: .black, location: 0.93),
                        .init(color: .clear, location: 1.0)
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            }
        } else {
            content
        }
    }
}

/// Unified Yosei-inspired Liquid Glass bottom toolbar with pinned left `esc`,
/// scrollable Dock + shortcut capsules, and pinned right mode/panel controls.
struct MiniPadBottomToolbar: View {
    let dockExpanded: Bool
    let trackpad: Bool
    let stickyModifiers: MiniPadStickyModifiers
    let dockApps: [MiniPadDockItem]
    var compact: Bool = false
    var defaultArrowDirection: MiniPadArrowDirection = .right
    let onToggleDock: () -> Void
    let onSelectApp: (MiniPadDockItem) -> Void
    let onAllApps: () -> Void
    let onKey: (String, [String]) -> Void
    let onStickyTap: (String) -> Void
    let onStickyLock: (String) -> Void
    let onToggleTrackpad: (Bool) -> Void
    let onCollapse: () -> Void
    let onMore: () -> Void
    var onArrowFlowerChange: (MiniPadArrowFlowerState?) -> Void = { _ in }

    private var capsuleSpacing: CGFloat { compact ? 6 : 8 }
    private var escWidth: CGFloat { compact ? 40 : 48 }
    private var wideKeyWidth: CGFloat { compact ? 32 : 42 }
    private var narrowKeyWidth: CGFloat { compact ? 25 : 34 }
    private var arrowWidth: CGFloat { compact ? 30 : 36 }
    private var stickyWidth: CGFloat { compact ? 28 : 36 }
    private var modeSegmentWidth: CGFloat { compact ? 38 : 42 }
    private var actionButtonWidth: CGFloat { compact ? 32 : 36 }
    private var keyFontSize: CGFloat { compact ? 13.5 : 15 }

    var body: some View {
        MiniPadGlassContainer(spacing: capsuleSpacing) {
            // 1. Pinned far left: esc capsule
            Button {
                MiniPadKeyboardFeedback.shared.play(.modifier)
                onKey("escape", [])
            } label: {
                Text("esc")
                    .font(.system(size: keyFontSize, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: escWidth, height: 40)
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .padding(2)
            .frame(height: 44)
            .miniPadGlass(Capsule(), interactive: true)
            .accessibilityLabel("退出")
            .accessibilityIdentifier("miniPadShortcut-Escape")

            // 2. Scrollable middle strip: Yosei Dock + Vibe shortcuts + Sticky modifiers
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: capsuleSpacing) {
                    MiniPadYoseiDockCapsule(
                        dockExpanded: dockExpanded,
                        dockApps: dockApps,
                        barHeight: 44,
                        innerHeight: 40,
                        gridFontSize: 15,
                        stackFrontSize: 24,
                        stackMidSize: 22,
                        stackBackSize: 20,
                        stackOffsets: (5, 9),
                        expandedIconSize: 28,
                        expandedIconSpacing: 8,
                        buttonWidth: 34,
                        dividerHeight: 22,
                        onToggleDock: onToggleDock,
                        onSelectApp: onSelectApp,
                        onAllApps: onAllApps
                    )

                    // Vibe shortcuts capsule
                    HStack(spacing: 0) {
                        toolbarKey("⇧⇥", id: "ShiftTab", label: "切换模式", width: wideKeyWidth) { onKey("tab", ["shift"]) }
                        toolbarKey("⌃C", id: "Interrupt", label: "中断", width: wideKeyWidth) { onKey("c", ["ctrl"]) }
                        MiniPadToolbarDivider(height: 22)
                        toolbarKey("/", id: "Slash", label: "斜杠", width: narrowKeyWidth) { onKey("/", []) }
                        toolbarKey("@", id: "At", label: "艾特", width: narrowKeyWidth) { onKey("2", ["shift"]) }
                        toolbarKey("⇧↵", id: "ShiftReturn", label: "换行", width: wideKeyWidth) { onKey("return", ["shift"]) }
                        MiniPadToolbarDivider(height: 22)
                        MiniPadArrowButton(
                            defaultDirection: defaultArrowDirection,
                            width: arrowWidth,
                            height: 40,
                            isCompact: compact,
                            onSend: {
                                MiniPadKeyboardFeedback.shared.play(.modifier)
                                onKey($0.keyName, [])
                            },
                            onFlowerChange: onArrowFlowerChange
                        )
                    }
                    .padding(2)
                    .frame(height: 44)
                    .miniPadGlass(Capsule(), interactive: true)

                    // Sticky modifiers capsule
                    HStack(spacing: 0) {
                        stickyKey("⌃", modifier: "ctrl", id: "Control", label: "Control 修饰键")
                        stickyKey("⌥", modifier: "opt", id: "Option", label: "Option 修饰键")
                        stickyKey("⌘", modifier: "cmd", id: "Command", label: "Command 修饰键")
                    }
                    .padding(2)
                    .frame(height: 44)
                    .miniPadGlass(Capsule(), interactive: true)
                }
                .padding(.trailing, dockExpanded ? 14 : 0)
            }
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .frame(maxWidth: .infinity, alignment: .leading)
            .modifier(MiniPadScrollFadeMask(active: dockExpanded))

            // 3. Pinned far right: Keyboard / Trackpad toggle capsule
            Button {
                MiniPadKeyboardFeedback.shared.play(.modifier)
                onToggleTrackpad(!trackpad)
            } label: {
                HStack(spacing: 0) {
                    Image(systemName: "keyboard")
                        .font(.system(size: compact ? 14 : 16, weight: .medium))
                        .foregroundStyle(trackpad ? .white : .black)
                        .frame(width: modeSegmentWidth, height: 40)
                        .background {
                            if !trackpad {
                                Capsule().fill(.white.opacity(0.85))
                            }
                        }
                    Image(systemName: "rectangle.split.2x1")
                        .font(.system(size: compact ? 14 : 16, weight: .medium))
                        .foregroundStyle(trackpad ? .black : .white)
                        .frame(width: modeSegmentWidth, height: 40)
                        .background {
                            if trackpad {
                                Capsule().fill(.white.opacity(0.85))
                            }
                        }
                }
            }
            .buttonStyle(.plain)
            .padding(2)
            .frame(height: 44)
            .miniPadGlass(Capsule(), interactive: true)
            .accessibilityLabel(trackpad ? "切换到键盘" : "切换到触控板")
            .accessibilityIdentifier("miniPadInputMode")

            // 4. Pinned far right: Collapse + More capsule
            HStack(spacing: 0) {
                Button {
                    MiniPadKeyboardFeedback.shared.play(.modifier)
                    onCollapse()
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: compact ? 14 : 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: actionButtonWidth, height: 40)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("收起键盘面板")
                .accessibilityIdentifier("miniPadCollapsePanel")

                MiniPadToolbarDivider(height: 22)

                Button {
                    MiniPadKeyboardFeedback.shared.play(.modifier)
                    onMore()
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: compact ? 15 : 16, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: actionButtonWidth, height: 40)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("会话与更多")
                .accessibilityIdentifier("miniPadMore")
            }
            .padding(2)
            .frame(height: 44)
            .miniPadGlass(Capsule(), interactive: true)
        }
        .frame(height: 44)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("miniPadBottomToolbar")
    }

    private func toolbarKey(_ title: String, id: String, label: String, width: CGFloat, action: @escaping () -> Void) -> some View {
        Button {
            MiniPadKeyboardFeedback.shared.play(.modifier)
            action()
        } label: {
            Text(verbatim: title)
                .font(.system(size: keyFontSize, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: width, height: 40)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityIdentifier("miniPadShortcut-\(id)")
    }

    private func stickyKey(_ title: String, modifier: String, id: String, label: String) -> some View {
        let state = stickyModifiers.state(for: modifier)
        let active = state != .off
        return Button {
            MiniPadKeyboardFeedback.shared.play(.modifier)
            onStickyTap(modifier)
        } label: {
            Text(verbatim: title)
                .font(.system(size: keyFontSize, weight: .medium))
                .foregroundStyle(active ? Color(red: 0.839, green: 0.922, blue: 1.0) : .white)
                .frame(width: stickyWidth, height: 40)
                .background {
                    if active {
                        Capsule()
                            .fill(Color(red: 0.435, green: 0.706, blue: 1.0).opacity(0.25))
                            .overlay(Capsule().strokeBorder(Color(red: 0.435, green: 0.706, blue: 1.0).opacity(0.50), lineWidth: 0.5))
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

/// Compact 36 pt Yosei-inspired bottom toolbar for Duo outer display forms.
struct MiniPadOuterBottomToolbar: View {
    let dockExpanded: Bool
    let trackpad: Bool
    let stickyModifiers: MiniPadStickyModifiers
    let dockApps: [MiniPadDockItem]
    var defaultArrowDirection: MiniPadArrowDirection = .right
    let onToggleDock: () -> Void
    let onSelectApp: (MiniPadDockItem) -> Void
    let onAllApps: () -> Void
    let onKey: (String, [String]) -> Void
    let onStickyTap: (String) -> Void
    let onStickyLock: (String) -> Void
    let onToggleTrackpad: (Bool) -> Void
    let onCollapse: () -> Void
    var onMore: () -> Void = {}
    var onArrowFlowerChange: (MiniPadArrowFlowerState?) -> Void = { _ in }

    var body: some View {
        MiniPadGlassContainer(spacing: 5) {
            // 1. Pinned far left: esc capsule
            Button {
                MiniPadKeyboardFeedback.shared.play(.modifier)
                onKey("escape", [])
            } label: {
                Text("esc")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 32)
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .padding(2)
            .frame(height: 36)
            .miniPadGlass(Capsule(), interactive: true)
            .accessibilityLabel("退出")
            .accessibilityIdentifier("miniPadShortcut-Escape")

            // 2. Scrollable middle strip: Yosei Dock + compact shortcuts + Command sticky
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    MiniPadYoseiDockCapsule(
                        dockExpanded: dockExpanded,
                        dockApps: dockApps,
                        barHeight: 36,
                        innerHeight: 32,
                        gridFontSize: 13,
                        stackFrontSize: 18,
                        stackMidSize: 16,
                        stackBackSize: 14,
                        stackOffsets: (4, 7),
                        expandedIconSize: 24,
                        expandedIconSpacing: 6,
                        buttonWidth: 28,
                        dividerHeight: 18,
                        onToggleDock: onToggleDock,
                        onSelectApp: onSelectApp,
                        onAllApps: onAllApps
                    )

                    HStack(spacing: 0) {
                        compactKey("⇧⇥", id: "ShiftTab", label: "切换模式", width: 30) { onKey("tab", ["shift"]) }
                        compactKey("⌃C", id: "Interrupt", label: "中断", width: 30) { onKey("c", ["ctrl"]) }
                        compactKey("/", id: "Slash", label: "斜杠", width: 22) { onKey("/", []) }
                        compactKey("@", id: "At", label: "艾特", width: 22) { onKey("2", ["shift"]) }
                        compactKey("⇧↵", id: "ShiftReturn", label: "换行", width: 30) { onKey("return", ["shift"]) }
                        MiniPadArrowButton(
                            defaultDirection: defaultArrowDirection,
                            width: 26,
                            height: 32,
                            isCompact: true,
                            onSend: {
                                MiniPadKeyboardFeedback.shared.play(.modifier)
                                onKey($0.keyName, [])
                            },
                            onFlowerChange: onArrowFlowerChange
                        )
                    }
                    .padding(2)
                    .frame(height: 36)
                    .miniPadGlass(Capsule(), interactive: true)

                    let cmdActive = stickyModifiers.cmd != .off || stickyModifiers.ctrl != .off || stickyModifiers.opt != .off
                    Button {
                        MiniPadKeyboardFeedback.shared.play(.modifier)
                        onStickyTap("cmd")
                    } label: {
                        Text(verbatim: "⌘")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(cmdActive ? Color(red: 0.839, green: 0.922, blue: 1.0) : .white)
                            .frame(width: 30, height: 32)
                            .background {
                                if cmdActive {
                                    Capsule().fill(Color(red: 0.435, green: 0.706, blue: 1.0).opacity(0.25))
                                }
                            }
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button("⌃ Control") { onStickyTap("ctrl") }
                        Button("⌥ Option") { onStickyTap("opt") }
                        Button(stickyModifiers.cmd == .locked ? "解锁 ⌘" : "锁定 ⌘") { onStickyLock("cmd") }
                    }
                    .padding(2)
                    .frame(height: 36)
                    .miniPadGlass(Capsule(), interactive: true)
                    .accessibilityLabel("Command 修饰键")
                    .accessibilityIdentifier("miniPadShortcut-Command")
                }
                .padding(.trailing, dockExpanded ? 10 : 0)
            }
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .frame(maxWidth: .infinity, alignment: .leading)
            .modifier(MiniPadScrollFadeMask(active: dockExpanded))

            // 3. Pinned far right: mode toggle capsule
            Button {
                MiniPadKeyboardFeedback.shared.play(.modifier)
                onToggleTrackpad(!trackpad)
            } label: {
                Image(systemName: trackpad ? "keyboard" : "rectangle.split.2x1")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 32, height: 32)
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .padding(2)
            .frame(height: 36)
            .miniPadGlass(Capsule(), interactive: true)
            .accessibilityLabel(trackpad ? "切换到键盘" : "切换到触控板")
            .accessibilityIdentifier("miniPadInputMode")

            // 4. Pinned far right: Collapse + More capsule
            HStack(spacing: 0) {
                Button {
                    MiniPadKeyboardFeedback.shared.play(.modifier)
                    onCollapse()
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 28, height: 32)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("收起键盘面板")
                .accessibilityIdentifier("miniPadCollapsePanel")

                MiniPadToolbarDivider(height: 18)

                Button {
                    MiniPadKeyboardFeedback.shared.play(.modifier)
                    onMore()
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 28, height: 32)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("会话与更多")
                .accessibilityIdentifier("miniPadMore")
            }
            .padding(2)
            .frame(height: 36)
            .miniPadGlass(Capsule(), interactive: true)
        }
        .frame(height: 36)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("miniPadOuterBottomToolbar")
    }

    private func compactKey(_ title: String, id: String, label: String, width: CGFloat, action: @escaping () -> Void) -> some View {
        Button {
            MiniPadKeyboardFeedback.shared.play(.modifier)
            action()
        } label: {
            Text(verbatim: title)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: width, height: 32)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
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
                cap("Dictate", icon: "mic", id: "Dictate", size: 22, width: 51,
                    x: 510, y: 191.3, sx: sx, sy: sy, scale: scale, kind: .function, action: onDictate)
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
                     action: @escaping () -> Void) -> some View {
        let resolvedFeedback = feedbackKind ?? (kind == .standard ? .character : .modifier)
        return Button(title, action: action)
            .buttonStyle(MiniPadKeyStyle(icon: icon, title: title, fontSize: size * scale, capHeight: 49.5 * sy,
                radius: 12 * scale, kind: kind, showsLanguage: id == "Space", feedbackKind: resolvedFeedback))
            .frame(width: width * sx, height: 49.5 * sy)
            .position(x: (x + width / 2) * sx, y: (y + 24.75) * sy)
            .accessibilityLabel(icon == nil && !title.isEmpty ? title : id)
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
