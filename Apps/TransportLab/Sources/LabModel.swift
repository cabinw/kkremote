import Foundation
import WebRTC
import Combine
#if os(macOS)
import AppKit
#endif

struct LabReport: Codable {
    let schemaVersion: Int
    let appVersion: String
    let build: String
    let backend: String
    let os: String
    let mode: String
    let networkLabel: String
    let actualOverlayPath: String
    let pacing: PacingMode
    let pacingParameters: String
    let playout: PlayoutMode
    let bridgeReceiveDepth: Int
    let bridgeTransport: BridgeTransportKind
    let mediaRoute: MediaRoute
    let preset: LabPreset
    let videoSource: String
    let notes: [String]
    let samples: [LabSample]
    var historyLimit: Int? = nil
    var sampleJournal: SampleJournalStatus? = nil
}

final class LabModel: ObservableObject {
    @Published var host = ""
    @Published var port = "45990"
    @Published var pairingKey = ""
    @Published var networkLabel = "Surge Ponte"
    @Published var mediaRoute = MediaRoute.ponteUDP
    @Published var mediaPort = "45991"
    @Published var resolution = "1920×1080"
    @Published var fps = 60
    @Published var megabits = 25
    @Published var pattern = PatternKind.grid
    @Published var hdr = false
    var sdrReceiver = false
    var nativeWorkspaceDisplayID: UInt32?
    // Explicit launch diagnostics only; no client preferences or wire-format changes.
    var frameTraceDirectory: URL?
    var diagnosticHistoryLimit = 3600
    private var sampleJournal: SampleJournal<LabSample>?
    func beginSampleJournal(to url: URL) throws { sampleJournal = try SampleJournal(url: url) }
    @discardableResult func finishSampleJournal() -> Bool { sampleJournal?.finish() ?? true }
    private var diagnosticRunDirectory: URL?
    private var diagnosticDuration: Double?
    private var diagnosticStopTimer: Timer?
    init() {
        #if os(macOS)
        willTerminateObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            MainActor.assumeIsolated {
                self.hostVoiceSession.forceCleanupOnDisconnect()
            }
        }
        didWakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            MainActor.assumeIsolated {
                if self.mode == "host" && self.running && self.signal?.keepListenerAlive == true {
                    self.signal?.ensureListenerHealthy()
                }
            }
        }
        #endif
        #if os(iOS)
        let args = ProcessInfo.processInfo.arguments
        if let index = args.firstIndex(of: "--media-diagnostics-run"), index + 1 < args.count {
            let name = args[index + 1]
            if name.range(of: "^[A-Za-z0-9_-]{1,60}$", options: .regularExpression) != nil,
               let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first {
                let directory = documents.appendingPathComponent("TransportDiagnostics", isDirectory: true).appendingPathComponent(name, isDirectory: true)
                do {
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    diagnosticRunDirectory = directory
                    if args.contains("--media-frame-trace") { frameTraceDirectory = directory }
                    if let i = args.firstIndex(of: "--media-diagnostics-seconds"), i + 1 < args.count,
                       let seconds = Double(args[i + 1]), (30...3600).contains(seconds) { diagnosticDuration = seconds }
                } catch { print("MEDIA_DIAGNOSTICS_SETUP_FAILED") }
            }
        }
        #endif
    }

    deinit {
        #if os(macOS)
        if let willTerminateObserver {
            NotificationCenter.default.removeObserver(willTerminateObserver)
        }
        if let didWakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(didWakeObserver)
        }
        #endif
    }
    @Published var captureWindowID: UInt32? = nil
    #if os(macOS)
    @Published var captureWindows: [CaptureWindow] = []
    func refreshCaptureWindows() {
        Task { @MainActor in
            do { captureWindows = try await WindowCaptureSource.windows() }
            catch { self.error = "无法列出窗口：\(error.localizedDescription)；请检查系统屏幕录制权限" }
        }
    }
    #endif
    var bridgeReceiveDepth = 16
    @Published var bridgeTransport = BridgeTransportKind.network
    @Published var running = false
    @Published var status = "准备连接"
    @Published var error: String?
    @Published var sample = LabSample()
    @Published var track: RTCVideoTrack?
    @Published var exportedReport: URL?
    @Published var mode = "viewer"
    @Published private(set) var lastSampleAt: Date?
    @Published private(set) var connectedHost = ""
    @Published private(set) var connectedNetworkLabel = ""
    private var signal: SignalTransport?
    private var engine: PeerEngine?
    private var demoHost: LabModel?
    private var samples: [LabSample] = []
    private var activePreset = LabPreset()
    private var activeRoute = MediaRoute.ponteUDP
    private var activeBridgeTransport = BridgeTransportKind.network
    private var activeReceiveDepth = 16
    private var activeVideoSource = "synthetic"
    private var generation = UUID()
    private var engineGeneration = UUID()
    private var windowSession = ""
    private var expectedMediaSession: String?
    private var activeHDR = false
    private var catalogRequestID: String?
    private var pendingWindowRequest: String?
    private var pendingWindowTarget: RemoteWindow?
    private var previewRequestID: String?
    @Published private(set) var miniPadPreview: MiniPadPreview?
    @Published private(set) var miniPadControlSupported = false
    private var miniPadActive = false
    @Published private(set) var remoteCursor: RemoteCursorShape?
    @Published private(set) var textInputActivationID = 0
    private var remoteCursorPNGCache: [String: Data] = [:]
    private var hoverPoint: CGPoint?
    private var hoverWork: DispatchWorkItem?
    private var lastHoverSentAt: TimeInterval = 0
    @Published private(set) var physicalKeyboardSupported = false
    @Published private(set) var windowShortcutsSupported = false
    var sharesMainDisplay = false
    var requestsMainDisplay = false
    var enablesWindowControl = false
    var sharesWallpaper = true
    var fastResumeRetentionMinutes: Int = 0
    var suspendsToStandbyOnDisconnect: Bool = true
    @Published private(set) var wallpaperJPEG: Data?
    @Published private(set) var wallpaperSupported = false
    @Published private(set) var remoteHostDisplayName: String?
    @Published private(set) var hostWallpaperStatus = "等待连接"
    @Published private(set) var fastResumeSupported = false
    @Published private(set) var fastResumeTTLSeconds = HostResumeSessionStore.defaultTTLSeconds
    @Published private(set) var isFastResuming = false
    @Published private(set) var hasActiveClientConnection = false
    @Published private(set) var fastResumeStandbyExpiresAt: Date?
    @Published private(set) var fastResumeStandbyWindowName: String?
    private let wallpaperAssembler = WallpaperChunkAssembler()
    private let resumeStore = HostResumeSessionStore()
    private var hostResumeToken: String?
    private var clientResumeToken: String?
    private var pendingResumeRequestID: String?
    private var resumeTimeout: DispatchWorkItem?
    private var resumeGraceWork: DispatchWorkItem?
    private var resumeExpiryWork: DispatchWorkItem?
    private var explicitDisconnectInProgress = false
    private var lastHostCatalog: [RemoteWindow] = []
    private var lastHostIcons: [String: Data] = [:]
    private var lastHostDockOrder: [String] = []
    @Published private(set) var windowControlSupported = false
    @Published private(set) var controlLease: String?
    @Published private(set) var controlState: WindowControlState?
    @Published private(set) var controlError: String?
    @Published private(set) var directKeyboardSupported = false
    @Published private(set) var inputQueueCount = 0
    private var queuedInputs:[WindowMessage] = []
    @Published private(set) var inputAcknowledged = 0
    private var inputSequence = 0
    private var scrollPoint=CGPoint.zero
    private var scrollDelta=CGSize.zero
    private var scrollWork:DispatchWorkItem?
    private var inputPending: [String:(lease: String, kind: String)] = [:]
    private var mayHaveActiveDrag = false
    private var inputTimers: [String:DispatchWorkItem] = [:]
    var canControl: Bool { windowControlSupported && controlLease != nil && !windowBusy && running && sample.framesDecoded > 0 && selectedRemoteWindow != nil }
    var enablesWindowLayout = false
    @Published private(set) var windowLayoutSupported = false
    private var desiredWindowViewport: WindowViewport?
    private var appliedWindowViewport: WindowViewport?
    private var pendingWindowViewport: WindowViewport?
    private var layoutDebounce: DispatchWorkItem?
    private var hostMediaStopped = false
    private var viewerMediaStopped = false
    private var windowTimeout: DispatchWorkItem?
    @Published private(set) var windowSupported = false
    @Published private(set) var remoteDockOrder: [String] = []
    @Published private(set) var remoteAppIcons: [String: Data] = [:]
    @Published private(set) var remoteWindows: [RemoteWindow] = []
    @Published private(set) var selectedRemoteWindow: RemoteWindow?
    @Published private(set) var windowBusy = false
    @Published private(set) var catalogLoading = false
    @Published private(set) var windowError: String?
    @Published private(set) var windowStatus = "连接后可查看远端窗口"
    @Published private(set) var voiceInputSupported = false
    @Published private(set) var voiceMicInstalledOnHost: Bool? = nil
    @Published private(set) var remoteVoiceActive = false
    @Published private(set) var remoteVoiceLevel: Double = 0
    @Published private(set) var remoteVoiceError: String? = nil
    @Published private(set) var hostVoiceActive = false
    @Published var desktopAudioEnabled: Bool = true {
        didSet {
            #if os(iOS)
            desktopAudioPlayer.setMuted(!desktopAudioEnabled)
            #endif
        }
    }
    #if os(macOS)
    private let windowCatalog = HostWindowCatalog()
    private let wallpaperProvider = HostWallpaperProvider()
    private var wallpaperPushTask: Task<Void, Never>?
    private var sentWallpaperForSession: String?
    private lazy var localHostDisplayName: String = Host.current().localizedName ?? ProcessInfo.processInfo.hostName
    private var previewCapture: Task<Void, Never>?
    private var dockCatalogMonitor: Task<Void, Never>?
    private var displayPointer: HostDisplayPointer?
    private var hostControl: HostWindowControl?
    private let cursorTracker = HostCursorTracker()
    private var cursorMonitorTask: Task<Void, Never>?
    private let hostVoiceSession = MacHostVoiceSession()
    private var willTerminateObserver: NSObjectProtocol?
    private var didWakeObserver: NSObjectProtocol?
    #elseif os(iOS)
    private let desktopAudioPlayer = IOSDesktopAudioPlayer()
    private var voiceInputEngine: IOSVoiceInputEngine?
    private var voiceOperationTask: Task<Void, Never>?
    private var isStartingVoice = false
    #endif

    var preferredFrontmostWindow: RemoteWindow? {
        let appWindows = remoteWindows.filter { $0.displayID == nil }
        if let front = appWindows.first(where: { $0.frontmost == true }) {
            return front
        }
        if let lowestZ = appWindows.filter({ $0.zOrder != nil }).min(by: { ($0.zOrder ?? Int.max) < ($1.zOrder ?? Int.max) }) {
            return lowestZ
        }
        return appWindows.first
    }
    var decodedFrames: Int { engine?.frameCounter.received ?? 0 }
    var keepDecodedPreview = false
    #if os(macOS)
    func saveDecodedPreview(to url: URL) throws {
        guard let engine else { throw LabError.message("接收会话未运行") }
        try engine.frameCounter.savePreview(to: url)
    }
    #endif

    var preset: LabPreset {
        let size = resolution.split(separator: "×").compactMap { Int($0) }
        return LabPreset(width: size.first ?? 1920, height: size.last ?? 1080, fps: fps, megabits: megabits, pattern: pattern)
    }

    func startHost(pairingKey: String? = nil) { start(isHost: true, hostKey: pairingKey) }
    func connect() { start(isHost: false) }

    func requestWallpaper() {
        guard running, mode != "host", windowSupported, wallpaperSupported, !windowSession.isEmpty else { return }
        sendWindow(WindowMessage(action: "wallpaper", requestID: UUID().uuidString))
    }

    func suspendForFastResume() -> FastResumeTicket? {
        guard running, mode != "host", fastResumeSupported,
              !windowSession.isEmpty, let resumeToken = clientResumeToken, !resumeToken.isEmpty else {
            return nil
        }
        let ticket = FastResumeTicket(
            host: connectedHost.isEmpty ? host : connectedHost,
            port: port,
            mediaPort: mediaPort,
            pairingKey: pairingKey,
            mediaRoute: activeRoute,
            bridgeTransport: activeBridgeTransport,
            networkLabel: connectedNetworkLabel.isEmpty ? networkLabel : connectedNetworkLabel,
            windowSession: windowSession,
            resumeToken: resumeToken,
            selectedWindow: selectedRemoteWindow,
            hostDisplayName: remoteHostDisplayName,
            ttlSeconds: fastResumeTTLSeconds,
            suspendedAt: Date()
        )
        let retiringSignal = signal
        let session = windowSession
        let windowID = selectedRemoteWindow?.id
        let media = expectedMediaSession
        signal = nil
        stop()
        if let retiringSignal {
            retiringSignal.send(SignalMessage(
                type: "window",
                session: session,
                window: WindowMessage(
                    action: "suspend",
                    requestID: UUID().uuidString,
                    windowID: windowID,
                    mediaSession: media,
                    resumeToken: resumeToken
                )
            )) {
                retiringSignal.stop()
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                retiringSignal.stop()
            }
        }
        return ticket
    }

    func fastResume(with ticket: FastResumeTicket, viewport: WindowViewport?) {
        let savedWallpaper = wallpaperJPEG
        host = ticket.host
        port = ticket.port
        mediaPort = ticket.mediaPort
        pairingKey = ticket.pairingKey
        mediaRoute = ticket.resolvedMediaRoute
        bridgeTransport = ticket.resolvedBridgeTransport
        networkLabel = ticket.networkLabel
        if ticket.isExpired() {
            connect()
            wallpaperJPEG = savedWallpaper
            remoteHostDisplayName = ticket.hostDisplayName
            return
        }
        start(isHost: false, resumeTicket: ticket, resumeViewport: viewport, preservedWallpaper: savedWallpaper)
    }

    func disconnectGracefully() {
        guard running, mode != "host", !windowSession.isEmpty, let retiringSignal = signal else {
            stop()
            return
        }
        let session = windowSession
        let windowID = selectedRemoteWindow?.id
        let media = expectedMediaSession
        signal = nil
        stop()
        retiringSignal.send(SignalMessage(
            type: "window",
            session: session,
            window: WindowMessage(
                action: "disconnect",
                requestID: UUID().uuidString,
                windowID: windowID,
                mediaSession: media
            )
        )) {
            retiringSignal.stop()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            retiringSignal.stop()
        }
    }

    func clearFastResumeSession() {
        resumeGraceWork?.cancel()
        resumeGraceWork = nil
        resumeExpiryWork?.cancel()
        resumeExpiryWork = nil
        resumeStore.clear()
        fastResumeStandbyExpiresAt = nil
        fastResumeStandbyWindowName = nil
        if mode == "host", running, !hasActiveClientConnection {
            status = "等待连接"
        }
    }

    private func start(
        isHost: Bool,
        hostKey: String? = nil,
        resumeTicket: FastResumeTicket? = nil,
        resumeViewport: WindowViewport? = nil,
        preservedWallpaper: Data? = nil
    ) {
        stop(); error = nil; samples.removeAll(); sample = LabSample(); exportedReport = nil
        lastSampleAt = nil
        connectedHost = host; connectedNetworkLabel = networkLabel
        guard let portNumber = UInt16(port), portNumber > 0 else { error = "端口应为 1–65535"; return }
        guard let mediaPortNumber = UInt16(mediaPort), mediaPortNumber > 0 else { error = "媒体端口应为 1–65535"; return }
        activePreset = preset; activeRoute = mediaRoute
        activeBridgeTransport = bridgeTransport; activeReceiveDepth = bridgeReceiveDepth
        activeHDR = hdr
        if let resumeTicket {
            windowSession = resumeTicket.windowSession
            clientResumeToken = resumeTicket.resumeToken
            remoteHostDisplayName = resumeTicket.hostDisplayName
            fastResumeTTLSeconds = resumeTicket.ttlSeconds
            wallpaperJPEG = preservedWallpaper
            isFastResuming = true
            if let resumeViewport, resumeViewport.isValid {
                desiredWindowViewport = resumeViewport
            }
        } else {
            windowSession = isHost ? UUID().uuidString : ""
            if isHost && fastResumeRetentionMinutes > 0 {
                hostResumeToken = try? HostResumeSessionStore.generateToken()
            }
        }
        activeVideoSource = isHost ? (captureWindowID == nil ? "synthetic" : "window") : "remote"
        mode = isHost ? "host" : "viewer"
        let token = UUID(); generation = token
        do {
            if isHost { pairingKey = try hostKey ?? SignalTransport.newPairingKey() }
            let signal = SignalTransport()
            if isHost {
                signal.keepListenerAlive = suspendsToStandbyOnDisconnect
                signal.onClientDisconnected = { [weak self] reason in
                    guard let self, self.generation == token else { return }
                    self.handleHostClientDisconnected(reason: reason)
                }
                signal.onClientReplaced = { [weak self] in
                    guard let self, self.generation == token else { return }
                    self.handleHostClientReplaced()
                }
            }
            self.signal = signal
            if resumeTicket == nil {
                try makeEngine(isHost: isHost)
            }
            signal.onMessage = { [weak self] message in
                guard let self, self.generation == token else { return }
                self.receiveSignal(message)
            }
            signal.onReady = { [weak self] in
                guard let self, self.generation == token else { return }
                if let resumeTicket {
                    let requestID = UUID().uuidString
                    self.pendingResumeRequestID = requestID
                    self.signal?.send(FastResumeProtocol.makeResumeSignal(
                        ticket: resumeTicket,
                        requestID: requestID,
                        viewport: resumeViewport
                    ))
                    self.armResumeTimeout(token: token)
                } else if isHost {
                    self.hasActiveClientConnection = true
                    self.explicitDisconnectInProgress = false
                    if self.resumeStore.activeEntry() != nil {
                        self.scheduleResumeGraceOffer(token: token)
                    } else if self.engine != nil, self.expectedMediaSession == nil, self.selectedRemoteWindow == nil {
                        self.engine?.startOffer()
                    } else {
                        self.fallbackHostToFreshOffer()
                    }
                }
            }
            signal.onStatus = { [weak self] value in
                guard let self, self.generation == token else { return }; self.status = value
            }
            signal.onFailure = { [weak self] value in
                guard let self, self.generation == token else { return }
                self.stop(); self.error = value; self.status = "连接已结束"
            }
            if isHost { try signal.listen(key: pairingKey, port: portNumber) }
            else { try signal.connect(host: host, key: pairingKey, port: portNumber) }
            running = true; status = isHost ? "正在启动测试源" : (resumeTicket != nil ? "正在快速恢复连接…" : "连接配对信令…")
            if !isHost, let diagnosticDuration {
                diagnosticStopTimer = Timer.scheduledTimer(withTimeInterval: diagnosticDuration, repeats: false) { [weak self] _ in
                    guard let self, self.generation == token else { return }; self.stop()
                }
            }
        } catch { stop(); self.error = error.localizedDescription }
    }

    private func makeEngine(isHost: Bool) throws {
        let token = generation, mediaToken = UUID()
        engineGeneration = mediaToken
        guard let mediaPortNumber = UInt16(mediaPort) else { throw LabError.message("无效媒体端口") }
        let engine = try PeerEngine(isHost: isHost, preset: activePreset, route: activeRoute,
            endpointHost: connectedHost, mediaPort: mediaPortNumber, receiveDepth: activeReceiveDepth,
            bridgeTransport: activeBridgeTransport, captureWindowID: isHost ? captureWindowID : nil,
            captureDisplayID: isHost ? selectedRemoteWindow?.displayID : nil,
            expectedWindowProcessID: isHost ? selectedRemoteWindow?.processID : nil,
            nativeWindowPixels:isHost && enablesWindowLayout, windowViewport:isHost ? pendingWindowViewport:nil,
            requiresNativeClientPixels:isHost && nativeWorkspaceDisplayID != nil,
            capturesDesktopAudio: isHost,
            hdr: activeHDR, sdrReceiver: sdrReceiver,
            traceDirectory: frameTraceDirectory)
        self.engine = engine
        #if os(macOS)
        if isHost {
            let voiceSession = self.hostVoiceSession
            engine.onVoiceAudioData = { data in
                voiceSession.receiveAudioPacket(data)
            }
        }
        #elseif os(iOS)
        if !isHost {
            let player = self.desktopAudioPlayer
            player.start(muted: !desktopAudioEnabled, suspendedForVoice: remoteVoiceActive || isStartingVoice)
            engine.onDesktopAudioData = { [weak player] data in
                player?.receivePacket(data)
            }
        }
        #endif
        if keepDecodedPreview { engine.frameCounter.enablePreview() }
        engine.onSignal = { [weak self] original in
            guard let self, self.generation == token, self.engineGeneration == mediaToken else { return }
            var message = original
            if isHost && message.type == "offer" {
                message.windowProtocol = WindowMessage.version; message.windowSession = self.windowSession
                message.windowLayout = self.enablesWindowLayout
                message.physicalKeyboard = self.enablesWindowControl
                message.windowShortcuts = self.enablesWindowControl
                message.windowControl = self.enablesWindowControl
                message.windowKeyboard = self.enablesWindowControl
                message.miniPadControl = self.enablesWindowControl
                message.wallpaperSupported = self.sharesWallpaper
                message.voiceInputSupported = self.enablesWindowControl ? true : nil
                #if os(macOS)
                message.hostDisplayName = self.localHostDisplayName
                #endif
                if self.fastResumeRetentionMinutes > 0 {
                    if self.hostResumeToken == nil {
                        self.hostResumeToken = try? HostResumeSessionStore.generateToken()
                    }
                    message.fastResumeSupported = true
                    message.fastResumeTTLSeconds = self.fastResumeRetentionMinutes * 60
                    message.resumeToken = self.hostResumeToken
                }
            }
            self.signal?.send(message)
        }
        engine.onStatus = { [weak self] value in
            guard let self, self.generation == token, self.engineGeneration == mediaToken else { return }
            self.status = value
        }
        engine.onFailure = { [weak self] value in
            guard let self, self.generation == token, self.engineGeneration == mediaToken else { return }
            self.handleHostEngineFailure(reason: value)
        }
        engine.onSourceFailure = { [weak self] value in
            guard let self, self.generation == token, self.engineGeneration == mediaToken else { return }
            guard isHost, self.windowSupported else { self.stop(); self.error = value; return }
            self.windowTimeout?.cancel(); self.pendingWindowRequest = nil
            self.windowBusy = false; self.selectedRemoteWindow = nil; self.captureWindowID = nil
            self.activeVideoSource = "none"
            self.stopMedia { [weak self] in
                guard let self, self.generation == token else { return }
                self.sendWindow(WindowMessage(action: "unavailable", requestID: UUID().uuidString,
                    error: "窗口已关闭或捕获中断，请选择其他窗口"))
            }
        }
        engine.onTrack = { [weak self] track in
            guard let self, self.generation == token, self.engineGeneration == mediaToken else { return }
            self.track = track
        }
        engine.onSample = { [weak self] value in
            guard let self, self.generation == token, self.engineGeneration == mediaToken else { return }
            self.sample = value; self.lastSampleAt = Date(); self.samples.append(value)
            self.sampleJournal?.append(value)
            if self.samples.count > self.diagnosticHistoryLimit { self.samples.removeFirst(self.samples.count - self.diagnosticHistoryLimit) }
            if !isHost, value.framesDecoded > 0, self.selectedRemoteWindow != nil {
                self.windowStatus = "正在观看 · 只读"
            }
        }
    }

    private func receiveSignal(_ message: SignalMessage) {
        if mode == "host", message.type == "resume" {
            handleHostResumeRequest(message)
            return
        }
        if message.type == "window" {
            guard windowSession == message.session, let command = message.window else { return }
            receiveWindow(command); return
        }
        // Media generations are replaced only by the authenticated window transaction.
        // Late SDP/candidates from the previous stream cannot bind the next window.
        if let expectedMediaSession, expectedMediaSession != message.session { return }
        expectedMediaSession = message.session
        if mode != "host", message.type == "offer", message.windowProtocol == WindowMessage.version,
           let session = message.windowSession, !session.isEmpty {
            let wasResuming = isFastResuming && session != windowSession
            if wasResuming {
                resumeTimeout?.cancel(); resumeTimeout = nil
                pendingResumeRequestID = nil
                isFastResuming = false
                windowSupported = false
            }
            let first = !windowSupported
            windowSession = session; windowSupported = true
            windowLayoutSupported = message.windowLayout == true
            windowControlSupported = message.windowControl == true
            physicalKeyboardSupported = message.physicalKeyboard == true
            windowShortcutsSupported = message.windowShortcuts == true
            directKeyboardSupported = message.windowKeyboard == true
            miniPadControlSupported = message.miniPadControl == true
            wallpaperSupported = message.wallpaperSupported == true
            voiceInputSupported = message.voiceInputSupported == true
            if let hostName = message.hostDisplayName, !hostName.isEmpty {
                remoteHostDisplayName = hostName
            }
            fastResumeSupported = message.fastResumeSupported == true
            if let ttl = message.fastResumeTTLSeconds, ttl > 0 {
                fastResumeTTLSeconds = ttl
            }
            if let token = message.resumeToken, !token.isEmpty {
                clientResumeToken = token
            }
            if engine == nil {
                try? makeEngine(isHost: false)
            }
            windowStatus = "可选择远端窗口 · 只读"
            if first { refreshRemoteWindows() }
        }
        if mode != "host", engine == nil, message.type == "offer" {
            try? makeEngine(isHost: false)
        }
        engine?.receive(message)
    }

    private func sendWindow(_ command: WindowMessage) {
        signal?.send(SignalMessage(type: "window", session: windowSession, window: command))
    }

    func refreshRemoteWindows() {
        guard running, mode != "host", windowSupported, !catalogLoading, !windowBusy else { return }
        catalogLoading = true; windowError = nil
        let request = UUID().uuidString
        catalogRequestID = request
        sendWindow(WindowMessage(action: "list", requestID: request, includeDesktop: requestsMainDisplay ? true : nil, includeAppIcons: requestsMainDisplay ? true : nil, includeDockOrder: requestsMainDisplay ? true : nil))
        let token = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
            guard let self, self.generation == token, self.catalogLoading, self.catalogRequestID == request else { return }
            self.catalogLoading = false; self.windowError = "窗口目录请求超时，请刷新重试"
        }
    }

    func queueInputScroll(point:CGPoint,delta:CGSize) {
        guard canControl else { return }
        scrollPoint=point;scrollDelta.width += delta.width;scrollDelta.height += delta.height
        guard scrollWork == nil else { return }
        let work=DispatchWorkItem { [weak self] in self?.flushInputScroll() }
        scrollWork=work;DispatchQueue.main.asyncAfter(deadline:.now()+0.05,execute:work)
    }
    func flushInputScroll() {
        scrollWork?.cancel();scrollWork=nil
        let delta=scrollDelta;scrollDelta = .zero
        guard delta != .zero else { return }
        sendInput(kind:"scroll",x:scrollPoint.x,y:scrollPoint.y,dx:max(-1000,min(1000,delta.width)),dy:max(-1000,min(1000,delta.height)))
    }

    func remoteCursorPNG(for shape: RemoteCursorShape) -> Data? {
        shape.pngData ?? remoteCursorPNGCache[shape.id]
    }

    func queuePointerHover(point: CGPoint) {
        guard canControl, let window = selectedRemoteWindow, window.displayID != nil, miniPadControlSupported else { return }
        hoverPoint = point
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastHoverSentAt >= 0.025 {
            flushPointerHover()
        } else if hoverWork == nil {
            let work = DispatchWorkItem { [weak self] in
                self?.flushPointerHover()
            }
            hoverWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.025, execute: work)
        }
    }

    private func flushPointerHover() {
        hoverWork?.cancel()
        hoverWork = nil
        guard let point = hoverPoint else { return }
        hoverPoint = nil
        guard canControl, let window = selectedRemoteWindow, window.displayID != nil,
              miniPadControlSupported, let media = expectedMediaSession, let lease = controlLease else { return }
        lastHoverSentAt = ProcessInfo.processInfo.systemUptime
        sendWindow(WindowMessage(
            action: "pointerHover",
            requestID: UUID().uuidString,
            windowID: window.id,
            mediaSession: media,
            controlLease: lease,
            pointerX: point.x,
            pointerY: point.y
        ))
    }
    func setMiniPadActive(_ active: Bool) {
        guard miniPadActive != active else { return }
        miniPadActive = active
        if !active {
            previewRequestID = nil
            miniPadPreview = nil
        }
        sendMiniPadDesktopMode()
    }

    private func sendMiniPadDesktopMode() {
        guard mode != "host", miniPadControlSupported, let window = selectedRemoteWindow,
              window.displayID != nil, let media = expectedMediaSession, let lease = controlLease else { return }
        sendWindow(WindowMessage(action: "miniPadMode", requestID: UUID().uuidString, windowID: window.id,
                                 mediaSession: media, viewport: miniPadActive ? desiredWindowViewport : nil,
                                 controlLease: lease, miniPadActive: miniPadActive))
    }

    @discardableResult func sendMiniPadShortcut(_ shortcut: String) -> Bool {
        sendInput(kind: "systemShortcut", key: shortcut)
    }

    @discardableResult func activateRemoteApp(_ app: RemoteWindow) -> Bool {
        sendInput(kind: "activateApp", key: app.applicationID, processID: app.processID, windowNumber: app.number)
    }

    @discardableResult func sendInput(kind:String,x:Double? = nil,y:Double? = nil,dx:Double? = nil,dy:Double? = nil,text:String? = nil,key:String? = nil,modifiers:[String]? = nil,processID:Int32? = nil,windowNumber:UInt32? = nil,id:String = UUID().uuidString) -> Bool {
        guard canControl,let lease=controlLease,let window=selectedRemoteWindow,let media=expectedMediaSession else { return false }
        if WindowInput.miniPadKinds.contains(kind), !miniPadControlSupported { return false }
        if controlError != nil,window.displayID == nil,["insertText","key"].contains(kind) { return false }
        if ["insertText","key","focus"].contains(kind),!directKeyboardSupported || (window.displayID != nil && (!physicalKeyboardSupported || (kind == "insertText" && !miniPadControlSupported))) { controlError="远端尚不支持直接键盘输入";return false }
        guard queuedInputs.count < 128,queuedInputs.reduce(0,{$0+($1.input?.text?.utf16.count ?? 0)})+(text?.utf16.count ?? 0)<=8192 else {
            failInput("输入积压，已暂停键盘，请重新点击窗口");return false
        }
        inputSequence += 1
        let input=WindowInput(lease:lease,sequence:inputSequence,kind:kind,x:x,y:y,dx:dx,dy:dy,text:text,focus:controlState?.focus ?? "pending",key:key,modifiers:modifiers,processID:processID,windowNumber:windowNumber)
        guard input.valid(width:window.widthPoints,height:window.heightPoints) else { failInput("输入内容超出限制，未发送");return false }
        controlError=nil
        WindowMessage(action:"input",requestID:id,windowID:window.id,mediaSession:media,input:input).enqueueInput(in: &queuedInputs)
        inputQueueCount=queuedInputs.count+inputPending.count
        sendNextInput();return true
    }
    private func sendNextInput() {
        guard inputPending.isEmpty,!queuedInputs.isEmpty,canControl,let lease=controlLease else { return }
        var command=queuedInputs.removeFirst()
        guard command.input?.lease == lease else { failInput("窗口已切换，输入已取消");return }
        let isDesktop = selectedRemoteWindow?.displayID != nil
        if ["insertText","key"].contains(command.input?.kind ?? ""),!isDesktop,controlState?.focus == nil {
            failInput("请先点击桌面输入位置或重新打开键盘");return
        }
        command.input?.focus = isDesktop ? (controlState?.focus ?? "desktop") : controlState?.focus
        let id=command.requestID
        let kind = command.input?.kind ?? ""
        if kind == "dragBegin" { mayHaveActiveDrag = true }
        inputPending[id] = (lease, kind)
        inputQueueCount=queuedInputs.count+1
        sendWindow(command)
        let token=generation
        let timeout=DispatchWorkItem { [weak self] in
            guard let self,self.generation == token,self.inputPending.removeValue(forKey:id) != nil else { return }
            self.inputTimers[id]=nil
            self.failInput("输入回执超时，已暂停；未自动重发")
        }
        inputTimers[id]=timeout;DispatchQueue.main.asyncAfter(deadline:.now()+5,execute:timeout)
    }
    // A timeout or failed input discards queued events, which can include the only mouse-up.
    // Release the current lease on the reliable stream. The Host idle timeout also covers signal loss.
    private func releaseAbandonedDrag() {
        guard mayHaveActiveDrag else { return }
        mayHaveActiveDrag = false
        guard mode != "host", let lease = controlLease, let window = selectedRemoteWindow, let media = expectedMediaSession else { return }
        inputSequence += 1
        let cancel = WindowInput(lease: lease, sequence: inputSequence, kind: "dragCancel")
        sendWindow(WindowMessage(action: "input", requestID: UUID().uuidString, windowID: window.id,
                                 mediaSession: media, input: cancel))
    }

    private func failInput(_ message:String) {
        releaseAbandonedDrag()
        queuedInputs.removeAll();controlState=nil
        inputPending.removeAll();inputTimers.values.forEach{$0.cancel()};inputTimers.removeAll()
        inputQueueCount=0;controlError=message
    }
    private func resetControl() {
        releaseAbandonedDrag()
        scrollWork?.cancel();scrollWork=nil;scrollDelta = .zero
        hoverWork?.cancel(); hoverWork = nil; hoverPoint = nil; lastHoverSentAt = 0
        remoteCursor = nil; remoteCursorPNGCache.removeAll(); textInputActivationID = 0
        #if os(macOS)
        cursorMonitorTask?.cancel(); cursorMonitorTask = nil
        if Thread.isMainThread {
            MainActor.assumeIsolated { cursorTracker.reset() }
        } else {
            Task { @MainActor [weak self] in self?.cursorTracker.reset() }
        }
        displayPointer?.invalidate();displayPointer=nil;hostControl?.invalidate();hostControl=nil
        if mode == "host" {
            if Thread.isMainThread {
                MainActor.assumeIsolated { hostVoiceSession.forceCleanupOnDisconnect() }
            } else {
                Task { @MainActor [weak self] in self?.hostVoiceSession.forceCleanupOnDisconnect() }
            }
            hostVoiceActive = false
        }
        #elseif os(iOS)
        stopIOSVoiceInputImmediately()
        #endif
        remoteVoiceActive = false; remoteVoiceLevel = 0; remoteVoiceError = nil
        controlLease=nil;controlState=nil;controlError=nil;queuedInputs.removeAll();inputQueueCount=0
        inputPending.removeAll();inputTimers.values.forEach{$0.cancel()};inputTimers.removeAll();inputSequence=0
    }

    func updateWindowViewport(_ size: CGSize, displayScale: Double? = nil) {
        let next=WindowViewport(width:Double(size.width.rounded()),height:Double(size.height.rounded()),displayScale:displayScale)
        guard next.isValid,desiredWindowViewport != next else { return }
        desiredWindowViewport=next
        if miniPadActive { sendMiniPadDesktopMode() }
        scheduleWindowLayout()
    }

    private func scheduleWindowLayout() {
        layoutDebounce?.cancel()
        let work=DispatchWorkItem { [weak self] in
            guard let self,self.running,self.mode != "host",self.windowLayoutSupported,
                  !self.windowBusy,!self.catalogLoading,let window=self.selectedRemoteWindow, window.displayID == nil,
                  let size=self.desiredWindowViewport,size != self.appliedWindowViewport else { return }
            self.windowBusy=true;self.windowError=nil
            self.windowStatus="正在适配窗口…"
            let request=UUID().uuidString
            self.pendingWindowRequest=request;self.pendingWindowViewport=size
            self.sendWindow(WindowMessage(action:"resize",requestID:request,windowID:window.id,viewport:size))
            self.armWindowTimeout(request)
        }
        layoutDebounce=work
        DispatchQueue.main.asyncAfter(deadline:.now()+0.35,execute:work)
    }

    func selectRemoteWindow(_ window: RemoteWindow?, wantsMiniPadPreview: Bool = false) {
        guard running, mode != "host", windowSupported, !windowBusy, !catalogLoading else { return }
        windowBusy = true; windowError = nil
        windowStatus = window == nil ? "正在停止观看…" : "正在切换窗口…"
        let request = UUID().uuidString
        pendingWindowRequest = request
        previewRequestID = wantsMiniPadPreview && miniPadActive && window != nil ? request : nil
        miniPadPreview = nil
        pendingWindowViewport = window != nil && window?.displayID == nil && windowLayoutSupported ? desiredWindowViewport : nil
        sendWindow(WindowMessage(action: window == nil ? "unsubscribe" : "select", requestID: request, windowID: window?.id,
                                 viewport: pendingWindowViewport, wantsMiniPadPreview: previewRequestID != nil ? true : nil))
        armWindowTimeout(request)
    }

    private func armWindowTimeout(_ request: String) {
        windowTimeout?.cancel()
        let token = generation
        let timeout = DispatchWorkItem { [weak self] in
            guard let self, self.generation == token, self.pendingWindowRequest == request else { return }
            // Do not resume uncertain old content after a half-completed transaction.
            self.stop(); self.error = "窗口切换超时，请重新连接主机"
        }
        windowTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 20, execute: timeout)
    }

    private func stopMedia(completion: @escaping () -> Void) {
        #if os(macOS)
        previewCapture?.cancel(); previewCapture = nil
        cursorMonitorTask?.cancel(); cursorMonitorTask = nil
        #elseif os(iOS)
        desktopAudioPlayer.stop()
        #endif
        miniPadPreview = nil
        resetControl()
        engineGeneration = UUID(); expectedMediaSession = nil
        track = nil; sample = LabSample(); lastSampleAt = nil
        // Peer statistics restart at zero for each selected window. Keep reports
        // within one media generation so rates/deltas never span that reset.
        samples.removeAll()
        let old = engine; engine = nil
        if let old { old.stop(completion: completion) } else { completion() }
    }

    private func receiveWindow(_ command: WindowMessage) {
        guard command.version == WindowMessage.version else {
            windowError = "远端窗口协议版本不兼容"; return
        }
        if mode == "host" { windowSupported = true; receiveHostWindow(command); return }
        switch command.action {
        case "inputResult":
            guard let pending=inputPending.removeValue(forKey:command.requestID),pending.lease == controlLease else { return }
            inputTimers.removeValue(forKey:command.requestID)?.cancel()
            if let error=command.error { failInput(error);return }
            if pending.kind == "dragEnd" || pending.kind == "dragCancel" { mayHaveActiveDrag = false }
            controlError=nil
            if let state=command.controlState { controlState=state }
            if pending.kind == "click", command.controlState?.textInputActive == true {
                textInputActivationID += 1
            }
            inputAcknowledged += 1;inputQueueCount=queuedInputs.count
            sendNextInput()
        case "cursorShape":
            guard command.windowID == selectedRemoteWindow?.id,
                  command.mediaSession == expectedMediaSession,
                  let shape = command.cursor else { return }
            if let png = shape.pngData {
                if remoteCursorPNGCache[shape.id] == nil, remoteCursorPNGCache.count >= 64 {
                    remoteCursorPNGCache.removeAll()
                }
                remoteCursorPNGCache[shape.id] = png
            }
            remoteCursor = shape
        case "miniPadPreview":
            guard miniPadActive, !windowBusy,
                  let preview = command.preview(for: previewRequestID, window: selectedRemoteWindow?.id,
                                                media: expectedMediaSession) else { return }
            miniPadPreview = preview
            previewRequestID = nil
        case "miniPadModeError":
            if command.mediaSession == expectedMediaSession, command.controlLease == controlLease {
                windowError = command.error
            }
        case "catalogChanged":
            if requestsMainDisplay { refreshRemoteWindows() }
        case "catalog":
            guard command.requestID == catalogRequestID else { return }
            catalogRequestID = nil; catalogLoading = false
            remoteDockOrder = command.dockOrder ?? []
            remoteAppIcons = command.appIcons ?? [:]
            remoteWindows = Array((command.windows ?? []).prefix(256))
            windowError = command.error
            scheduleWindowLayout()
        case "error":
            guard command.requestID == pendingWindowRequest else { return }
            windowTimeout?.cancel(); pendingWindowRequest = nil; windowBusy = false
            previewRequestID = nil
            // A rejected switch keeps the old source. Reconcile any fold/viewport change made while it was busy.
            sendMiniPadDesktopMode()
            windowError = command.error ?? "窗口操作失败"
            windowStatus = selectedRemoteWindow == nil ? "请选择远端窗口" : "正在观看 · 只读"
        case "prepare":
            guard command.requestID == pendingWindowRequest else { return }
            let token = generation
            stopMedia { [weak self] in
                guard let self, self.generation == token else { return }
                self.sendWindow(WindowMessage(action: "ready", requestID: command.requestID))
            }
        case "selected":
            guard command.requestID == pendingWindowRequest else { return }
            windowTimeout?.cancel(); pendingWindowRequest = nil
            selectedRemoteWindow = command.selected; windowBusy = false
            appliedWindowViewport=pendingWindowViewport;pendingWindowViewport=nil
            windowError=command.error
            scheduleWindowLayout()
            expectedMediaSession = command.mediaSession
            controlLease=command.controlLease;controlState=command.controlState;inputSequence=0
            if miniPadActive { sendMiniPadDesktopMode() }
            if command.selected != nil {
                guard command.mediaSession != nil else { stop(); error = "主机未提供媒体会话"; return }
                windowStatus = "等待所选窗口的首帧…"
                do { try makeEngine(isHost: false) } catch { stop(); self.error = error.localizedDescription }
            } else { windowStatus = "已停止观看，可选择其他窗口" }
        case "unavailable":
            previewRequestID = nil
            windowTimeout?.cancel(); pendingWindowRequest = nil
            windowBusy = false; selectedRemoteWindow = nil
            windowError = command.error; windowStatus = "窗口不可用，请重新选择"
            stopMedia(completion: {})
        case "wallpaper":
            if let jpeg = try? wallpaperAssembler.append(command) {
                wallpaperJPEG = jpeg
            }
        case "voiceState":
            if let installed = command.voiceMicInstalled {
                voiceMicInstalledOnHost = installed
            }
            if let active = command.voiceActive {
                remoteVoiceActive = active
            }
            if let err = command.error {
                remoteVoiceError = err
                #if os(iOS)
                if !remoteVoiceActive {
                    stopIOSVoiceInputImmediately()
                }
                #endif
            } else if command.voiceActive == false {
                remoteVoiceError = nil
            }
        case "resumed":
            guard isFastResuming || command.requestID == pendingResumeRequestID else { return }
            resumeTimeout?.cancel(); resumeTimeout = nil
            pendingResumeRequestID = nil
            isFastResuming = false
            windowSupported = true
            selectedRemoteWindow = command.selected
            expectedMediaSession = command.mediaSession
            controlLease = command.controlLease
            controlState = command.controlState
            inputSequence = 0
            windowError = command.error
            if let token = command.resumeToken, !token.isEmpty {
                clientResumeToken = token
            }
            if let ttl = command.fastResumeTTLSeconds, ttl > 0 {
                fastResumeTTLSeconds = ttl
            }
            if command.selected != nil {
                guard command.mediaSession != nil else { stop(); error = "主机未提供媒体会话"; return }
                windowStatus = "正在快速恢复画面…"
                do { try makeEngine(isHost: false) } catch { stop(); self.error = error.localizedDescription }
            } else {
                windowStatus = "已恢复连接，请选择窗口"
            }
        case "resumeRejected":
            guard isFastResuming || command.requestID == pendingResumeRequestID else { return }
            resumeTimeout?.cancel(); resumeTimeout = nil
            pendingResumeRequestID = nil
            isFastResuming = false
            windowSupported = false
            windowSession = ""
            selectedRemoteWindow = nil
            expectedMediaSession = nil
            controlLease = nil
            controlState = nil
            windowError = command.error
            windowStatus = "快速恢复未命中，正在重新连接…"
        default: break
        }
    }

    #if os(macOS)
    @MainActor private func watchDockCatalog(_ baseline: Set<UInt32>?, generation token: UUID) {
        dockCatalogMonitor?.cancel()
        guard let baseline else { return }
        dockCatalogMonitor = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
                guard let self, self.generation == token else { return }
                guard !self.windowBusy, !self.catalogLoading, let current = HostWindowCatalog.visibleWindowIDs(),
                      current != baseline else { continue }
                // Retry on the next tick if the viewer was busy switching sources.
                self.sendWindow(WindowMessage(action: "catalogChanged", requestID: UUID().uuidString))
            }
        }
    }

    @MainActor private func pushCursorShapeIfChanged() {
        guard mode == "host", sharesMainDisplay, enablesWindowControl, !windowBusy,
              displayPointer != nil,
              let windowID = selectedRemoteWindow?.id,
              let media = expectedMediaSession,
              let shape = cursorTracker.nextUpdate() else { return }
        sendWindow(WindowMessage(
            action: "cursorShape",
            requestID: UUID().uuidString,
            windowID: windowID,
            mediaSession: media,
            cursor: shape
        ))
    }

    @MainActor private func startCursorMonitor(generation token: UUID) {
        cursorMonitorTask?.cancel()
        cursorMonitorTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                guard let self, self.generation == token,
                      self.displayPointer != nil, self.running, !self.windowBusy else { return }
                self.pushCursorShapeIfChanged()
            }
        }
    }
    #endif

    private func receiveHostWindow(_ command: WindowMessage) {
        #if os(macOS)
        let token = generation
        switch command.action {
        case "miniPadMode":
            guard sharesMainDisplay, enablesWindowControl, !windowBusy, let pointer = displayPointer,
                  command.windowID == selectedRemoteWindow?.id, command.mediaSession == expectedMediaSession,
                  command.controlLease == pointer.lease, let active = command.miniPadActive,
                  command.viewport?.isValid != false else { return }
            engine?.updateDesktopViewport(active ? command.viewport : nil)
            do { try pointer.setMiniPadActive(active) }
            catch {
                sendWindow(WindowMessage(action: "miniPadModeError", requestID: command.requestID, mediaSession: command.mediaSession,
                                         error: error.localizedDescription, controlLease: pointer.lease))
            }
        case "pointerHover":
            guard sharesMainDisplay, enablesWindowControl, !windowBusy, let pointer = displayPointer,
                  command.windowID == selectedRemoteWindow?.id, command.mediaSession == expectedMediaSession,
                  command.controlLease == pointer.lease, let x = command.pointerX, let y = command.pointerY else { return }
            Task { @MainActor [weak self, weak pointer] in
                guard let self, let pointer, self.generation == token, self.displayPointer === pointer, !self.windowBusy else { return }
                pointer.dispatchHover(x: x, y: y)
                self.pushCursorShapeIfChanged()
                try? await Task.sleep(for: .milliseconds(16))
                guard self.generation == token, self.displayPointer === pointer, !self.windowBusy else { return }
                self.pushCursorShapeIfChanged()
            }
        case "input":
            if let pointer=displayPointer, sharesMainDisplay, enablesWindowControl, !windowBusy,
               command.windowID == selectedRemoteWindow?.id, command.mediaSession == expectedMediaSession,
               let input=command.input {
                Task { @MainActor [weak self, weak pointer] in
                    guard let self, let pointer, self.displayPointer === pointer else { return }
                    var state: WindowControlState?, failure: String?
                    do { state = try await pointer.dispatch(input) } catch { failure = error.localizedDescription }
                    guard self.generation == token, self.displayPointer === pointer else { return }
                    self.sendWindow(WindowMessage(action: "inputResult", requestID: command.requestID, error: failure, controlState: state))
                    self.pushCursorShapeIfChanged()
                }
                return
            }
            guard enablesWindowControl,!windowBusy,let executor=hostControl,
                command.windowID == selectedRemoteWindow?.id,command.mediaSession == expectedMediaSession,let input=command.input else {
                sendWindow(WindowMessage(action:"inputResult",requestID:command.requestID,error:"当前窗口暂不可操控"));return
            }
            executor.enqueue(id:command.requestID,input:input) { [weak self,weak executor] state,error in
                guard let self,let executor,self.generation == token,self.hostControl === executor else { return }
                self.sendWindow(WindowMessage(action:"inputResult",requestID:command.requestID,error:error,controlState:state))
            }
        case "list":
            guard !catalogLoading, !windowBusy else {
                sendWindow(WindowMessage(action: "catalog", requestID: command.requestID, error: "正在切换窗口，请稍后刷新")); return
            }
            catalogLoading = true
            Task { @MainActor [weak self] in
                guard let self else { return }
                defer { if self.generation == token { self.catalogLoading = false } }
                do {
                    let watchedIDs = command.includeDockOrder == true ? HostWindowCatalog.visibleWindowIDs() : nil
                    let windows = try await self.windowCatalog.refresh(includeDesktop: self.sharesMainDisplay && command.includeDesktop == true,
                                                                       includeAppIcons: command.includeAppIcons == true)
                    guard self.generation == token else { return }
                    var reply = WindowMessage(action: "catalog", requestID: command.requestID, windows: windows)
                    var icons: [String: Data] = [:]
                    var dockOrder: [String] = []
                    if command.includeAppIcons == true {
                        if command.includeDockOrder == true {
                            dockOrder = HostWindowCatalog.dockOrder(for: windows) ?? []
                            reply.dockOrder = dockOrder
                        }
                        reply.appIcons = [:]
                        let packet = SignalMessage(type: "window", session: self.windowSession, window: reply)
                        if let baseBytes = try? JSONEncoder().encode(packet).count {
                            icons = HostWindowCatalog.appIcons(for: windows, budget: SignalTransport.maximumMessage - baseBytes)
                            reply.appIcons = icons
                        }
                    }
                    self.lastHostCatalog = windows
                    self.lastHostIcons = icons
                    self.lastHostDockOrder = dockOrder
                    self.sendWindow(reply)
                    self.watchDockCatalog(watchedIDs, generation: token)
                    self.sendHostWallpaperIfNeeded(force: false)
                } catch {
                    guard self.generation == token else { return }
                    self.sendWindow(WindowMessage(action: "catalog", requestID: command.requestID, error: "无法读取窗口目录，请检查主机屏幕录制权限"))
                }
            }
        case "select", "unsubscribe", "resize":
            guard !windowBusy, !catalogLoading else {
                sendWindow(WindowMessage(action: "error", requestID: command.requestID, error: "主机正在处理窗口操作，请稍后重试")); return
            }
            previewCapture?.cancel(); previewCapture = nil
            previewRequestID = command.action == "select" && command.wantsMiniPadPreview == true ? command.requestID : nil
            windowBusy = true; pendingWindowRequest = command.requestID
            armWindowTimeout(command.requestID)
            Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    let target: RemoteWindow?
                    if command.action == "resize" {
                        guard self.enablesWindowLayout,let selected=self.selectedRemoteWindow,selected.displayID == nil,
                              selected.id == command.windowID,command.viewport?.isValid == true else {
                            throw LabError.message("窗口尺寸请求不可用")
                        }
                        target=try await self.windowCatalog.current(selected)
                    } else if command.action == "select" {
                        guard let handle = command.windowID else { throw LabError.message("缺少窗口引用") }
                        target = try await self.windowCatalog.resolve(handle)
                    } else { target = nil }
                    guard self.generation == token, self.pendingWindowRequest == command.requestID else { return }
                    if let viewport=command.viewport,!viewport.isValid { throw LabError.message("无效的窗口尺寸") }
                    self.pendingWindowViewport=self.enablesWindowLayout ? command.viewport:nil
                    self.pendingWindowTarget = target; self.hostMediaStopped = false; self.viewerMediaStopped = false
                    self.sendWindow(WindowMessage(action: "prepare", requestID: command.requestID))
                    self.stopMedia { [weak self] in
                        guard let self, self.generation == token else { return }
                        self.hostMediaStopped = true; self.finishWindowSwitch()
                    }
                } catch {
                    guard self.generation == token else { return }
                    self.windowTimeout?.cancel(); self.pendingWindowRequest = nil; self.windowBusy = false
                    self.sendWindow(WindowMessage(action: "error", requestID: command.requestID, error: error.localizedDescription))
                }
            }
        case "ready":
            guard command.requestID == pendingWindowRequest else { return }
            viewerMediaStopped = true; finishWindowSwitch()
        case "wallpaper":
            sendHostWallpaperIfNeeded(force: true)
        case "voiceStart":
            guard enablesWindowControl else {
                sendWindow(WindowMessage(
                    action: "voiceState",
                    requestID: command.requestID,
                    mediaSession: expectedMediaSession,
                    error: "Mac 端未开启键鼠与语音控制权限",
                    voiceActive: false,
                    voiceMicInstalled: MacVirtualMicDiscovery.isInstalled,
                    voiceSampleRate: VoiceAudioConstants.defaultSampleRate
                ))
                return
            }
            if let lease = controlLease, let cmdLease = command.controlLease, cmdLease != lease {
                sendWindow(WindowMessage(
                    action: "voiceState",
                    requestID: command.requestID,
                    mediaSession: expectedMediaSession,
                    error: "控制租约已失效，请重新选择窗口",
                    voiceActive: false,
                    voiceMicInstalled: MacVirtualMicDiscovery.isInstalled,
                    voiceSampleRate: VoiceAudioConstants.defaultSampleRate
                ))
                return
            }
            Task { @MainActor [weak self] in
                guard let self, self.generation == token, self.running else { return }
                let result = await self.hostVoiceSession.start()
                guard self.generation == token, self.running else { return }
                self.hostVoiceActive = result.active
                self.sendWindow(WindowMessage(
                    action: "voiceState",
                    requestID: command.requestID,
                    mediaSession: self.expectedMediaSession,
                    error: result.error,
                    voiceActive: result.active,
                    voiceMicInstalled: result.micInstalled,
                    voiceSampleRate: VoiceAudioConstants.defaultSampleRate
                ))
            }
        case "voiceStop":
            Task { @MainActor [weak self] in
                guard let self, self.generation == token else { return }
                let result = await self.hostVoiceSession.stop(triggerToggle: true)
                guard self.generation == token else { return }
                self.hostVoiceActive = result.active
                self.sendWindow(WindowMessage(
                    action: "voiceState",
                    requestID: command.requestID,
                    mediaSession: self.expectedMediaSession,
                    error: result.error,
                    voiceActive: result.active,
                    voiceMicInstalled: result.micInstalled,
                    voiceSampleRate: VoiceAudioConstants.defaultSampleRate
                ))
            }
        case "suspend":
            guard fastResumeRetentionMinutes > 0 else { return }
            parkHostFastResumeSession()
        case "disconnect":
            handleHostExplicitDisconnect()
        default: break
        }
        #endif
    }

    private func finishWindowSwitch() {
        guard mode == "host", hostMediaStopped, viewerMediaStopped, let request = pendingWindowRequest else { return }
        // Both old media generations are stopped before changing desktop geometry.
        hostMediaStopped=false;viewerMediaStopped=false
        let token=generation
        let target=pendingWindowTarget,viewport=pendingWindowViewport
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard self.generation == token,self.pendingWindowRequest == request else { return }
            var accepted=target,warning:String?
            #if os(macOS)
            await HostWindowLayout.restoreNativeWindows(except:target).value
            guard self.generation == token,self.pendingWindowRequest == request else {return}
            if let target,target.displayID == nil,let viewport,self.enablesWindowLayout {
                do { try await HostWindowLayout.resize(target,viewport:viewport,workspaceDisplayID:self.nativeWorkspaceDisplayID,maximumPixels:CGFloat(self.activePreset.width*self.activePreset.height),isCurrent:{self.generation==token && self.pendingWindowRequest==request}) }
                catch {
                    guard self.generation==token,self.pendingWindowRequest==request else {return}
                    if self.nativeWorkspaceDisplayID != nil {self.stop();self.error=error.localizedDescription;return}
                    warning=error.localizedDescription
                }
            }
            guard self.generation == token,self.pendingWindowRequest == request else { return }
            if let target {
                do { accepted=try await self.windowCatalog.current(target) }
                catch {
                    if self.mode == "host", self.signal?.keepListenerAlive == true {
                        self.windowTimeout?.cancel(); self.pendingWindowRequest = nil; self.pendingWindowTarget = nil; self.pendingWindowViewport = nil; self.windowBusy = false
                        self.error = error.localizedDescription
                        self.sendWindow(WindowMessage(action: "unavailable", requestID: request, error: error.localizedDescription))
                    } else {
                        self.stop(); self.error = error.localizedDescription
                    }
                    return
                }
            }
            #endif
            guard self.generation == token,self.pendingWindowRequest == request else { return }
            self.windowTimeout?.cancel()
            self.captureWindowID=accepted?.number;self.selectedRemoteWindow=accepted
            self.activeVideoSource = accepted?.displayID != nil ? "display" : (accepted == nil ? "none" : "window")
            do {
                if accepted != nil { try self.makeEngine(isHost:true) }
                self.expectedMediaSession=self.engine?.sessionID
                var initialControlState: WindowControlState?
                #if os(macOS)
                if self.sharesMainDisplay, self.enablesWindowControl, let accepted, accepted.displayID != nil {
                    do {
                        self.displayPointer = try HostDisplayPointer(accepted)
                        self.controlLease = self.displayPointer?.lease
                        initialControlState = self.displayPointer?.currentState
                    } catch { warning = error.localizedDescription }
                } else if self.enablesWindowControl,let accepted,accepted.displayID == nil {
                    do { self.hostControl=try HostWindowControl(target:accepted) }
                    catch { warning=error.localizedDescription }
                    self.controlLease=self.hostControl?.lease
                }
                #endif
                self.sendWindow(WindowMessage(action:"selected",requestID:request,selected:accepted,
                    mediaSession:self.expectedMediaSession,error:warning,controlLease:self.controlLease,
                    controlState:initialControlState))
                self.pendingWindowRequest=nil;self.pendingWindowTarget=nil;self.pendingWindowViewport=nil;self.windowBusy=false
                #if os(macOS)
                if self.displayPointer != nil {
                    self.cursorTracker.reset()
                    self.startCursorMonitor(generation: token)
                    self.pushCursorShapeIfChanged()
                }
                if self.previewRequestID == request, let accepted, let media = self.expectedMediaSession {
                    self.previewRequestID = nil
                    self.previewCapture = Task { @MainActor [weak self] in
                        guard !Task.isCancelled, let preview = try? await MiniPadPreview.capture(accepted),
                              !Task.isCancelled, let self, self.generation == token, !self.windowBusy,
                              self.selectedRemoteWindow?.id == accepted.id, self.expectedMediaSession == media else { return }
                        self.sendWindow(WindowMessage(action: "miniPadPreview", requestID: request, windowID: accepted.id,
                                                      mediaSession: media, miniPadPreview: preview))
                    }
                }
                #endif
                if accepted != nil { self.engine?.startOffer() }
                #if os(macOS)
                if accepted != nil { self.sendHostWallpaperIfNeeded(force: false) }
                #endif
            } catch {
                if self.mode == "host", self.signal?.keepListenerAlive == true {
                    self.windowTimeout?.cancel(); self.pendingWindowRequest = nil; self.pendingWindowTarget = nil; self.pendingWindowViewport = nil; self.windowBusy = false
                    self.error = error.localizedDescription
                    self.sendWindow(WindowMessage(action: "unavailable", requestID: request, error: error.localizedDescription))
                } else {
                    self.stop(); self.error = error.localizedDescription
                }
            }
        }
    }

    func startLocalDemo(endpoint: String = "127.0.0.1", useCurrentPreset: Bool = false) {
        stop()
        let local = LabModel()
        local.frameTraceDirectory = frameTraceDirectory
        local.bridgeTransport = bridgeTransport
        local.bridgeReceiveDepth = bridgeReceiveDepth
        local.mediaRoute = mediaRoute
        local.resolution = useCurrentPreset ? resolution : "1280×720"
        local.fps = useCurrentPreset ? fps : 30; local.megabits = useCurrentPreset ? megabits : 8
        local.pattern = useCurrentPreset ? pattern : .grid
        local.captureWindowID = captureWindowID
        local.hdr = hdr
        local.port = String(UInt16.random(in: 49000...59000))
        local.mediaPort = String(UInt16.random(in: 49000...59000))
        local.startHost()
        guard local.running else { error = local.error; return }
        host = endpoint; port = local.port; pairingKey = local.pairingKey; mediaPort = local.mediaPort
        resolution = local.resolution; fps = local.fps; megabits = local.megabits; pattern = local.pattern
        connect()
        demoHost = local; mode = "local-loopback"
        networkLabel = "本机回环（不代表远程网络）"
        connectedNetworkLabel = networkLabel
    }
    var localHostError: String? { demoHost?.error }
    func exportLocalHostReport(to destination: URL) {
        demoHost?.exportReport(to: destination)
        if let error = demoHost?.error { self.error = error }
    }

    #if os(macOS)
    private func sendHostWallpaperIfNeeded(force: Bool) {
        guard mode == "host", running, sharesWallpaper, !windowSession.isEmpty else { return }
        if !force, sentWallpaperForSession == windowSession { return }
        let targetSession = windowSession
        let token = generation
        wallpaperPushTask?.cancel()
        wallpaperPushTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let prepared = await self.wallpaperProvider.loadWallpaper()
            guard !Task.isCancelled, self.generation == token, self.running, self.sharesWallpaper,
                  self.windowSession == targetSession, self.hasActiveClientConnection else { return }
            guard let prepared else {
                self.hostWallpaperStatus = "未读取到桌面壁纸"
                return
            }
            guard let messages = WallpaperChunkAssembler.split(prepared.jpeg, width: prepared.width, height: prepared.height) else {
                self.hostWallpaperStatus = "壁纸超出 600 KB 限制"
                return
            }
            self.sentWallpaperForSession = targetSession
            self.hostWallpaperStatus = "已发送 · \(prepared.width)×\(prepared.height) · \(max(1, prepared.jpeg.count / 1024)) KB"
            for message in messages {
                self.sendWindow(message)
            }
        }
    }
    #endif

    private func armResumeTimeout(token: UUID) {
        resumeTimeout?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.generation == token, self.isFastResuming else { return }
            let savedWallpaper = self.wallpaperJPEG
            let savedHostName = self.remoteHostDisplayName
            self.connect()
            self.wallpaperJPEG = savedWallpaper
            self.remoteHostDisplayName = savedHostName
        }
        resumeTimeout = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: work)
    }

    private func scheduleResumeGraceOffer(token: UUID) {
        resumeGraceWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.generation == token, self.running, self.hasActiveClientConnection,
                  self.resumeStore.activeEntry() != nil else { return }
            self.clearFastResumeSession()
            self.fallbackHostToFreshOffer()
        }
        resumeGraceWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    private func handleHostClientReplaced() {
        let token = generation
        resumeGraceWork?.cancel()
        resumeGraceWork = nil
        resumeExpiryWork?.cancel()
        resumeExpiryWork = nil
        let shouldPark = fastResumeRetentionMinutes > 0 && hasActiveClientConnection && !windowSession.isEmpty
        if shouldPark {
            let resumeToken = (try? hostResumeToken ?? HostResumeSessionStore.generateToken()) ?? ""
            hostResumeToken = resumeToken
            let ttl = fastResumeRetentionMinutes * 60
            let parkedWindow = selectedRemoteWindow
            let entry = resumeStore.park(
                windowSession: windowSession,
                resumeToken: resumeToken,
                selectedWindow: parkedWindow,
                controlLease: controlLease,
                cachedCatalog: lastHostCatalog,
                cachedIcons: lastHostIcons,
                cachedDockOrder: lastHostDockOrder,
                ttlSeconds: ttl
            )
            fastResumeStandbyExpiresAt = entry?.expiresAt
            fastResumeStandbyWindowName = parkedWindow?.label ?? "已就绪会话"
        } else {
            clearFastResumeSession()
        }
        hasActiveClientConnection = false
        explicitDisconnectInProgress = false
        #if os(macOS)
        dockCatalogMonitor?.cancel(); dockCatalogMonitor = nil
        sentWallpaperForSession = nil
        #endif
        windowTimeout?.cancel(); pendingWindowRequest = nil; pendingWindowTarget = nil; windowBusy = false
        selectedRemoteWindow = nil; captureWindowID = nil; activeVideoSource = "none"; expectedMediaSession = nil
        controlLease = nil
        stopMedia { [weak self] in
            guard let self, self.generation == token, self.running else { return }
            #if os(macOS)
            if self.nativeWorkspaceDisplayID != nil {
                Task { @MainActor in await HostWindowLayout.restoreNativeWindows().value }
            }
            #endif
        }
    }

    private func handleHostEngineFailure(reason: String) {
        guard mode == "host", signal?.keepListenerAlive == true else {
            stop()
            error = reason
            status = "连接已结束"
            return
        }
        error = reason
        if hasActiveClientConnection {
            handleHostClientDisconnected(reason: reason)
            return
        }
        #if os(macOS)
        dockCatalogMonitor?.cancel(); dockCatalogMonitor = nil
        sentWallpaperForSession = nil
        #endif
        windowTimeout?.cancel(); pendingWindowRequest = nil; pendingWindowTarget = nil; pendingWindowViewport = nil; windowBusy = false
        selectedRemoteWindow = nil; captureWindowID = nil; activeVideoSource = "none"; expectedMediaSession = nil
        controlLease = nil
        let token = generation
        stopMedia { [weak self] in
            guard let self, self.generation == token, self.running else { return }
            #if os(macOS)
            if self.nativeWorkspaceDisplayID != nil {
                Task { @MainActor in await HostWindowLayout.restoreNativeWindows().value }
            }
            #endif
        }
        signal?.detachActiveConnection()
        status = "等待连接"
    }

    private func handleHostClientDisconnected(reason: String) {
        resumeGraceWork?.cancel()
        resumeGraceWork = nil
        if explicitDisconnectInProgress {
            explicitDisconnectInProgress = false
            return
        }
        guard hasActiveClientConnection else { return }
        hasActiveClientConnection = false
        if fastResumeRetentionMinutes > 0 && suspendsToStandbyOnDisconnect {
            parkHostFastResumeSession()
        } else if suspendsToStandbyOnDisconnect && signal?.keepListenerAlive == true {
            clearFastResumeSession()
            #if os(macOS)
            dockCatalogMonitor?.cancel(); dockCatalogMonitor = nil
            sentWallpaperForSession = nil
            #endif
            windowTimeout?.cancel(); pendingWindowRequest = nil; pendingWindowTarget = nil; windowBusy = false
            selectedRemoteWindow = nil; captureWindowID = nil; activeVideoSource = "none"; expectedMediaSession = nil
            controlLease = nil
            windowSession = UUID().uuidString
            hostResumeToken = nil
            let token = generation
            stopMedia { [weak self] in
                guard let self, self.generation == token, self.running else { return }
                #if os(macOS)
                if self.nativeWorkspaceDisplayID != nil {
                    Task { @MainActor in await HostWindowLayout.restoreNativeWindows().value }
                }
                #endif
            }
            signal?.detachActiveConnection()
            status = "等待连接"
        } else {
            stop()
            error = reason
            status = "连接已结束"
        }
    }

    private func handleHostExplicitDisconnect() {
        explicitDisconnectInProgress = true
        resumeGraceWork?.cancel()
        resumeGraceWork = nil
        clearFastResumeSession()
        hasActiveClientConnection = false
        let token = generation
        #if os(macOS)
        dockCatalogMonitor?.cancel(); dockCatalogMonitor = nil
        #endif
        windowTimeout?.cancel(); pendingWindowRequest = nil; pendingWindowTarget = nil; windowBusy = false
        selectedRemoteWindow = nil; captureWindowID = nil; activeVideoSource = "none"
        stopMedia { [weak self] in
            guard let self, self.generation == token, self.running else { return }
            #if os(macOS)
            if nativeWorkspaceDisplayID != nil {
                Task { @MainActor in await HostWindowLayout.restoreNativeWindows().value }
            }
            #endif
            if self.signal?.keepListenerAlive == true {
                self.windowSession = UUID().uuidString
                if self.fastResumeRetentionMinutes > 0 {
                    self.hostResumeToken = try? HostResumeSessionStore.generateToken()
                }
                #if os(macOS)
                self.sentWallpaperForSession = nil
                #endif
                try? self.makeEngine(isHost: true)
                self.signal?.detachActiveConnection()
                self.status = "等待连接"
            } else {
                self.stop()
            }
        }
    }

    private func parkHostFastResumeSession() {
        let token = generation
        let sessionID = windowSession
        let resumeToken = (try? hostResumeToken ?? HostResumeSessionStore.generateToken()) ?? ""
        hostResumeToken = resumeToken
        let ttl = fastResumeRetentionMinutes * 60
        let parkedWindow = selectedRemoteWindow
        let parkedLease = controlLease
        let entry = resumeStore.park(
            windowSession: sessionID,
            resumeToken: resumeToken,
            selectedWindow: parkedWindow,
            controlLease: parkedLease,
            cachedCatalog: lastHostCatalog,
            cachedIcons: lastHostIcons,
            cachedDockOrder: lastHostDockOrder,
            ttlSeconds: ttl
        )
        hasActiveClientConnection = false
        fastResumeStandbyExpiresAt = entry?.expiresAt
        fastResumeStandbyWindowName = parkedWindow?.label ?? "已就绪会话"
        status = "快速恢复待命 · \(fastResumeRetentionMinutes) 分钟内可秒级续连"
        #if os(macOS)
        dockCatalogMonitor?.cancel(); dockCatalogMonitor = nil
        #endif
        windowTimeout?.cancel(); pendingWindowRequest = nil; pendingWindowTarget = nil; windowBusy = false
        selectedRemoteWindow = nil; captureWindowID = nil; activeVideoSource = "none"; expectedMediaSession = nil
        controlLease = nil
        stopMedia { [weak self] in
            guard let self, self.generation == token, self.running else { return }
            #if os(macOS)
            if nativeWorkspaceDisplayID != nil {
                Task { @MainActor in await HostWindowLayout.restoreNativeWindows().value }
            }
            #endif
        }
        signal?.detachActiveConnection()
        resumeExpiryWork?.cancel()
        if ttl > 0 {
            let expiry = DispatchWorkItem { [weak self] in
                guard let self, self.generation == token, self.running, !self.hasActiveClientConnection else { return }
                if self.resumeStore.activeEntry() == nil {
                    self.fastResumeStandbyExpiresAt = nil
                    self.fastResumeStandbyWindowName = nil
                    self.windowSession = UUID().uuidString
                    self.hostResumeToken = try? HostResumeSessionStore.generateToken()
                    self.status = "等待连接"
                }
            }
            resumeExpiryWork = expiry
            DispatchQueue.main.asyncAfter(deadline: .now() + TimeInterval(ttl), execute: expiry)
        }
    }

    private func fallbackHostToFreshOffer() {
        let token = generation
        resumeStore.clear()
        fastResumeStandbyExpiresAt = nil
        fastResumeStandbyWindowName = nil
        controlLease = nil
        windowSession = UUID().uuidString
        if fastResumeRetentionMinutes > 0 {
            hostResumeToken = try? HostResumeSessionStore.generateToken()
        } else {
            hostResumeToken = nil
        }
        #if os(macOS)
        sentWallpaperForSession = nil
        #endif
        selectedRemoteWindow = nil
        captureWindowID = nil
        activeVideoSource = "synthetic"
        expectedMediaSession = nil
        stopMedia { [weak self] in
            guard let self, self.generation == token, self.running, self.hasActiveClientConnection else { return }
            try? self.makeEngine(isHost: true)
            self.engine?.startOffer()
        }
    }

    private func handleHostResumeRequest(_ message: SignalMessage) {
        resumeGraceWork?.cancel()
        resumeGraceWork = nil
        resumeExpiryWork?.cancel()
        resumeExpiryWork = nil
        hasActiveClientConnection = true
        explicitDisconnectInProgress = false
        let requestID = message.window?.requestID ?? UUID().uuidString
        let resumeToken = message.resumeToken ?? message.window?.resumeToken ?? ""
        let token = generation
        guard fastResumeRetentionMinutes > 0,
              let entry = resumeStore.consume(windowSession: message.session, resumeToken: resumeToken) else {
            fastResumeStandbyExpiresAt = nil
            fastResumeStandbyWindowName = nil
            signal?.send(SignalMessage(
                type: "window",
                session: message.session,
                window: FastResumeProtocol.makeRejectedMessage(
                    requestID: requestID,
                    reason: "快速恢复会话已过期或无效，正在重新连接"
                )
            ))
            fallbackHostToFreshOffer()
            return
        }
        fastResumeStandbyExpiresAt = nil
        fastResumeStandbyWindowName = nil
        Task { @MainActor [weak self] in
            guard let self, self.generation == token, self.running else { return }
            var accepted = entry.selectedWindow
            var warning: String?
            #if os(macOS)
            self.windowCatalog.restore(entries: entry.cachedCatalog)
            if let savedWindow = entry.selectedWindow {
                do {
                    accepted = try await self.windowCatalog.current(savedWindow)
                } catch {
                    guard self.generation == token, self.running else { return }
                    self.signal?.send(SignalMessage(
                        type: "window",
                        session: entry.windowSession,
                        window: FastResumeProtocol.makeRejectedMessage(
                            requestID: requestID,
                            reason: "原窗口已关闭或不可捕获，正在重新加载目录"
                        )
                    ))
                    self.fallbackHostToFreshOffer()
                    return
                }
                if let currentWindow = accepted, currentWindow.displayID == nil,
                   self.enablesWindowLayout, let viewport = message.window?.viewport, viewport.isValid {
                    do {
                        try await HostWindowLayout.resize(
                            currentWindow,
                            viewport: viewport,
                            workspaceDisplayID: self.nativeWorkspaceDisplayID,
                            maximumPixels: CGFloat(self.activePreset.width * self.activePreset.height),
                            isCurrent: { self.generation == token && self.running }
                        )
                        accepted = try await self.windowCatalog.current(currentWindow)
                    } catch {
                        warning = error.localizedDescription
                    }
                }
            }
            #endif
            guard self.generation == token, self.running else { return }
            self.windowSession = entry.windowSession
            self.windowSupported = true
            self.lastHostCatalog = entry.cachedCatalog
            self.lastHostIcons = entry.cachedIcons
            self.lastHostDockOrder = entry.cachedDockOrder
            self.selectedRemoteWindow = accepted
            self.captureWindowID = accepted?.number
            self.activeVideoSource = accepted?.displayID != nil ? "display" : (accepted == nil ? "none" : "window")
            do {
                try self.makeEngine(isHost: true)
                self.expectedMediaSession = self.engine?.sessionID
                var initialControlState: WindowControlState?
                #if os(macOS)
                if self.sharesMainDisplay, self.enablesWindowControl, let accepted, accepted.displayID != nil {
                    do {
                        self.displayPointer = try HostDisplayPointer(accepted)
                        self.controlLease = self.displayPointer?.lease
                        initialControlState = self.displayPointer?.currentState
                    } catch { warning = error.localizedDescription }
                } else if self.enablesWindowControl, let accepted, accepted.displayID == nil {
                    do {
                        self.hostControl = try HostWindowControl(target: accepted)
                        self.controlLease = self.hostControl?.lease
                    } catch { warning = error.localizedDescription }
                }
                #endif
                let rotatedToken = try? HostResumeSessionStore.generateToken()
                self.hostResumeToken = rotatedToken
                self.sendWindow(FastResumeProtocol.makeResumedMessage(
                    requestID: requestID,
                    selected: accepted,
                    mediaSession: self.expectedMediaSession,
                    controlLease: self.controlLease,
                    controlState: initialControlState,
                    error: warning,
                    resumeToken: rotatedToken,
                    ttlSeconds: self.fastResumeRetentionMinutes * 60
                ))
                self.engine?.startOffer()
                #if os(macOS)
                if self.displayPointer != nil {
                    self.cursorTracker.reset()
                    self.startCursorMonitor(generation: token)
                    self.pushCursorShapeIfChanged()
                }
                if self.sharesWallpaper { self.sendHostWallpaperIfNeeded(force: false) }
                #endif
            } catch {
                self.signal?.send(SignalMessage(
                    type: "window",
                    session: entry.windowSession,
                    window: FastResumeProtocol.makeRejectedMessage(
                        requestID: requestID,
                        reason: error.localizedDescription
                    )
                ))
                self.fallbackHostToFreshOffer()
            }
        }
    }

    #if os(iOS)
    func toggleRemoteVoiceInput() {
        if remoteVoiceActive || isStartingVoice {
            stopRemoteVoiceInput()
        } else {
            startRemoteVoiceInput()
        }
    }

    func startRemoteVoiceInput() {
        guard running, mode != "host" else { return }
        guard voiceInputSupported else {
            remoteVoiceError = "当前 Mac 主机暂不支持远端语音输入"
            return
        }
        guard engine != nil else {
            remoteVoiceError = "媒体通道尚未就绪，请先连接或选择窗口"
            return
        }
        guard !remoteVoiceActive, !isStartingVoice else { return }

        voiceOperationTask?.cancel()
        stopIOSVoiceInputImmediately()
        remoteVoiceError = nil
        isStartingVoice = true

        let token = generation
        let media = expectedMediaSession
        let windowID = selectedRemoteWindow?.id
        let lease = controlLease

        let voiceEngine = IOSVoiceInputEngine()
        voiceEngine.onPacket = { [weak self] data in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == token, self.running else { return }
                _ = self.engine?.sendVoiceAudio(data)
            }
        }
        voiceEngine.onLevel = { [weak self] level in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == token, self.remoteVoiceActive else { return }
                self.remoteVoiceLevel = level
            }
        }
        voiceEngine.onError = { [weak self] message in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == token else { return }
                self.remoteVoiceError = message
            }
        }
        voiceInputEngine = voiceEngine

        voiceOperationTask = Task { @MainActor [weak self] in
            guard let self else {
                voiceEngine.stop()
                return
            }
            defer {
                if self.generation == token {
                    self.isStartingVoice = false
                }
            }
            do {
                desktopAudioPlayer.setSuspendedForVoice(true)
                try await voiceEngine.start()
                guard !Task.isCancelled, self.generation == token, self.running, self.engine != nil else {
                    voiceEngine.stop()
                    if self.voiceInputEngine === voiceEngine {
                        self.voiceInputEngine = nil
                    }
                    if self.running {
                        self.desktopAudioPlayer.setSuspendedForVoice(false)
                    }
                    return
                }
                self.remoteVoiceActive = true
                self.sendWindow(WindowMessage(
                    action: "voiceStart",
                    requestID: UUID().uuidString,
                    windowID: windowID,
                    mediaSession: media,
                    controlLease: lease,
                    voiceSampleRate: VoiceAudioConstants.defaultSampleRate
                ))
            } catch is CancellationError {
                voiceEngine.stop()
                if self.voiceInputEngine === voiceEngine {
                    self.voiceInputEngine = nil
                }
                if self.running {
                    self.desktopAudioPlayer.setSuspendedForVoice(false)
                }
            } catch {
                voiceEngine.stop()
                if self.voiceInputEngine === voiceEngine {
                    self.voiceInputEngine = nil
                }
                if self.running {
                    self.desktopAudioPlayer.setSuspendedForVoice(false)
                }
                if self.generation == token {
                    self.remoteVoiceActive = false
                    self.remoteVoiceLevel = 0
                    self.remoteVoiceError = error.localizedDescription
                }
            }
            if self.generation == token {
                self.voiceOperationTask = nil
            }
        }
    }

    func stopRemoteVoiceInput() {
        guard remoteVoiceActive || isStartingVoice || voiceInputEngine != nil || voiceOperationTask != nil else { return }
        let wasActive = remoteVoiceActive
        let hadEngine = voiceInputEngine != nil
        voiceOperationTask?.cancel()
        voiceOperationTask = nil
        isStartingVoice = false

        remoteVoiceActive = false
        remoteVoiceLevel = 0

        if wasActive || hadEngine {
            sendWindow(WindowMessage(
                action: "voiceStop",
                requestID: UUID().uuidString,
                windowID: selectedRemoteWindow?.id,
                mediaSession: expectedMediaSession,
                controlLease: controlLease
            ))
        }

        guard let engineToFlush = voiceInputEngine else { return }
        let token = generation
        voiceOperationTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            engineToFlush.stop()
            guard let self, self.generation == token else { return }
            if self.voiceInputEngine === engineToFlush {
                self.voiceInputEngine = nil
            }
            self.voiceOperationTask = nil
            if self.running {
                self.desktopAudioPlayer.setSuspendedForVoice(false)
            }
        }
    }

    private func stopIOSVoiceInputImmediately() {
        voiceOperationTask?.cancel()
        voiceOperationTask = nil
        isStartingVoice = false
        voiceInputEngine?.stop()
        voiceInputEngine = nil
        remoteVoiceLevel = 0
        if running {
            desktopAudioPlayer.setSuspendedForVoice(false)
        }
    }
    #endif

    func stop() {
        #if os(macOS)
        dockCatalogMonitor?.cancel(); dockCatalogMonitor = nil
        previewCapture?.cancel(); previewCapture = nil
        cursorMonitorTask?.cancel(); cursorMonitorTask = nil
        wallpaperPushTask?.cancel(); wallpaperPushTask = nil
        sentWallpaperForSession = nil
        hostWallpaperStatus = "等待连接"
        if nativeWorkspaceDisplayID != nil {
            if Thread.isMainThread { MainActor.assumeIsolated { _=HostWindowLayout.restoreNativeWindows() } }
            else {Task { @MainActor in await HostWindowLayout.restoreNativeWindows().value }}
        }
        #endif
        #if os(iOS)
        desktopAudioPlayer.stop()
        #endif
        resetControl();windowControlSupported=false;directKeyboardSupported=false;miniPadControlSupported=false
        voiceInputSupported = false; voiceMicInstalledOnHost = nil; hostVoiceActive = false
        remoteVoiceActive = false; remoteVoiceLevel = 0; remoteVoiceError = nil
        if running, let diagnosticRunDirectory {
            exportReport(to: diagnosticRunDirectory.appendingPathComponent(mode == "host" ? "host.json" : "viewer.json"))
        }
        previewRequestID = nil; miniPadPreview = nil
        wallpaperAssembler.reset(); wallpaperJPEG = nil; wallpaperSupported = false; remoteHostDisplayName = nil
        isFastResuming = false; pendingResumeRequestID = nil; resumeTimeout?.cancel(); resumeTimeout = nil
        fastResumeSupported = false; fastResumeTTLSeconds = HostResumeSessionStore.defaultTTLSeconds; clientResumeToken = nil
        resumeGraceWork?.cancel(); resumeGraceWork = nil; resumeExpiryWork?.cancel(); resumeExpiryWork = nil
        resumeStore.clear(); hostResumeToken = nil; hasActiveClientConnection = false; explicitDisconnectInProgress = false
        fastResumeStandbyExpiresAt = nil; fastResumeStandbyWindowName = nil
        lastHostCatalog = []; lastHostIcons = [:]; lastHostDockOrder = []
        generation = UUID(); engineGeneration = UUID()
        diagnosticStopTimer?.invalidate(); diagnosticStopTimer = nil
        windowTimeout?.cancel(); windowTimeout = nil; pendingWindowRequest = nil; pendingWindowTarget = nil
        physicalKeyboardSupported = false; windowShortcutsSupported = false; expectedMediaSession = nil; windowSession = ""; windowSupported = false
        windowLayoutSupported=false; appliedWindowViewport=nil; pendingWindowViewport=nil;layoutDebounce?.cancel()
        windowBusy = false; catalogLoading = false; catalogRequestID = nil; remoteWindows = []; remoteDockOrder = []; remoteAppIcons = [:]; selectedRemoteWindow = nil
        windowError = nil; windowStatus = "连接后可查看远端窗口"
        engine?.stop(); engine = nil; signal?.stop(); signal = nil
        demoHost?.stop(); demoHost = nil
        track = nil; running = false; status = "已停止"
    }

    func exportReport(to destination: URL? = nil, recentSamples: Int? = nil) {
        let report = LabReport(schemaVersion: 10,
            appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown",
            build: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown",
            backend: "libwebrtc M157 / H.264 SDR or VT HEVC Main10 PQ; see actual codec and pixel formats", os: ProcessInfo.processInfo.operatingSystemVersionString,
            mode: mode, networkLabel: networkLabel, actualOverlayPath: "unknown", pacing: WebRTCRuntime.mode,
            pacingParameters: WebRTCRuntime.mode.screenShareSettings, playout: WebRTCRuntime.playout, bridgeReceiveDepth: activeReceiveDepth, bridgeTransport: activeBridgeTransport, mediaRoute: activeRoute, preset: activePreset, videoSource: activeVideoSource,
            notes: [activeRoute != .directICE ? "Fixed UDP carries ICE/DTLS/SRTP/SCTP through the configured endpoint. The outer Ponte channel is not observed." : "Direct ICE can use any reachable adapter; the network label does not constrain it.",
                    "Control RTT is an echoed DataChannel round trip, not input-to-photon latency.",
                    "Playout is this process's sender policy. A remote sender may signal its own RTP playout-delay hint; it is not an end-to-end latency cap.",
                    "RTP, transport and bridge byte counters cover different layers; bridge bytes exclude the outer overlay and IP overhead. RTX receive counts may include payload padding/probes.",
                    "Send/decode/jitter-buffer delays are means over each stats interval; their P95 is not a per-frame P95. Encoder callback timing includes submission-to-callback work.",
                    "Pacing queue time is a drain target, not a hard packet lifetime. A full-size UDP probe proves delivery at setup, not the path IP MTU or sustained capacity.",
                    "Socket scope alone cannot prove physical topology: a remote overlay proxy can present a loopback endpoint. Local-demo mode is always a single-device test.",
                    "Socket transport is IPv4-only. Bridge sequence holes can include sender discards or reordering; they are not automatically permanent network loss. Frame gaps measure renderer callbacks, not display photons.",
                    "Queue age only covers the application adapter, not OS/overlay/encoder queues. P95 covers the latest 120 successful echoes; probe counters expose expiration.",
                    "Candidate host/UDP does not prove Tailscale direct or a Ponte channel type.",
                    "HEVC Main10 PQ is selected only with a new receiver's explicit format answer; legacy receivers fall back to H.264 SDR. For window and HDR ramp sources preset.pattern is unused.",
                    "Window capture follows display cadence and damage; RTCVideoSource caps output at preset.fps. Capture callbacks may exceed output fps. Idle frames are not encoder drops. WindowServer age ends at the capture callback, not remote display; source dimensions are sampled at capture start.",
                    "Report excludes pairing key, SDP, endpoint addresses, window identifiers/titles, user input and video content.",
                    "Window selection restarts media statistics. Reports retain only the current media generation; prior windows are not combined with reset counters."]
                    + ["Encoder asyncFailures are explicit VT/Annex-B outcomes. unmatchedExpired, resetPendingUnknown, trackingOverflow and outputWithoutInput are observation gaps, not proven encoder or network drops. Optional sender traces use exact weak RTC wrapper identity, never nearest-timestamp matching."]
                    + ["Receiver decoder callbacks, per-view main-queue dequeue and display enqueue are separately observed. Enqueue is API submission, not physical presentation. Presentation observer IDs isolate view bindings; timeout/collision counts are unknown, not proven decoder drops."]
                    + ["Resource CPU is process CPU with 100% per core; it excludes WindowServer/Surge. Thermal state is categorical, not measured degrees. GPU utilization is not observed. Diagnostic impairment affects host outbound RTP only; its delay/drop counters are separate from production bridge queues."]
                    + (recentSamples == nil ? [] : ["Live snapshot contains only the latest samples; session-end reports retain the current media generation's bounded history."]),
            samples: recentSamples.map { Array(samples.suffix(max(0, $0))) } ?? samples,
            historyLimit: diagnosticHistoryLimit, sampleJournal: sampleJournal?.snapshot())
        do {
            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let path = destination ?? FileManager.default.temporaryDirectory.appendingPathComponent("KKRemote-Lab-\(UUID().uuidString.prefix(8)).json")
            try encoder.encode(report).write(to: path, options: .atomic)
            exportedReport = path
        } catch { self.error = "导出失败：\(error.localizedDescription)" }
    }
}
