#if os(iOS)
import SwiftUI
import UIKit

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

    func makeBody(configuration: Configuration) -> some View {
        MiniPadKeyCapContent(
            icon: icon,
            title: title,
            fontSize: fontSize,
            capHeight: capHeight,
            radius: radius,
            kind: kind,
            showsLanguage: showsLanguage,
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

struct MiniPadToolbarToggleButton: View {
    let hasActiveState: Bool
    var iconSize: CGFloat = 14.5
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "slider.horizontal.3")
                .font(.system(size: iconSize, weight: .medium))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .miniPadGlass(Circle(), interactive: true)
        .overlay(alignment: .topTrailing) {
            if hasActiveState {
                Circle()
                    .fill(Color(red: 0.435, green: 0.706, blue: 1.0))
                    .frame(width: 5, height: 5)
                    .padding(.top, 5)
                    .padding(.trailing, 5)
                    .allowsHitTesting(false)
            }
        }
        .accessibilityLabel("展开工具栏")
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
    var onShrink: () -> Void = {}
    var accessibilityID: String = "miniPadFloatingToolbar"

    private var keyFontSize: CGFloat { compact ? 13 : 13.5 }

    var body: some View {
        HStack(spacing: 0) {
            // Left group: esc, optional Dock apps, Vibe shortcuts, and 4-way arrow
            Button {
                onKey("escape", [])
            } label: {
                Text("esc")
                    .font(.system(size: keyFontSize, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 32)
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("退出")
            .accessibilityIdentifier("miniPadShortcut-Escape")

            capsuleDivider

            if showsDockCapsule {
                Button(action: onAllApps) {
                    Image(systemName: "square.grid.3x3")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(.white)
                        .frame(width: 30, height: 32)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("全部应用")
                .accessibilityIdentifier("miniPadAllApps")

                if !dockApps.isEmpty {
                    HStack(spacing: 4) {
                        ForEach(Array(dockApps.prefix(6))) { app in
                            Button {
                                onSelectApp(app)
                            } label: {
                                dockIconView(app)
                                    .frame(width: 22, height: 22)
                                    .overlay(alignment: .bottom) {
                                        if app.isSelected {
                                            Circle()
                                                .fill(.white)
                                                .frame(width: 3.5, height: 3.5)
                                                .offset(y: 4)
                                        }
                                    }
                                    .frame(height: 32)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(app.name)
                        }
                    }
                    .padding(.trailing, 4)
                }

                capsuleDivider
            }

            toolbarKey("⇧⇥", id: "ShiftTab", label: "切换模式", width: 34) { onKey("tab", ["shift"]) }
            toolbarKey("⌃C", id: "Interrupt", label: "中断", width: 34) { onKey("c", ["ctrl"]) }
            capsuleDivider
            toolbarKey("/", id: "Slash", label: "斜杠", width: 26) { onKey("/", []) }
            toolbarKey("@", id: "At", label: "艾特", width: 26) { onKey("2", ["shift"]) }
            toolbarKey("⇧↵", id: "ShiftReturn", label: "换行", width: 34) { onKey("return", ["shift"]) }
            capsuleDivider
            MiniPadArrowButton(
                defaultDirection: defaultArrowDirection,
                width: 32,
                height: 32,
                isCompact: true,
                onSend: { onKey($0.keyName, []) },
                onFlowerChange: onArrowFlowerChange
            )

            Spacer(minLength: 4)

            // Right group: sticky modifiers, mode toggle, collapse, more, and shrink
            stickyKey("⌃", modifier: "ctrl", id: "Control", label: "Control 修饰键")
            stickyKey("⌥", modifier: "opt", id: "Option", label: "Option 修饰键")
            stickyKey("⌘", modifier: "cmd", id: "Command", label: "Command 修饰键")

            capsuleDivider

            Button {
                onToggleTrackpad(!trackpad)
            } label: {
                HStack(spacing: 0) {
                    Image(systemName: "keyboard")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(trackpad ? .white : .black)
                        .frame(width: 34, height: 28)
                        .background {
                            if !trackpad {
                                Capsule().fill(.white.opacity(0.88))
                            }
                        }
                    Image(systemName: "rectangle.split.2x1")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(trackpad ? .black : .white)
                        .frame(width: 34, height: 28)
                        .background {
                            if trackpad {
                                Capsule().fill(.white.opacity(0.88))
                            }
                        }
                }
                .frame(height: 32)
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(trackpad ? "切换到键盘" : "切换到触控板")
            .accessibilityIdentifier("miniPadInputMode")

            capsuleDivider

            Button(action: onCollapse) {
                Image(systemName: "chevron.down")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 32)
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("收起键盘面板")
            .accessibilityIdentifier("miniPadCollapsePanel")

            Button(action: onMore) {
                Image(systemName: "ellipsis")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 32)
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("会话与更多")
            .accessibilityIdentifier("miniPadMore")

            capsuleDivider

            Button(action: onShrink) {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(width: 28, height: 32)
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("收起工具栏")
            .accessibilityIdentifier("miniPadToolbarToggle")
        }
        .padding(.horizontal, 6)
        .frame(maxWidth: .infinity)
        .frame(height: 36)
        .miniPadGlass(Capsule(), interactive: true)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(accessibilityID)
    }

    private func toolbarKey(_ title: String, id: String, label: String, width: CGFloat, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(verbatim: title)
                .font(.system(size: keyFontSize, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: width, height: 32)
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
            onStickyTap(modifier)
        } label: {
            Text(verbatim: title)
                .font(.system(size: keyFontSize, weight: .medium))
                .foregroundStyle(active ? Color(red: 0.839, green: 0.922, blue: 1.0) : .white)
                .frame(width: 30, height: 28)
                .background {
                    if active {
                        Capsule()
                            .fill(Color(red: 0.435, green: 0.706, blue: 1.0).opacity(0.25))
                            .overlay(Capsule().strokeBorder(Color(red: 0.435, green: 0.706, blue: 1.0).opacity(0.50), lineWidth: 0.5))
                    }
                }
                .frame(height: 32)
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
            .fill(.white.opacity(0.22))
            .frame(width: 0.5, height: 18)
            .padding(.horizontal, 2)
    }

    @ViewBuilder
    private func dockIconView(_ app: MiniPadDockItem) -> some View {
        if let data = app.iconData, let image = UIImage(data: data) {
            Image(uiImage: image.withRenderingMode(.alwaysOriginal))
                .resizable()
                .scaledToFit()
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(.white.opacity(0.18))
                Text(verbatim: String(app.name.prefix(1)))
                    .font(.system(size: 11, weight: .bold))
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
    var onShrink: () -> Void = {}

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
            onShrink: onShrink,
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
    var onShrink: () -> Void = {}

    var body: some View {
        HStack(spacing: 0) {
            Button {
                onKey("escape", [])
            } label: {
                Text("esc")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 28)
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("退出")
            .accessibilityIdentifier("miniPadShortcut-Escape")

            stripDivider

            compactKey("⇧⇥", id: "ShiftTab", label: "切换模式", width: 30) { onKey("tab", ["shift"]) }
            compactKey("⌃C", id: "Interrupt", label: "中断", width: 30) { onKey("c", ["ctrl"]) }
            stripDivider
            compactKey("/", id: "Slash", label: "斜杠", width: 22) { onKey("/", []) }
            compactKey("@", id: "At", label: "艾特", width: 22) { onKey("2", ["shift"]) }
            compactKey("⇧↵", id: "ShiftReturn", label: "换行", width: 30) { onKey("return", ["shift"]) }
            stripDivider
            MiniPadArrowButton(
                defaultDirection: defaultArrowDirection,
                width: 28,
                height: 28,
                isCompact: true,
                onSend: { onKey($0.keyName, []) },
                onFlowerChange: onArrowFlowerChange
            )

            Spacer(minLength: 2)

            let cmdActive = stickyModifiers.cmd != .off || stickyModifiers.ctrl != .off || stickyModifiers.opt != .off
            Button {
                onStickyTap("cmd")
            } label: {
                Text(verbatim: "⌘")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(cmdActive ? Color(red: 0.839, green: 0.922, blue: 1.0) : .white)
                    .frame(width: 28, height: 26)
                    .background {
                        if cmdActive {
                            Capsule().fill(Color(red: 0.435, green: 0.706, blue: 1.0).opacity(0.25))
                        }
                    }
                    .frame(height: 28)
                    .contentShape(Capsule())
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
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 28)
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(trackpad ? "切换到键盘" : "切换到触控板")
            .accessibilityIdentifier("miniPadInputMode")

            Button(action: onCollapse) {
                Image(systemName: "chevron.down")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 26, height: 28)
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("收起键盘面板")
            .accessibilityIdentifier("miniPadCollapsePanel")

            stripDivider

            Button(action: onShrink) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(width: 26, height: 28)
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("收起工具栏")
            .accessibilityIdentifier("miniPadToolbarToggle")
        }
        .padding(.horizontal, 4)
        .frame(maxWidth: .infinity)
        .frame(height: 32)
        .miniPadGlass(Capsule(), interactive: true)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("miniPadOuterCompactStrip")
    }

    private var stripDivider: some View {
        Rectangle()
            .fill(.white.opacity(0.22))
            .frame(width: 0.5, height: 16)
            .padding(.horizontal, 1)
    }

    private func compactKey(_ title: String, id: String, label: String, width: CGFloat, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(verbatim: title)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: width, height: 28)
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
                    x: 576.7, y: 127.7, sx: sx, sy: sy, scale: scale, kind: .function) { onKey("backspace", []) }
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
                     kind: MiniPadKeyStyle.Kind = .standard, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(MiniPadKeyStyle(icon: icon, title: title, fontSize: size * scale, capHeight: 49.5 * sy,
                radius: 12 * scale, kind: kind, showsLanguage: id == "Space"))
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
