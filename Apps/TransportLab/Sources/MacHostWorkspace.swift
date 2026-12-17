#if os(macOS)
import SwiftUI
import AppKit
import ApplicationServices
import CoreGraphics
import Darwin

struct MacHostWorkspace: View {
    @ObservedObject var model: LabModel

    private enum StreamQuality: String, CaseIterable, Identifiable {
        case ultraHD
        case qhd
        case hd

        var id: String { rawValue }

        var resolution: String {
            switch self {
            case .ultraHD: return "3840×2160"
            case .qhd: return "2560×1440"
            case .hd: return "1920×1080"
            }
        }

        var megabits: Int {
            switch self {
            case .ultraHD: return 50
            case .qhd: return 35
            case .hd: return 25
            }
        }

        var label: String {
            switch self {
            case .ultraHD: return "超清原生（最高 4K · 50 Mbps）"
            case .qhd: return "高清（2K · 35 Mbps）"
            case .hd: return "标准（1080p · 25 Mbps）"
            }
        }
    }

    @AppStorage("macHost.sharesMainDisplay") private var sharesMainDisplay = true
    @AppStorage("macHost.enablesWindowControl") private var enablesWindowControl = true
    @AppStorage("macHost.enablesWindowLayout") private var enablesWindowLayout = false
    @AppStorage("macHost.sharesWallpaper") private var sharesWallpaper = true
    @AppStorage("macHost.fastResumeRetentionMinutes") private var fastResumeRetentionMinutes = FastResumeProtocol.defaultRetentionMinutes
    @AppStorage("macHost.streamQuality") private var streamQuality = "ultraHD"

    @State private var screenCaptureGranted = CGPreflightScreenCaptureAccess()
    @State private var accessibilityGranted = AXIsProcessTrusted()
    @State private var virtualMicInstalled = MacVirtualMicDiscovery.isInstalled
    @State private var copiedInstallCommand = false
    @State private var endpointHints: [String] = []
    @State private var customPairingKey = ""
    @State private var showPairingKey = false
    @State private var didAutoStart = false
    @State private var copiedKey = false

