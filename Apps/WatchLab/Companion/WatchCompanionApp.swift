import SwiftUI

@main
struct WatchCompanionApp: App {
    @StateObject private var model: LabModel
    @StateObject private var preferences = ConnectionPreferences()
    @State private var fixtureStarted = false
    @State private var fixtureSelected = false
    private let fixtureMode = CommandLine.arguments.contains("--watch-input-fixture")
    private let relay: WatchRelay
    @Environment(\.scenePhase) private var phase

    init() {
        WebRTCRuntime.initialize()
        let session = LabModel()
        session.keepDecodedPreview = true
        _model = StateObject(wrappedValue: session)
        relay = WatchRelay(model: session)
    }

    var body: some Scene {
        WindowGroup {
            NavigationStack {
                Form {
                    Section("Mac") {
                        TextField("主机地址", text: $preferences.profile.host)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                        SecureField("配对码", text: $preferences.profile.pairingCode)
                        DisclosureGroup("连接设置") {
                            TextField("信令端口", text: $preferences.profile.port)
                            TextField("媒体端口", text: $preferences.profile.mediaPort)
                            Picker("媒体路径", selection: $preferences.profile.route) {
                                ForEach(MediaRoute.allCases) { Text($0.title).tag($0) }
                            }
                        }
                    }.disabled(model.running)
                    Section {
                        if model.running {
                            RemoteWindowControls(model: model)
                            if let track = model.track {
                                ColorManagedVideo(track: track).aspectRatio(
                                    model.selectedRemoteWindow.map { $0.widthPoints / max(1, $0.heightPoints) } ?? 1.6,
                                    contentMode: .fit)
                            }
                            Button("断开连接") { model.stop() }
                        } else {
                            Button("连接 Mac") {
                                guard preferences.save() else { return }
                                preferences.profile.apply(to: model)
                                model.connect()
                            }
                        }
                        Text(model.error ?? model.windowError ?? preferences.saveError ?? model.status)
                    } footer: {
                        Text("选择一个 Mac 应用窗口后，在手表上打开 KKRemote。测试时请保持此 App 在前台。")
                    }
                }.navigationTitle("KKRemote Watch Test")
            }
            .onChange(of: phase, initial: true) { _, next in
                relay.active = next == .active
                if next == .active, fixtureMode, !fixtureStarted {
                    fixtureStarted = true
                    connectFixture()
                }
                UIApplication.shared.isIdleTimerDisabled = next == .active && model.running
                if next == .background {
                    fixtureStarted = false
                    fixtureSelected = false
                    if model.running { model.stop() }
                }
            }
            .onChange(of: model.running) { _, running in
                UIApplication.shared.isIdleTimerDisabled = phase == .active && running
            }
            .onReceive(model.$remoteWindows) { windows in
                guard fixtureMode, !fixtureSelected,
                      let window = windows.first(where: { $0.title == "KKRemote Watch 输入测试" }) else { return }
                // The catalog publisher fires while LabModel is applying its snapshot.
                DispatchQueue.main.async {
                    guard !fixtureSelected, model.running, !model.catalogLoading else { return }
                    fixtureSelected = true
                    model.selectRemoteWindow(window)
                }
            }
        }
    }

    private func connectFixture() {
        var profile = preferences.profile
        let env = ProcessInfo.processInfo.environment
        if let host = env["KK_WATCH_TEST_HOST"], let port = env["KK_WATCH_TEST_PORT"],
           let key = env["KK_WATCH_TEST_KEY"] {
            profile.host = host
            profile.port = port
            profile.pairingCode = key
            profile.route = .directICE
        }
        guard profile.validationError == nil else { return }
        profile.apply(to: model)
        model.connect()
    }
}
