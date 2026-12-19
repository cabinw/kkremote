#if os(iOS)
import SwiftUI

enum MiniPadConnectionQuality: Equatable {
    case good
    case fair
    case poor

    init(rttMilliseconds: Int?) {
        guard let rttMilliseconds else {
            self = .good
            return
        }
        if rttMilliseconds < 30 {
            self = .good
        } else if rttMilliseconds < 90 {
            self = .fair
        } else {
            self = .poor
        }
    }

    var title: String {
        switch self {
        case .good: return "连接很好"
        case .fair: return "连接一般"
        case .poor: return "连接较差"
        }
    }

    var dotColor: Color {
        switch self {
        case .good: return Color(red: 0.494, green: 0.890, blue: 0.604)
        case .fair: return .yellow
        case .poor: return .orange
        }
    }
}

struct MiniPadSessionPanel: View {
    let hostName: String
    let quality: MiniPadConnectionQuality
    let routeLabel: String
    let rttMilliseconds: Int?
    let sourceLabel: String
    let isWindowSource: Bool
    let isLandscapeDesktop: Bool
    var desktopDisplaySizeText: String? = nil
    @Binding var fastResumeEnabled: Bool
    @Binding var desktopAudioEnabled: Bool
    var fastResumeTTLMinutes: Int = 10
    let onSwitchSource: () -> Void
    let onDictate: () -> Void
    let onSettings: () -> Void
    let onDisconnect: () -> Void
    let onDismiss: () -> Void

    private var displayHost: String {
        let trimmed = hostName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Mac" : trimmed
    }

    private var connectionSubtitle: String {
        if let rttMilliseconds {
            return "\(quality.title) · \(routeLabel) · \(rttMilliseconds) ms"
        }
        return "\(quality.title) · \(routeLabel)"
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 30, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            header
            divider
            connectionRow
            divider
            sourceRow
            divider
            fastResumeRow
            divider
            desktopAudioRow
            actionGrid
            Text("断开只结束串流，不会锁定 Mac")
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.65))
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.top, 8)

            if isLandscapeDesktop {
                displaySizeSection
            }
        }
        .padding(16)
        .frame(width: 330)
        .foregroundStyle(.white)
        .background {
            shape.fill(Color(red: 0.12, green: 0.13, blue: 0.16).opacity(0.45))
        }
        .miniPadGlass(shape)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("miniPadSessionPanel")
    }

    private var header: some View {
        HStack {
            Text("会话")
                .font(.system(size: 16, weight: .semibold))
            Spacer()
            Button(action: onDismiss) {
                Text("完成")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .frame(height: 34)
                    .miniPadGlass(Capsule(), interactive: true)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("miniPadSessionDone")
        }
        .padding(.bottom, 10)
    }

    private var connectionRow: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: displayHost)
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Circle()
                        .fill(quality.dotColor)
                        .frame(width: 7, height: 7)
                    Text(verbatim: connectionSubtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.68))
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white.opacity(0.45))
        }
        .padding(.vertical, 9)
    }

    private var sourceRow: some View {
        HStack(spacing: 8) {
            Image(systemName: "lock.fill")
                .font(.system(size: 13))
                .foregroundStyle(.white.opacity(0.85))
            Text("端到端加密")
                .font(.system(size: 13))
            Spacer(minLength: 8)
            Button(action: onSwitchSource) {
                HStack(spacing: 5) {
                    Text(verbatim: sourceLabel)
                        .font(.system(size: 12.5))
                        .lineLimit(1)
                    Image(systemName: isWindowSource ? "macwindow" : "desktopcomputer")
                        .font(.system(size: 11.5))
                }
                .foregroundStyle(.white.opacity(0.75))
                .padding(.horizontal, 10)
                .frame(height: 28)
                .background(Capsule().fill(.white.opacity(0.10)))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("切换画面来源，当前\(sourceLabel)")
            .accessibilityIdentifier("miniPadSessionSwitchSource")
        }
        .padding(.vertical, 9)
    }

    private var fastResumeRow: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("快速恢复")
                    .font(.system(size: 13))
                Text(verbatim: "切出 App 后保持会话 \(fastResumeTTLMinutes) 分钟")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.65))
            }
            Spacer(minLength: 8)
            Toggle("快速恢复", isOn: $fastResumeEnabled)
                .labelsHidden()
                .tint(.green)
                .accessibilityIdentifier("miniPadFastResumeToggle")
        }
        .padding(.vertical, 9)
    }

    private var desktopAudioRow: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("桌面声音")
                    .font(.system(size: 13))
                Text("将 Mac 系统声音传到当前设备")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.65))
            }
            Spacer(minLength: 8)
            Toggle("桌面声音", isOn: $desktopAudioEnabled)
                .labelsHidden()
                .tint(.green)
                .accessibilityIdentifier("miniPadDesktopAudioToggle")
        }
        .padding(.vertical, 9)
    }

    private var actionGrid: some View {
        HStack(spacing: 8) {
            actionButton(title: "麦克风", icon: "mic", id: "miniPadSessionDictate", action: onDictate)
            actionButton(title: "设置", icon: "gearshape", id: "miniPadSettings", action: onSettings)
            actionButton(title: "断开", icon: "power", id: "miniPadDisconnect", action: onDisconnect)
        }
        .padding(.top, 10)
    }

    private func actionButton(title: String, icon: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 19, weight: .regular))
                    .foregroundStyle(.white)
                    .frame(width: 50, height: 50)
                    .miniPadGlass(Circle(), interactive: true)
                Text(title)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.82))
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityIdentifier(id)
    }

    private var displaySizeSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            divider
                .padding(.top, 10)
            HStack {
                Text("显示尺寸")
                    .font(.system(size: 13))
                Spacer()
                Text(verbatim: desktopDisplaySizeText ?? "自适应")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.white.opacity(0.68))
                    .monospacedDigit()
            }
            .padding(.top, 6)

            HStack(spacing: 8) {
                Text("A")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.8))
                GeometryReader { proxy in
                    let trackWidth = max(40, proxy.size.width)
                    let progress: CGFloat = 0.60
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(.white.opacity(0.20))
                            .frame(height: 6)
                        Capsule()
                            .fill(.white)
                            .frame(width: trackWidth * progress, height: 6)
                        Circle()
                            .fill(.white)
                            .frame(width: 22, height: 22)
                            .shadow(color: .black.opacity(0.25), radius: 4, y: 2)
                            .offset(x: trackWidth * progress - 11)
                    }
                    .frame(height: 22)
                }
                .frame(height: 22)
                Text("A")
                    .font(.system(size: 16))
                    .foregroundStyle(.white.opacity(0.8))
            }
            .padding(.top, 2)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("显示尺寸，\(desktopDisplaySizeText ?? "自适应")")
        }
    }

    private var divider: some View {
        Rectangle()
            .fill(.white.opacity(0.15))
            .frame(height: 0.5)
    }
}