    private var macDisplayName: String {
        Host.current().localizedName ?? ProcessInfo.processInfo.hostName
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                headerSection
                permissionBar
                pairingCard
                cooperationTogglesCard
                liveSessionPanel
            }
            .padding(24)
            .frame(maxWidth: 920)
        }
        .onAppear {
            if customPairingKey.isEmpty {
                customPairingKey = Self.bundledDefaultPairingCode() ?? ""
            }
            syncModelPreferences()
            refreshPermissions()
            endpointHints = MacHostNetworkHint.endpoints()
            if CommandLine.arguments.contains("--auto-start-host"), !didAutoStart, !model.running {
                didAutoStart = true
                syncModelPreferences()
                startHostFromWorkspace()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshPermissions()
            endpointHints = MacHostNetworkHint.endpoints()
        }
        .onChange(of: sharesMainDisplay) { _, _ in syncModelPreferences() }
        .onChange(of: enablesWindowControl) { _, _ in syncModelPreferences() }
        .onChange(of: enablesWindowLayout) { _, _ in syncModelPreferences() }
        .onChange(of: sharesWallpaper) { _, _ in syncModelPreferences() }
        .onChange(of: fastResumeRetentionMinutes) { _, _ in syncModelPreferences() }
        .onChange(of: streamQuality) { _, _ in syncModelPreferences() }
    }

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Duo / Mini Pad 主机")
                .font(.largeTitle.bold())
            Text("物理窗口与主显示器协作 · 仅在需要时调整物理窗口尺寸 · 绝不自动锁屏")
                .foregroundStyle(.secondary)
        }
    }

    private var permissionBar: some View {
        GroupBox("系统权限状态") {
            HStack(spacing: 16) {
                permissionBadge(
                    title: "屏幕录制",
                    granted: screenCaptureGranted,
                    settingsURL: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
                )
                Divider().frame(height: 24)
                permissionBadge(
                    title: "辅助功能",
                    granted: accessibilityGranted,
                    settingsURL: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
                )
                Divider().frame(height: 24)
                virtualMicBadge
                Spacer()
                Button("刷新权限") {
                    refreshPermissions()
                }
            }
            .padding(6)
        }
    }

    private var virtualMicBadge: some View {
        HStack(spacing: 8) {
            Image(systemName: virtualMicInstalled ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(virtualMicInstalled ? .green : .orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("虚拟麦克风").font(.subheadline.weight(.medium))
                Text(virtualMicInstalled ? "已安装" : "未安装")
                    .font(.caption)
                    .foregroundStyle(virtualMicInstalled ? Color.secondary : Color.orange)
            }
            if !virtualMicInstalled {
                Button("安装驱动") {
                    installVirtualMicDriver()
                }
                .controlSize(.small)
                Button(copiedInstallCommand ? "已复制" : "复制命令") {
                    copyVirtualMicInstallCommand()
                }
                .controlSize(.small)
            }
        }
    }

    private func permissionBadge(title: String, granted: Bool, settingsURL: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(granted ? .green : .orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.medium))
                Text(granted ? "已授权" : "未授权")
                    .font(.caption)
                    .foregroundStyle(granted ? Color.secondary : Color.orange)
            }
            if !granted, let url = URL(string: settingsURL) {
                Button("前往设置") {
                    NSWorkspace.shared.open(url)
                }
                .controlSize(.small)
            }
        }
    }

    private var pairingCard: some View {
        GroupBox("主机配对与端点") {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    LabeledContent("Mac 名称") {
                        Text(macDisplayName).font(.body.weight(.medium))
                    }
                    Spacer()
                    if let firstHint = endpointHints.first {
                        Text("建议端点：\(firstHint)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }
                if endpointHints.count > 1 {
                    Text("可用地址：\(endpointHints.joined(separator: " · "))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                HStack(spacing: 12) {
                    TextField("信令端口", text: $model.port)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 140)
                        .disabled(model.running)
                    if model.mediaRoute != .directICE {
                        TextField("媒体 UDP 端口", text: $model.mediaPort)
                            .textFieldStyle(.roundedBorder)
                            .frame(maxWidth: 140)
                            .disabled(model.running)
                    }
                    Picker("媒体路径", selection: $model.mediaRoute) {
                        ForEach(MediaRoute.allCases) { Text($0.title).tag($0) }
                    }
                    .disabled(model.running)
                }
                if model.mediaRoute != .directICE {
                    Picker("UDP 实现", selection: $model.bridgeTransport) {
                        ForEach(BridgeTransportKind.allCases) { Text($0.title).tag($0) }
                    }
                    .disabled(model.running)
                }
                if model.running && model.mode == "host" {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("当前配对码").font(.caption).foregroundStyle(.secondary)
                            if showPairingKey {
                                Text(model.pairingKey)
                                    .font(.system(.body, design: .monospaced))
                                    .textSelection(.enabled)
                            } else {
                                Text(model.pairingKey.isEmpty ? "—" : "••••••••")
                                    .font(.system(.body, design: .monospaced))
                            }
                        }
                        Spacer()
                        Button(showPairingKey ? "隐藏" : "显示") {
                            showPairingKey.toggle()
                        }
                        Button(copiedKey ? "已复制" : "复制配对码") {
                            copyPairingKey()
                        }
                    }
                    .padding(8)
                    .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                } else {
                    HStack(spacing: 10) {
                        if showPairingKey {
                            TextField("可选自定义配对码（留空则自动生成高强度密钥）", text: $customPairingKey)
                                .textFieldStyle(.roundedBorder)
                        } else {
                            SecureField("可选自定义配对码（留空则自动生成高强度密钥）", text: $customPairingKey)
                                .textFieldStyle(.roundedBorder)
                        }
                        Button(showPairingKey ? "隐藏" : "显示") {
                            showPairingKey.toggle()
                        }
                        Button("生成 6 位码") {
                            customPairingKey = String(format: "%06d", Int.random(in: 100000...999999))
                        }
                    }
                }
                HStack(spacing: 12) {
                    if model.running && model.mode == "host" {
                        Button("停止主机") {
                            model.stop()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.red)
                    } else {
                        Button("启动主机") {
                            startHostFromWorkspace()
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(model.running)
                    }
                    Text(model.status)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                if let error = model.error {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                }
            }
            .padding(6)
        }
    }

    private var cooperationTogglesCard: some View {
        GroupBox("Duo / Mini Pad 协作选项") {
            VStack(alignment: .leading, spacing: 10) {
                Toggle("共享主显示器", isOn: $sharesMainDisplay)
                Toggle("允许远端键鼠操控", isOn: $enablesWindowControl)
                VStack(alignment: .leading, spacing: 2) {
                    Toggle("允许竖屏自动调整窗口尺寸", isOn: $enablesWindowLayout)
                    Text("仅通过辅助功能调整物理窗口尺寸，不创建或启用虚拟显示器。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.leading, 20)
                }
                Toggle("共享当前壁纸用于竖屏融合", isOn: $sharesWallpaper)
                Picker("画面清晰度", selection: $streamQuality) {
                    ForEach(StreamQuality.allCases) { option in
                        Text(option.label).tag(option.rawValue)
                    }
                }
                .disabled(model.running)
                Picker("快速恢复会话保留时长", selection: $fastResumeRetentionMinutes) {
                    Text("关闭").tag(0)
                    Text("5 分钟").tag(5)
                    Text("10 分钟").tag(10)
                    Text("30 分钟").tag(30)
                }
                .pickerStyle(.segmented)
            }
            .padding(6)
        }
    }

    private var liveSessionPanel: some View {
        GroupBox("实时会话状态") {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    sessionStateBadge
                    Spacer()
                    if model.running && model.mode == "host" && model.fastResumeStandbyExpiresAt != nil {
                        Button("立即清除会话") {
                            model.clearFastResumeSession()
                        }
                    }
                }
                if model.running && model.mode == "host", let expiresAt = model.fastResumeStandbyExpiresAt {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        let remaining = max(0, Int(ceil(expiresAt.timeIntervalSince(context.date))))
                        HStack {
                            Text("快速恢复剩余时间")
                            Spacer()
                            Text(FastResumeProtocol.formatRemaining(remaining))
                                .monospacedDigit()
                                .foregroundStyle(.orange)
                        }
                    }
                }
                statusRow(
                    "当前窗口 / 桌面",
                    model.selectedRemoteWindow?.label ?? model.fastResumeStandbyWindowName ?? "尚未选择窗口或桌面"
                )
                statusRow(
                    "控制租约",
                    model.controlLease != nil ? "已授予控制租约" : (enablesWindowControl ? "未持有租约" : "只读模式")
                )
                statusRow(
                    "壁纸状态",
                    sharesWallpaper ? model.hostWallpaperStatus : "未启用壁纸共享"
                )
                statusRow(
                    "豆包语音输入",
                    model.hostVoiceActive
                        ? "正在接收 iPhone 语音（右 Command 已触发）"
                        : (virtualMicInstalled
                            ? (enablesWindowControl ? "已就绪 · 等待远端触发" : "未允许远端操控")
                            : "未安装虚拟麦克风")
                )
                Text("断开或空闲只结束串流，不会锁定 Mac")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.top, 4)
            }
            .padding(6)
        }
    }

    private var sessionStateBadge: some View {
        let state: (title: String, color: Color) = {
            guard model.running && model.mode == "host" else {
                return ("空闲 · 未启动", .secondary)
            }
            if model.hasActiveClientConnection {
                return ("已连接 · 正在串流", .green)
            }
            if model.fastResumeStandbyExpiresAt != nil {
                return ("快速恢复待命", .orange)
            }
            return ("空闲 · 等待客户端连接", .blue)
        }()
        return HStack(spacing: 6) {
            Circle()
                .fill(state.color)
                .frame(width: 8, height: 8)
            Text(state.title)
                .font(.headline)
        }
    }

    private func statusRow(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    private func syncModelPreferences() {
        let quality = StreamQuality(rawValue: streamQuality) ?? .ultraHD
        model.resolution = quality.resolution
        model.megabits = quality.megabits
        model.sharesMainDisplay = sharesMainDisplay
        model.enablesWindowControl = enablesWindowControl
        model.enablesWindowLayout = enablesWindowLayout
        model.sharesWallpaper = sharesWallpaper
        model.fastResumeRetentionMinutes = fastResumeRetentionMinutes
        model.suspendsToStandbyOnDisconnect = fastResumeRetentionMinutes > 0
        if fastResumeRetentionMinutes == 0, model.fastResumeStandbyExpiresAt != nil {
            model.clearFastResumeSession()
        }
    }

    private func refreshPermissions() {
        screenCaptureGranted = CGPreflightScreenCaptureAccess()
        accessibilityGranted = AXIsProcessTrusted()
        virtualMicInstalled = MacVirtualMicDiscovery.isInstalled
    }

    private func installVirtualMicDriver() {
        if let pkgURL = MacVirtualMicDiscovery.bundledInstallerPackageURL {
            NSWorkspace.shared.open(pkgURL)
        } else {
            copyVirtualMicInstallCommand()
        }
    }

    private func copyVirtualMicInstallCommand() {
        let command: String
        if let pkgURL = MacVirtualMicDiscovery.bundledInstallerPackageURL {
            let escapedPath = pkgURL.path.replacingOccurrences(of: "\"", with: "\\\"")
            command = "sudo installer -pkg \"\(escapedPath)\" -target /"
        } else {
            command = "sudo bash scripts/install-virtual-mic.sh"
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(command, forType: .string)
        copiedInstallCommand = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            copiedInstallCommand = false
        }
    }

    private static func bundledDefaultPairingCode() -> String? {
        guard let raw = Bundle.main.object(forInfoDictionaryKey: "KKRemoteDefaultPairingCode") as? String else {
            return nil
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("$(") else {
            return nil
        }
        return trimmed
    }

    private func startHostFromWorkspace() {
        syncModelPreferences()
        let trimmed = customPairingKey.trimmingCharacters(in: .whitespacesAndNewlines)
        model.startHost(pairingKey: trimmed.isEmpty ? nil : trimmed)
    }

    private func copyPairingKey() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(model.pairingKey, forType: .string)
        copiedKey = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            copiedKey = false
        }
    }
}

private enum MacHostNetworkHint {
    static func endpoints() -> [String] {
        var results: [String] = []
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else {
            return [ProcessInfo.processInfo.hostName]
        }
        defer { freeifaddrs(first) }
        var pointer: UnsafeMutablePointer<ifaddrs>? = first
        while let current = pointer {
            defer { pointer = current.pointee.ifa_next }
            let flags = Int32(current.pointee.ifa_flags)
            guard (flags & IFF_UP) != 0, (flags & IFF_LOOPBACK) == 0,
                  let addr = current.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) else { continue }
            var hostBuffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let result = getnameinfo(
                addr,
                socklen_t(addr.pointee.sa_len),
                &hostBuffer,
                socklen_t(hostBuffer.count),
                nil,
                0,
                NI_NUMERICHOST
            )
            if result == 0 {
                let ip = String(cString: hostBuffer)
                let name = String(cString: current.pointee.ifa_name)
                if !ip.hasPrefix("169.254."), !results.contains(where: { $0.contains(ip) }) {
                    results.append("\(ip) (\(name))")
                }
            }
        }
        let hostName = ProcessInfo.processInfo.hostName
        if !hostName.isEmpty {
            results.append(hostName)
        }
        return results
    }
}
#endif