#if canImport(WebRTC)
struct MiniPadAllAppsSheet: View {
    let catalog: DuoDockCatalog
    let remoteAppIcons: [String: Data]
    let selectedWindowID: String?
    let desktop: RemoteWindow?
    let onSelect: (RemoteWindow) -> Void
    let onDismiss: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 30, style: .continuous)
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("全部应用")
                    .font(.system(size: 17, weight: .semibold))
                Spacer()
                Button(action: onDismiss) {
                    Text("完成")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .frame(height: 34)
                        .miniPadGlass(Capsule(), interactive: true)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("miniPadAllAppsDone")
            }

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if let desktop {
                        Button {
                            onSelect(desktop)
                            onDismiss()
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "desktopcomputer")
                                    .font(.system(size: 20))
                                    .frame(width: 34, height: 34)
                                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.white.opacity(0.14)))
                                Text("完整桌面")
                                    .font(.system(size: 15, weight: .medium))
                                Spacer()
                                if selectedWindowID == desktop.id {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(Color(red: 0.435, green: 0.706, blue: 1.0))
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.white.opacity(0.08)))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("miniPadAllAppsDesktop")
                    }

                    ForEach(catalog.apps, id: \.dockKey) { app in
                        let appWindows = catalog.windows[app.dockKey] ?? [app]
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 10) {
                                DockIcon(data: remoteAppIcons[app.dockKey], name: app.application)
                                    .equatable()
                                    .frame(width: 28, height: 28)
                                Text(verbatim: app.application)
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(.white.opacity(0.9))
                            }

                            ForEach(appWindows) { window in
                                let title = window.title.isEmpty ? window.application : window.title
                                let selected = window.id == selectedWindowID
                                Button {
                                    onSelect(window)
                                    onDismiss()
                                } label: {
                                    HStack(spacing: 10) {
                                        Text(verbatim: title)
                                            .font(.system(size: 14))
                                            .foregroundStyle(.white.opacity(selected ? 1.0 : 0.85))
                                            .lineLimit(1)
                                        Spacer(minLength: 8)
                                        if selected {
                                            Image(systemName: "checkmark")
                                                .font(.system(size: 12, weight: .semibold))
                                                .foregroundStyle(Color(red: 0.435, green: 0.706, blue: 1.0))
                                        }
                                    }
                                    .padding(.horizontal, 12)
                                    .frame(minHeight: 40)
                                    .background(
                                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                                            .fill(selected ? Color(red: 0.435, green: 0.706, blue: 1.0).opacity(0.22) : .white.opacity(0.06))
                                    )
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("miniPadAllAppsWindow-\(window.number)")
                            }
                        }
                    }

                    if catalog.apps.isEmpty && desktop == nil {
                        Text("暂无可切换的应用窗口")
                            .font(.system(size: 14))
                            .foregroundStyle(.white.opacity(0.65))
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 24)
                    }
                }
            }
        }
        .padding(16)
        .foregroundStyle(.white)
        .background {
            shape.fill(Color(red: 0.12, green: 0.13, blue: 0.16).opacity(0.45))
        }
        .miniPadGlass(shape)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("miniPadAllAppsSheet")
    }
}
#endif
#endif
