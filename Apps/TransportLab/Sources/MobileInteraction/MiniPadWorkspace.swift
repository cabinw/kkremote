#if os(iOS) && canImport(WebRTC)
import SwiftUI
import UIKit

/// Liquid Glass Mini Pad workspace supporting Duo inner portrait/landscape,
/// Duo outer display, compact iPad, video snapshot fast-resume, and key queuing.
struct MiniPadWorkspace<Video: View>: View {
    @ObservedObject var model: LabModel
    @ObservedObject var viewport: MobileInteractionSession
    let hostName: String
    var isOuterDisplay: Bool = false
    var deferToWindowRestore = false
    var snapshotController: MiniPadVideoSnapshotController? = nil
    var isRecovering: Bool = false
    var recoveryElapsed: TimeInterval = 0
    var recoveredElapsed: TimeInterval? = nil
    var resumeSnapshot: UIImage? = nil
    var defaultArrowDirection: MiniPadArrowDirection = .right
    var useGlassConnectionEffect: Bool = false
    @Binding var fastResumeEnabled: Bool
    var onWorkspaceStateChange: (_ form: MiniPadDisplayForm, _ collapsed: Bool, _ queuedKeys: Int, _ windowSize: CGSize) -> Void = { _, _, _, _ in }
    let connect: () -> Void
    let settings: () -> Void
    var onDesktopRevealed: () -> Void = {}
    @ViewBuilder let video: () -> Video

    private enum Entrance { case inactive, waitingForCatalog, openingSource }
    @State private var entrance = Entrance.inactive
    @State private var entranceID = UUID()
    @State private var firstFrameJPEG: Data?
    @State private var notice: String?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    @Environment(\.scenePhase) private var scenePhase

    @State private var windowSafeArea: UIEdgeInsets = MiniPadWorkspace.currentWindowSafeArea()
    @State private var currentForm: MiniPadDisplayForm = .innerPortrait
    @State private var panelCollapsed = false
    @State private var outerCollapsed = true
    @State private var trackpad = false
    @State private var dockAtEnd = false
    @State private var cursor: CGPoint?
    @State private var refreshedCatalog = false
    @State private var draft: Draft?
    @State private var lastPortraitWindow: RemoteWindow?
    @State private var userChoseDesktopInPortrait = false

    @State private var stickyModifiers = MiniPadStickyModifiers()
    @State private var keyQueue = MiniPadKeyQueue()
    @State private var queuedKeyCount = 0
    @State private var arrowFlowerState: MiniPadArrowFlowerState?
    @State private var showingSessionPanel = false
    @State private var showingAllApps = false

    init(
        model: LabModel,
        viewport: MobileInteractionSession,
        hostName: String,
        isOuterDisplay: Bool = false,
        deferToWindowRestore: Bool = false,
        snapshotController: MiniPadVideoSnapshotController? = nil,
        isRecovering: Bool = false,
        recoveryElapsed: TimeInterval = 0,
        recoveredElapsed: TimeInterval? = nil,
        resumeSnapshot: UIImage? = nil,
        defaultArrowDirection: MiniPadArrowDirection = .right,
        useGlassConnectionEffect: Bool = false,
        fastResumeEnabled: Binding<Bool> = .constant(true),
        onWorkspaceStateChange: @escaping (_ form: MiniPadDisplayForm, _ collapsed: Bool, _ queuedKeys: Int, _ windowSize: CGSize) -> Void = { _, _, _, _ in },
        connect: @escaping () -> Void,
        settings: @escaping () -> Void,
        onDesktopRevealed: @escaping () -> Void = {},
        @ViewBuilder video: @escaping () -> Video
    ) {
        self.model = model
        self.viewport = viewport
        self.hostName = hostName
        self.isOuterDisplay = isOuterDisplay
        self.deferToWindowRestore = deferToWindowRestore
        self.snapshotController = snapshotController
        self.isRecovering = isRecovering
        self.recoveryElapsed = recoveryElapsed
        self.recoveredElapsed = recoveredElapsed
        self.resumeSnapshot = resumeSnapshot
        self.defaultArrowDirection = defaultArrowDirection
        self.useGlassConnectionEffect = useGlassConnectionEffect
        self._fastResumeEnabled = fastResumeEnabled
        self.onWorkspaceStateChange = onWorkspaceStateChange
        self.connect = connect
        self.settings = settings
        self.onDesktopRevealed = onDesktopRevealed
        self.video = video
    }

    private struct Draft: Identifiable {
        let id = UUID()
        let dictation: Bool
        let lease: String
        let source: String
    }

    private struct SourceSelectionState: Equatable {
        let running, supported, loading, switching, restoring, recovering: Bool
        let desktop, frontmost, source, error: String?
    }

    private var desktop: RemoteWindow? { model.remoteWindows.first { $0.displayID != nil } }
    private var activeCollapsed: Bool { isOuterDisplay ? outerCollapsed : panelCollapsed }
    private var showingSession: Bool { model.running || entrance != .inactive || isRecovering }
    private var showingEntrance: Bool {
        !isRecovering && (entrance != .inactive || (model.running && model.selectedRemoteWindow == nil))
    }

    private var displayHostName: String {
        let remote = model.remoteHostDisplayName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !remote.isEmpty { return remote }
        let local = hostName.trimmingCharacters(in: .whitespacesAndNewlines)
        return local.isEmpty ? "Mac" : local
    }

    private var selectionState: SourceSelectionState {
        SourceSelectionState(
            running: model.running,
            supported: model.windowSupported,
            loading: model.catalogLoading,
            switching: model.windowBusy,
            restoring: deferToWindowRestore,
            recovering: isRecovering,
            desktop: desktop?.id,
            frontmost: model.preferredFrontmostWindow?.id,
            source: model.selectedRemoteWindow?.id,
            error: model.windowError
        )
    }

    private var liveSourceReady: Bool {
        model.running && !model.windowBusy && model.selectedRemoteWindow != nil
            && model.track != nil && model.sample.framesDecoded > 0
            && model.sample.receiverDetails?.presentations.contains { $0.active && $0.enqueued > 0 } == true
    }

    private var hasLiveVideoFrame: Bool {
        model.running && !model.windowBusy && model.track != nil && model.sample.framesDecoded > 0
    }

    private var controllable: Bool {
        model.canControl && (model.selectedRemoteWindow?.displayID == nil || model.miniPadControlSupported)
    }

    private var canPan: Bool {
        viewport.zoom > 1 && model.running && !model.windowBusy && model.track != nil
            && model.sample.framesDecoded > 0 && viewport.geometry.isValid
    }

    private var sourceID: String { model.selectedRemoteWindow?.id ?? "" }
    private var lease: String { model.controlLease ?? "" }

    private var connectionStatusText: String {
        if model.windowBusy { return "正在打开画面…" }
        if model.windowSupported { return "正在等待首帧…" }
        return model.status.isEmpty ? "正在连接 Mac…" : model.status
    }

    var body: some View {
        GeometryReader { outerProxy in
            let measuredSafeTop = max(outerProxy.safeAreaInsets.top, windowSafeArea.top)
            let measuredSafeBottom = max(outerProxy.safeAreaInsets.bottom, windowSafeArea.bottom)

            GeometryReader { proxy in
                let size = proxy.size
                let isPortrait = size.height >= size.width
                let isInnerPortrait = !isOuterDisplay && isPortrait
                let effectiveSafeTop = isInnerPortrait ? max(measuredSafeTop, 26) : measuredSafeTop
                let effectiveSafeBottom = measuredSafeBottom
                let metrics = MiniPadLayoutMetrics(
                    screenSize: size,
                    safeTop: effectiveSafeTop,
                    safeBottom: effectiveSafeBottom,
                    isOuterDisplay: isOuterDisplay
                )
                let winRect = metrics.windowRect(collapsed: activeCollapsed)

                ZStack(alignment: .topLeading) {
                    // Layer 1: Wallpaper background
                    MiniPadWallpaperBackground(wallpaperJPEG: model.wallpaperJPEG, preview: model.miniPadPreview)

                    // Layer 2: Window / Desktop Stream
                    windowLayer(metrics: metrics, winRect: winRect)
                        .frame(width: winRect.width, height: winRect.height)
                        .clipShape(RoundedRectangle(cornerRadius: metrics.form == .innerPortrait ? 16 : 0, style: .continuous))
                        .shadow(
                            color: metrics.form == .innerPortrait ? .black.opacity(0.50) : .clear,
                            radius: metrics.form == .innerPortrait ? 25 : 0,
                            x: 0,
                            y: metrics.form == .innerPortrait ? 20 : 0
                        )
                        .offset(x: winRect.minX, y: winRect.minY)
                        .animation(
                            reduceMotion ? .easeInOut(duration: 0.15) : .easeInOut(duration: 0.3),
                            value: activeCollapsed
                        )
                        .opacity(showingSession ? 1 : 0)
                        .allowsHitTesting(showingSession && !showingEntrance && !showingSessionPanel && !showingAllApps)
                        .accessibilityHidden(!showingSession)

                    // Layer 3: Controls or Start View
                    if !showingSession {
                        MiniPadStartView(
                            hostName: hostName,
                            notice: notice ?? (model.error == nil ? nil : "Couldn’t connect. Check the Mac and try again."),
                            connect: openInitialSession,
                            settings: settings
                        )
                        .frame(width: size.width, height: size.height)
                        .transition(.opacity.animation(.easeOut(duration: reduceMotion ? 0.1 : 0.22)))
                    } else {
                        controlsLayer(metrics: metrics, safeBottom: effectiveSafeBottom)
                            .frame(width: size.width, height: size.height, alignment: .topLeading)
                    }

                    // Layer 4: Overlays
                    overlaysLayer(metrics: metrics, winRect: winRect, safeTop: effectiveSafeTop, safeBottom: effectiveSafeBottom)
                }
                .frame(width: size.width, height: size.height, alignment: .topLeading)
                .clipped()
                .coordinateSpace(name: MiniPadArrowFlowerOverlay.coordinateSpaceName)
                .background {
                    WindowSafeAreaProbe { insets in
                        windowSafeArea = insets
                    }
                    .allowsHitTesting(false)
                }
                .onAppear {
                    currentForm = metrics.form
                    reportWorkspaceState(metrics: metrics, windowSize: winRect.size)
                    if showingSession {
                        model.updateWindowViewport(winRect.size, displayScale: Double(displayScale))
                    }
                }
                .onChange(of: metrics.form) { _, nextForm in
                    currentForm = nextForm
                }
                .onChange(of: winRect.size) { _, newSize in
                    reportWorkspaceState(metrics: metrics, windowSize: newSize)
                    if showingSession {
                        model.updateWindowViewport(newSize, displayScale: Double(displayScale))
                    }
                }
                .onChange(of: activeCollapsed) { _, _ in
                    reportWorkspaceState(metrics: metrics, windowSize: winRect.size)
                    if showingSession {
                        model.updateWindowViewport(winRect.size, displayScale: Double(displayScale))
                    }
                }
                .onChange(of: showingSession) { _, active in
                    if active {
                        model.updateWindowViewport(winRect.size, displayScale: Double(displayScale))
                    }
                }
                .onChange(of: queuedKeyCount) { _, _ in
                    reportWorkspaceState(metrics: metrics, windowSize: winRect.size)
                }
            }
            .ignoresSafeArea(.container, edges: .all)
            .ignoresSafeArea(.keyboard)
        }
        .statusBarHidden(currentForm != .innerPortrait)
        .sheet(item: $draft) { item in
            MiniPadDraftSheet(dictation: item.dictation) { value in
                guard controllable, lease == item.lease, sourceID == item.source else { return }
                text(value)
            }
        }
        .onAppear {
            if entrance == .inactive, model.running, model.selectedRemoteWindow != nil, !liveSourceReady, !isRecovering {
                beginEntrance()
                entrance = .openingSource
            }
            drainKeyQueueIfReady()
        }
        .onChange(of: selectionState, initial: true) { _, _ in resolveSourceRequest() }
        .onChange(of: currentForm) { oldForm, newForm in
            handleFormTransition(from: oldForm, to: newForm)
        }
        .onChange(of: liveSourceReady) { _, ready in
            if ready, useGlassConnectionEffect, entrance != .inactive {
                entrance = .inactive
                onDesktopRevealed()
            }
        }
        .onChange(of: model.running) { _, running in
            if !running && !isRecovering {
                entranceID = UUID()
                entrance = .inactive
                trackpad = false
                cursor = nil
                draft = nil
                showingSessionPanel = false
                showingAllApps = false
                arrowFlowerState = nil
                stickyModifiers.reset()
                keyQueue.clear()
                queuedKeyCount = 0
                userChoseDesktopInPortrait = false
                lastPortraitWindow = nil
                panelCollapsed = false
                outerCollapsed = true
            }
        }
        .onChange(of: isRecovering) { _, recovering in
            if !recovering {
                if model.canControl {
                    drainKeyQueueIfReady()
                } else if !model.running {
                    keyQueue.clear()
                    queuedKeyCount = 0
                }
            }
        }
        .onChange(of: recoveryElapsed) { _, _ in
            if queuedKeyCount > 0 {
                queuedKeyCount = keyQueue.validCount(at: ProcessInfo.processInfo.systemUptime)
            }
        }
        .onChange(of: entrance) { _, next in
            if next == .inactive { firstFrameJPEG = nil }
        }
        .task(id: liveSourceReady || isRecovering ? Entrance.inactive : entrance) {
            guard entrance != .inactive, !liveSourceReady, !isRecovering else { return }
            let expected = entrance
            do { try await Task.sleep(for: .seconds(28)) } catch { return }
            guard model.running, entrance == expected, !liveSourceReady, !isRecovering else { return }
            notice = expected == .waitingForCatalog ? "The Mac didn’t provide a desktop. Tap to retry." : "The desktop didn’t arrive. Tap to reconnect."
            entrance = .inactive
            model.stop()
        }
        .onChange(of: sourceID) { _, _ in
            cursor = nil
            draft = nil
        }
        .onChange(of: model.track.map(ObjectIdentifier.init)) { old, new in
            if entrance == .openingSource, old != nil, old != new {
                entranceID = UUID()
                firstFrameJPEG = nil
            }
        }
        .onChange(of: lease) { _, _ in
            cursor = nil
            draft = nil
            drainKeyQueueIfReady()
        }
        .onChange(of: model.canControl) { _, enabled in
            if !enabled {
                draft = nil
            } else {
                drainKeyQueueIfReady()
            }
        }
        .onChange(of: model.windowError) { _, error in
            #if DEBUG
            if let error, currentForm == .innerPortrait {
                print("[MiniPadWorkspace] Suppressed innerPortrait windowError: \(error)")
            }
            #endif
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                draft = nil
                arrowFlowerState = nil
            }
        }
    }

    // MARK: - Layer 2: Stream & Snapshot

    @ViewBuilder
    private func windowLayer(metrics: MiniPadLayoutMetrics, winRect: CGRect) -> some View {
        ZStack {
            if model.running, model.selectedRemoteWindow != nil, (model.track != nil || model.windowBusy) {
                video()
                    .environment(\.miniPadFrameRequest, entranceFrameRequest)
                    .overlay(alignment: .topLeading) {
                        if trackpad, let cursor, viewport.geometry.isValid {
                            let p = viewport.geometry.displayPoint(for: cursor)
                            Image(systemName: "cursorarrow")
                                .font(.system(size: 19, weight: .bold))
                                .foregroundStyle(.white)
                                .shadow(color: .black, radius: 1.5)
                                .position(x: p.x + 6, y: p.y + 8)
                                .allowsHitTesting(false)
                        }
                    }
                    .allowsHitTesting(entrance == .inactive && !isRecovering)
                    .accessibilityHidden(entrance != .inactive || isRecovering)
            }

            if isRecovering && !hasLiveVideoFrame, let resumeSnapshot {
                Image(uiImage: resumeSnapshot)
                    .resizable()
                    .scaledToFit()
                    .frame(width: winRect.width, height: winRect.height)
                    .saturation(0.75)
                    .brightness(-0.18)
                    .allowsHitTesting(false)
            }

            if !useGlassConnectionEffect && (showingEntrance || !showingSession) {
                MiniPadConnectionGrid(
                    active: showingEntrance,
                    preview: model.miniPadPreview,
                    firstFrameJPEG: firstFrameJPEG,
                    liveReady: liveSourceReady
                ) {
                    if liveSourceReady {
                        entrance = .inactive
                        onDesktopRevealed()
                    }
                }
                .id(entranceID)
                .opacity(showingEntrance ? 1 : 0)
                .allowsHitTesting(false)
                .accessibilityHidden(!showingEntrance)
            }
        }
    }

    // MARK: - Layer 3: Controls

    @ViewBuilder
    private func controlsLayer(metrics: MiniPadLayoutMetrics, safeBottom: CGFloat) -> some View {
        switch metrics.form {
        case .innerPortrait:
            ZStack(alignment: .topLeading) {
                if !panelCollapsed {
                    innerPortraitPanel(metrics: metrics)
                        .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                } else {
                    collapsedPill(screenSize: metrics.screenSize, safeBottom: safeBottom)
                        .transition(.opacity)
                }
            }
            .animation(
                reduceMotion ? .easeInOut(duration: 0.15) : .spring(response: 0.35, dampingFraction: 0.9),
                value: panelCollapsed
            )

        case .innerLandscape:
            ZStack(alignment: .topLeading) {
                if !panelCollapsed {
                    innerLandscapeControls(metrics: metrics)
                        .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                } else {
                    collapsedPill(screenSize: metrics.screenSize, safeBottom: safeBottom)
                        .transition(.opacity)
                }
            }
            .animation(
                reduceMotion ? .easeInOut(duration: 0.15) : .spring(response: 0.35, dampingFraction: 0.9),
                value: panelCollapsed
            )

        case .outerPortrait, .outerLandscape:
            ZStack(alignment: .topLeading) {
                if outerCollapsed {
                    outerVerticalRail(screenSize: metrics.screenSize)
                        .transition(.opacity)
                } else {
                    outerExpandedSheet(metrics: metrics)
                        .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(
                reduceMotion ? .easeInOut(duration: 0.15) : .spring(response: 0.35, dampingFraction: 0.9),
                value: outerCollapsed
            )
        }
    }

    private func innerPortraitPanel(metrics: MiniPadLayoutMetrics) -> some View {
        let panelShape = RoundedRectangle(cornerRadius: metrics.panelCornerRadius, style: .continuous)
        return ZStack(alignment: .topLeading) {
            Color.clear
                .frame(width: metrics.panelRect.width, height: metrics.panelRect.height)
                .miniPadGlass(panelShape)
                .offset(x: metrics.panelRect.minX, y: metrics.panelRect.minY)

            MiniPadPortraitStrip(
                trackpad: trackpad,
                stickyModifiers: stickyModifiers,
                defaultArrowDirection: defaultArrowDirection,
                onKey: key,
                onStickyTap: handleStickyTap,
                onStickyLock: handleStickyLock,
                onToggleTrackpad: toggleTrackpad,
                onCollapse: {
                    withAnimation(reduceMotion ? .easeInOut(duration: 0.15) : .spring(response: 0.35, dampingFraction: 0.9)) {
                        panelCollapsed = true
                    }
                },
                onArrowFlowerChange: { arrowFlowerState = $0 }
            )
            .frame(width: metrics.stripRect.width, height: metrics.stripRect.height)
            .offset(x: metrics.stripRect.minX, y: metrics.stripRect.minY)
            .disabled(showingEntrance)

            inputSurface(metrics: metrics)
                .disabled(showingEntrance)

            portraitDockBand(rect: metrics.dockBandRect)
                .frame(width: metrics.dockBandRect.width, height: metrics.dockBandRect.height)
                .offset(x: metrics.dockBandRect.minX, y: metrics.dockBandRect.minY)
        }
    }

    private func innerLandscapeControls(metrics: MiniPadLayoutMetrics) -> some View {
        let sheetShape = UnevenRoundedRectangle(
            topLeadingRadius: metrics.panelCornerRadius,
            bottomLeadingRadius: 0,
            bottomTrailingRadius: 0,
            topTrailingRadius: metrics.panelCornerRadius,
            style: .continuous
        )
        let catalog = DuoDockCatalog(model.remoteWindows, order: model.remoteDockOrder)
        let dockItems = makeDockItems(from: catalog)

        return ZStack(alignment: .topLeading) {
            MiniPadLandscapeToolbar(
                trackpad: trackpad,
                stickyModifiers: stickyModifiers,
                dockApps: dockItems,
                defaultArrowDirection: defaultArrowDirection,
                onKey: key,
                onStickyTap: handleStickyTap,
                onStickyLock: handleStickyLock,
                onSelectApp: { item in
                    handleDockItemTap(item, catalog: catalog)
                },
                onAllApps: { showingAllApps = true },
                onToggleTrackpad: toggleTrackpad,
                onMore: { showingSessionPanel = true },
                onArrowFlowerChange: { arrowFlowerState = $0 }
            )
            .frame(width: metrics.toolbarRect.width, height: metrics.toolbarRect.height)
            .offset(x: metrics.toolbarRect.minX, y: metrics.toolbarRect.minY)
            .disabled(showingEntrance)

            Color.clear
                .frame(width: metrics.panelRect.width, height: metrics.panelRect.height)
                .miniPadGlass(sheetShape)
                .overlay(alignment: .bottom) {
                    Capsule()
                        .fill(.white.opacity(0.35))
                        .frame(width: 134, height: 5)
                        .padding(.bottom, 8)
                        .allowsHitTesting(false)
                }
                .offset(x: metrics.panelRect.minX, y: metrics.panelRect.minY)

            inputSurface(metrics: metrics)
                .disabled(showingEntrance)
        }
    }

    private func outerVerticalRail(screenSize: CGSize) -> some View {
        let rail = VStack(spacing: 10) {
            // Group 1: Dictation / Trackpad / Keyboard
            VStack(spacing: 0) {
                railButton(icon: "mic", label: "听写", id: "miniPadOuterDictate") {
                    openDraft(true)
                }
                railDivider
                railButton(icon: "rectangle.split.2x1", label: "展开触控板", id: "miniPadExpandTrackpad") {
                    withAnimation(reduceMotion ? .easeInOut(duration: 0.15) : .spring(response: 0.35, dampingFraction: 0.9)) {
                        trackpad = true
                        outerCollapsed = false
                    }
                }
                railDivider
                railButton(icon: "keyboard", label: "展开键盘", id: "miniPadExpandKeyboard") {
                    withAnimation(reduceMotion ? .easeInOut(duration: 0.15) : .spring(response: 0.35, dampingFraction: 0.9)) {
                        trackpad = false
                        outerCollapsed = false
                    }
                }
            }
            .padding(2)
            .frame(width: 50)
            .miniPadGlass(Capsule(), interactive: true)

            // Group 2: Dock / All Apps
            Button {
                showingAllApps = true
            } label: {
                Image(systemName: "square.grid.3x3")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 50, height: 50)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .miniPadGlass(Capsule(), interactive: true)
            .accessibilityLabel("全部应用")
            .accessibilityIdentifier("miniPadAllApps")

            // Group 3: Command sticky / More
            VStack(spacing: 0) {
                let cmdActive = stickyModifiers.cmd != .off || stickyModifiers.ctrl != .off || stickyModifiers.opt != .off
                Button {
                    handleStickyTap("cmd")
                } label: {
                    Text(verbatim: "⌘")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(cmdActive ? Color(red: 0.839, green: 0.922, blue: 1.0) : .white)
                        .frame(width: 46, height: 42)
                        .background {
                            if cmdActive {
                                Circle().fill(Color(red: 0.435, green: 0.706, blue: 1.0).opacity(0.25))
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .contextMenu {
                    Button("⌃ Control") { handleStickyTap("ctrl") }
                    Button("⌥ Option") { handleStickyTap("opt") }
                    Button(stickyModifiers.cmd == .locked ? "解锁 ⌘" : "锁定 ⌘") { handleStickyLock("cmd") }
                }
                .accessibilityLabel("Command 修饰键")
                .accessibilityIdentifier("miniPadShortcut-Command")

                railDivider

                railButton(icon: "ellipsis", label: "会话与更多", id: "miniPadMore") {
                    showingSessionPanel = true
                }
            }
            .padding(2)
            .frame(width: 50)
            .miniPadGlass(Capsule(), interactive: true)
        }
        .accessibilityIdentifier("miniPadOuterRail")

        return ZStack {
            if #available(iOS 26, *) {
                GlassEffectContainer(spacing: 10) { rail }
            } else {
                rail
            }
        }
        .frame(width: 50)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
        .padding(.trailing, 10)
        .frame(width: screenSize.width, height: screenSize.height)
    }

    private func railButton(icon: String, label: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: 46, height: 42)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }

    private var railDivider: some View {
        Rectangle()
            .fill(.white.opacity(0.22))
            .frame(width: 24, height: 0.5)
    }

    private func outerExpandedSheet(metrics: MiniPadLayoutMetrics) -> some View {
        let sheetShape = UnevenRoundedRectangle(
            topLeadingRadius: metrics.panelCornerRadius,
            bottomLeadingRadius: 0,
            bottomTrailingRadius: 0,
            topTrailingRadius: metrics.panelCornerRadius,
            style: .continuous
        )
        return ZStack(alignment: .topLeading) {
            Color.clear
                .frame(width: metrics.panelRect.width, height: metrics.panelRect.height)
                .miniPadGlass(sheetShape)
                .offset(x: metrics.panelRect.minX, y: metrics.panelRect.minY)

            MiniPadOuterCompactStrip(
                trackpad: trackpad,
                stickyModifiers: stickyModifiers,
                defaultArrowDirection: defaultArrowDirection,
                onKey: key,
                onStickyTap: handleStickyTap,
                onStickyLock: handleStickyLock,
                onToggleTrackpad: toggleTrackpad,
                onCollapse: {
                    withAnimation(reduceMotion ? .easeInOut(duration: 0.15) : .spring(response: 0.35, dampingFraction: 0.9)) {
                        outerCollapsed = true
                    }
                },
                onArrowFlowerChange: { arrowFlowerState = $0 }
            )
            .frame(width: metrics.stripRect.width, height: metrics.stripRect.height)
            .offset(x: metrics.stripRect.minX, y: metrics.stripRect.minY)
            .disabled(showingEntrance)

            inputSurface(metrics: metrics)
                .disabled(showingEntrance)
        }
    }

    @ViewBuilder
    private func inputSurface(metrics: MiniPadLayoutMetrics) -> some View {
        Group {
            if trackpad {
                MiniPadTrackpad(
                    onMove: move,
                    onClick: click,
                    onScroll: scroll,
                    onZoom: zoom,
                    onDrag: drag,
                    onScrollEnd: model.flushInputScroll,
                    canPan: canPan,
                    onPan: pan
                )
                .id(lease + sourceID)
                .frame(width: metrics.trackpadRect.width, height: metrics.trackpadRect.height)
                .offset(x: metrics.trackpadRect.minX, y: metrics.trackpadRect.minY)
                .transition(.opacity)
            } else {
                MiniPadKeyboard(
                    onKey: key,
                    onText: text,
                    onSystemInput: { openDraft(false) },
                    onDictate: { openDraft(true) },
                    onSwitchInputSource: { _ = model.sendMiniPadShortcut("inputSource") }
                )
                .frame(width: metrics.rowsRect.width, height: metrics.rowsRect.height)
                .offset(x: metrics.rowsRect.minX, y: metrics.rowsRect.minY)
                .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: trackpad)
    }

    private func collapsedPill(screenSize: CGSize, safeBottom: CGFloat) -> some View {
        let pill = HStack(spacing: 0) {
            Button {
                withAnimation(reduceMotion ? .easeInOut(duration: 0.15) : .spring(response: 0.35, dampingFraction: 0.9)) {
                    trackpad = false
                    panelCollapsed = false
                }
            } label: {
                Image(systemName: "keyboard")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 56, height: 46)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("展开键盘")
            .accessibilityIdentifier("miniPadExpandKeyboard")

            Button {
                withAnimation(reduceMotion ? .easeInOut(duration: 0.15) : .spring(response: 0.35, dampingFraction: 0.9)) {
                    trackpad = true
                    panelCollapsed = false
                }
            } label: {
                Image(systemName: "rectangle.split.2x1")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 56, height: 46)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("展开触控板")
            .accessibilityIdentifier("miniPadExpandTrackpad")

            Rectangle()
                .fill(.white.opacity(0.25))
                .frame(width: 0.5, height: 22)
                .padding(.horizontal, 4)

            Button {
                showingSessionPanel = true
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 52, height: 46)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("会话与更多")
            .accessibilityIdentifier("miniPadMore")
        }
        .padding(.horizontal, 6)
        .frame(height: 50)
        .miniPadGlass(Capsule(), interactive: true)
        .accessibilityIdentifier("miniPadCollapsedPill")

        let bottomInset = max(14, safeBottom)
        return pill
            .position(x: screenSize.width / 2, y: screenSize.height - bottomInset - 25)
    }

    private func portraitDockBand(rect: CGRect) -> some View {
        let catalog = DuoDockCatalog(model.remoteWindows, order: model.remoteDockOrder)
        let iconSize: CGFloat = 38
        let spacing: CGFloat = 12
        let horizontalPadding: CGFloat = 12
        let allAppsWidth: CGFloat = 38
        let scrollWidth = max(40, rect.width - horizontalPadding * 2 - allAppsWidth - spacing)
        let totalAppsWidth = CGFloat(catalog.apps.count) * iconSize + CGFloat(max(0, catalog.apps.count - 1)) * spacing
        let overflows = totalAppsWidth > scrollWidth

        return HStack(spacing: spacing) {
            Button {
                showingAllApps = true
            } label: {
                Image(systemName: "square.grid.3x3")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: allAppsWidth, height: iconSize)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.white.opacity(0.10)))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("全部应用")
            .accessibilityIdentifier("miniPadAllApps")

            ScrollView(.horizontal) {
                HStack(spacing: spacing) {
                    ForEach(catalog.apps, id: \.dockKey) { app in
                        let windows = catalog.windows[app.dockKey] ?? [app]
                        let isSelected = model.selectedRemoteWindow?.dockKey == app.dockKey
                        if windows.count > 1 {
                            Menu {
                                ForEach(windows) { window in
                                    Button(window.title.isEmpty ? window.application : window.title) {
                                        selectSource(window)
                                    }
                                }
                            } label: {
                                portraitDockIcon(app, size: iconSize, selected: isSelected)
                            }
                            .accessibilityLabel(app.application)
                            .accessibilityIdentifier("miniPadDockApp-\(app.dockKey)")
                        } else {
                            Button {
                                selectSource(app)
                            } label: {
                                portraitDockIcon(app, size: iconSize, selected: isSelected)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(app.application)
                            .accessibilityIdentifier("miniPadDockApp-\(app.dockKey)")
                        }
                    }
                }
                .padding(.trailing, overflows && !dockAtEnd ? 16 : 0)
                .frame(minWidth: scrollWidth, alignment: .center)
            }
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentOffset.x > 0.5 && geometry.visibleRect.maxX >= geometry.contentSize.width - 1
            } action: { _, atEnd in
                dockAtEnd = atEnd
            }
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .scrollIndicators(.hidden)
            .disabled(showingEntrance || model.catalogLoading || model.windowBusy)
            .accessibilityIdentifier("miniPadDockApps")
        }
        .padding(.horizontal, horizontalPadding)
    }

    private func portraitDockIcon(_ app: RemoteWindow, size: CGFloat, selected: Bool) -> some View {
        VStack(spacing: 3) {
            DockIcon(data: model.remoteAppIcons[app.dockKey], name: app.application)
                .equatable()
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            Circle()
                .fill(selected ? .white : .clear)
                .frame(width: 4, height: 4)
        }
        .contentShape(Rectangle())
    }

    // MARK: - Layer 4: Overlays

    @ViewBuilder
    private func overlaysLayer(metrics: MiniPadLayoutMetrics, winRect: CGRect, safeTop: CGFloat, safeBottom: CGFloat) -> some View {
        if useGlassConnectionEffect && showingEntrance {
            MiniPadGlassRingView(
                hostName: displayHostName,
                statusText: connectionStatusText,
                onCancel: {
                    entrance = .inactive
                    model.disconnectGracefully()
                }
            )
            .position(x: winRect.midX, y: winRect.midY)
            .transition(.opacity)
        }

        if let arrowFlowerState {
            MiniPadArrowFlowerOverlay(state: arrowFlowerState, containerSize: metrics.screenSize)
        }

        if isRecovering || recoveredElapsed != nil {
            MiniPadRecoveryPill(
                hostName: displayHostName,
                elapsed: recoveredElapsed ?? recoveryElapsed,
                recovered: recoveredElapsed != nil
            )
            .position(x: metrics.screenSize.width / 2, y: max(safeTop + 22, 30))
            .allowsHitTesting(false)
            .transition(.opacity)
        }

        if queuedKeyCount > 0 {
            let anchorY = activeCollapsed
                ? (metrics.screenSize.height - max(14, safeBottom) - 74)
                : (metrics.panelRect.minY - 24)
            MiniPadQueuedKeysPill(count: queuedKeyCount)
                .position(x: metrics.screenSize.width / 2, y: max(80, anchorY))
                .allowsHitTesting(false)
                .transition(.opacity)
        }

        if showingSessionPanel {
            Color.black.opacity(0.45)
                .ignoresSafeArea()
                .onTapGesture { showingSessionPanel = false }

            let rtt = model.sample.controlRTTMilliseconds.map { Int($0.rounded()) }
            let networkName = model.connectedNetworkLabel.isEmpty ? model.networkLabel : model.connectedNetworkLabel
            let routeLabel = networkName.isEmpty ? model.mediaRoute.rawValue : networkName
            let isWindowSource = model.selectedRemoteWindow?.displayID == nil
            let sourceLabel = isWindowSource ? (model.selectedRemoteWindow?.label ?? "未选择") : "完整桌面"
            let sizeText = model.selectedRemoteWindow.map { "\(Int($0.widthPoints)) × \(Int($0.heightPoints))" }

            MiniPadSessionPanel(
                hostName: displayHostName,
                quality: MiniPadConnectionQuality(rttMilliseconds: rtt),
                routeLabel: routeLabel,
                rttMilliseconds: rtt,
                sourceLabel: sourceLabel,
                isWindowSource: isWindowSource,
                isLandscapeDesktop: metrics.form == .innerLandscape && !isWindowSource,
                desktopDisplaySizeText: sizeText,
                fastResumeEnabled: $fastResumeEnabled,
                fastResumeTTLMinutes: max(1, model.fastResumeTTLSeconds / 60),
                onSwitchSource: {
                    showingSessionPanel = false
                    switchSourceFromPanel()
                },
                onDictate: {
                    showingSessionPanel = false
                    openDraft(true)
                },
                onSettings: {
                    showingSessionPanel = false
                    settings()
                },
                onDisconnect: {
                    showingSessionPanel = false
                    entrance = .inactive
                    model.disconnectGracefully()
                },
                onDismiss: {
                    showingSessionPanel = false
                }
            )
            .position(x: metrics.screenSize.width / 2, y: metrics.screenSize.height / 2)
            .transition(.opacity.combined(with: .scale(scale: reduceMotion ? 1 : 0.96)))
        }

        if showingAllApps {
            Color.black.opacity(0.45)
                .ignoresSafeArea()
                .onTapGesture { showingAllApps = false }

            let catalog = DuoDockCatalog(model.remoteWindows, order: model.remoteDockOrder)
            MiniPadAllAppsSheet(
                catalog: catalog,
                remoteAppIcons: model.remoteAppIcons,
                selectedWindowID: model.selectedRemoteWindow?.id,
                desktop: desktop,
                onSelect: { window in
                    selectSource(window)
                },
                onDismiss: {
                    showingAllApps = false
                }
            )
            .frame(
                maxWidth: min(380, metrics.screenSize.width - 32),
                maxHeight: min(520, metrics.screenSize.height - 80)
            )
            .position(x: metrics.screenSize.width / 2, y: metrics.screenSize.height / 2)
            .transition(.opacity.combined(with: .scale(scale: reduceMotion ? 1 : 0.96)))
        }
    }

    // MARK: - Source Selection & Rotation

    private func beginEntrance() {
        notice = nil
        if model.selectedRemoteWindow != nil { entranceID = UUID() }
        firstFrameJPEG = nil
        refreshedCatalog = false
        entrance = .waitingForCatalog
    }

    private func openInitialSession() {
        guard !model.running else { return }
        beginEntrance()
        connect()
        if model.running {
            resolveSourceRequest()
        } else {
            entrance = .inactive
        }
    }

    private func resolveSourceRequest() {
        guard model.running, !isRecovering else { return }
        if entrance == .inactive {
            guard model.selectedRemoteWindow == nil else { return }
            beginEntrance()
        }
        guard !deferToWindowRestore, !model.windowBusy else { return }
        if entrance == .openingSource {
            if model.selectedRemoteWindow == nil && model.windowError != nil {
                entrance = .inactive
                notice = "Couldn’t open the Mac desktop. Tap to retry."
                model.stop()
            }
            return
        }
        if let selected = model.selectedRemoteWindow {
            entrance = liveSourceReady ? .inactive : .openingSource
            if selected.displayID == nil && model.wallpaperJPEG == nil {
                model.requestWallpaper()
            }
            return
        }
        guard model.windowSupported, !model.catalogLoading else { return }

        switch currentForm {
        case .innerPortrait:
            if let target = model.preferredFrontmostWindow ?? desktop {
                selectInitialSource(target)
            } else if !refreshedCatalog {
                refreshedCatalog = true
                model.refreshRemoteWindows()
            }
        case .innerLandscape:
            if let desktop {
                selectInitialSource(desktop)
            } else if !refreshedCatalog {
                refreshedCatalog = true
                model.refreshRemoteWindows()
            }
        case .outerPortrait, .outerLandscape:
            if let target = desktop ?? model.preferredFrontmostWindow {
                selectInitialSource(target)
            } else if !refreshedCatalog {
                refreshedCatalog = true
                model.refreshRemoteWindows()
            }
        }
    }

    private func selectInitialSource(_ target: RemoteWindow) {
        entrance = .openingSource
        let wantsPreview = target.displayID != nil
        if target.displayID == nil {
            lastPortraitWindow = target
            userChoseDesktopInPortrait = false
        }
        model.selectRemoteWindow(target, wantsMiniPadPreview: wantsPreview)
        if target.displayID == nil {
            model.requestWallpaper()
        }
    }

    private func selectSource(_ window: RemoteWindow) {
        guard model.running, model.windowSupported, !model.windowBusy, !model.catalogLoading else { return }
        let wantsPreview = window.displayID != nil
        if window.displayID == nil {
            lastPortraitWindow = window
            userChoseDesktopInPortrait = false
        } else if currentForm == .innerPortrait {
            userChoseDesktopInPortrait = true
        }
        if entrance != .inactive {
            entrance = .openingSource
        }
        model.selectRemoteWindow(window, wantsMiniPadPreview: wantsPreview)
        if window.displayID == nil {
            model.requestWallpaper()
        }
    }

    private func handleFormTransition(from oldForm: MiniPadDisplayForm, to newForm: MiniPadDisplayForm) {
        guard oldForm != newForm, model.running, model.windowSupported,
              !model.catalogLoading, !model.windowBusy, !isRecovering, !deferToWindowRestore else { return }

        if oldForm == .innerPortrait && newForm == .innerLandscape {
            if let current = model.selectedRemoteWindow, current.displayID == nil {
                lastPortraitWindow = current
                if let desktop {
                    model.selectRemoteWindow(desktop, wantsMiniPadPreview: true)
                }
            }
        } else if oldForm == .innerLandscape && newForm == .innerPortrait {
            userChoseDesktopInPortrait = false
            if model.selectedRemoteWindow?.displayID != nil {
                if let target = resolvedLastPortraitWindow() ?? model.preferredFrontmostWindow {
                    model.selectRemoteWindow(target, wantsMiniPadPreview: false)
                    model.requestWallpaper()
                }
            }
        } else if (newForm == .outerPortrait || newForm == .outerLandscape) && model.selectedRemoteWindow == nil {
            if let target = desktop ?? model.preferredFrontmostWindow {
                selectInitialSource(target)
            }
        }
    }

    private func resolvedLastPortraitWindow() -> RemoteWindow? {
        guard let saved = lastPortraitWindow else { return nil }
        return model.remoteWindows.first(where: { $0.id == saved.id })
            ?? model.remoteWindows.first(where: { $0.number == saved.number && $0.processID == saved.processID })
    }

    private func switchSourceFromPanel() {
        if model.selectedRemoteWindow?.displayID == nil {
            if let desktop {
                selectSource(desktop)
            } else {
                showingAllApps = true
            }
        } else if let window = resolvedLastPortraitWindow() ?? model.preferredFrontmostWindow {
            selectSource(window)
        } else {
            showingAllApps = true
        }
    }

    private var entranceFrameRequest: MiniPadFrameRequest? {
        guard !useGlassConnectionEffect, entrance == .openingSource, firstFrameJPEG == nil, !model.windowBusy,
              let window = model.selectedRemoteWindow,
              window.widthPoints > 0, window.heightPoints > 0, let track = model.track else { return nil }
        let id = entranceID
        return MiniPadFrameRequest(id: id, track: track, sourceAspect: window.widthPoints / window.heightPoints) { [weak track] jpeg in
            guard entranceID == id, entrance == .openingSource, let track, model.track === track,
                  model.selectedRemoteWindow?.id == window.id, !model.windowBusy else { return }
            firstFrameJPEG = jpeg
        }
    }

    // MARK: - Helpers & Input Routing

    private func makeDockItems(from catalog: DuoDockCatalog) -> [MiniPadDockItem] {
        catalog.apps.map { app in
            MiniPadDockItem(
                id: app.dockKey,
                name: app.application,
                iconData: model.remoteAppIcons[app.dockKey],
                isSelected: model.selectedRemoteWindow?.dockKey == app.dockKey
            )
        }
    }

    private func handleDockItemTap(_ item: MiniPadDockItem, catalog: DuoDockCatalog) {
        let windows = catalog.windows[item.id] ?? []
        if windows.count == 1, let target = windows.first {
            selectSource(target)
        } else if windows.count > 1 {
            showingAllApps = true
        }
    }

    private func toggleTrackpad(_ enabled: Bool) {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
            trackpad = enabled
        }
    }

    private func handleStickyTap(_ modifier: String) {
        stickyModifiers.tap(modifier, at: ProcessInfo.processInfo.systemUptime)
    }

    private func handleStickyLock(_ modifier: String) {
        stickyModifiers.toggleLock(modifier)
    }

    private func openDraft(_ dictation: Bool) {
        guard controllable else { return }
        draft = Draft(dictation: dictation, lease: lease, source: sourceID)
    }

    private func key(_ keyName: String, _ modifiers: [String]) {
        let merged = stickyModifiers.applyAndConsume(to: modifiers)
        if !model.canControl && isRecovering {
            let now = ProcessInfo.processInfo.systemUptime
            keyQueue.enqueue(key: keyName, modifiers: merged, at: now)
            queuedKeyCount = keyQueue.validCount(at: now)
            return
        }
        sendResolvedKey(keyName, merged)
    }

    private func sendResolvedKey(_ keyName: String, _ modifiers: [String]) {
        guard model.canControl else { return }
        if keyName == " ", modifiers == ["cmd"] {
            model.sendMiniPadShortcut("spotlight")
            return
        }
        if keyName == " ", modifiers == ["ctrl"] {
            model.sendMiniPadShortcut("inputSource")
            return
        }
        if model.controlState?.focus == nil {
            model.sendInput(kind: "focus")
        }
        model.sendInput(kind: "key", key: keyName, modifiers: modifiers)
    }

    private func drainKeyQueueIfReady() {
        guard model.canControl, model.controlLease != nil else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let pending = keyQueue.drainValid(at: now)
        queuedKeyCount = 0
        guard !pending.isEmpty else { return }
        for item in pending {
            sendResolvedKey(item.key, item.modifiers)
        }
    }

    private func text(_ value: String) {
        guard controllable, !value.isEmpty else { return }
        if model.controlState?.focus == nil { model.sendInput(kind: "focus") }
        model.sendInput(kind: "insertText", text: value)
    }

    private var pointer: CGPoint {
        cursor ?? CGPoint(x: viewport.source.width / 2, y: viewport.source.height / 2)
    }

    private func move(_ delta: CGPoint) {
        let g = viewport.geometry
        guard model.canControl, g.isValid else { return }
        let next = CGPoint(
            x: min(max(0, pointer.x + delta.x / g.scale), g.source.width - 0.01),
            y: min(max(0, pointer.y + delta.y / g.scale), g.source.height - 0.01)
        )
        cursor = next
        if viewport.zoom > 1 { viewport.reveal(CGRect(origin: next, size: CGSize(width: 1, height: 1))) }
    }

    private func click() {
        guard model.canControl, viewport.geometry.isValid else { return }
        cursor = pointer
        model.sendInput(kind: "click", x: pointer.x, y: pointer.y)
    }

    private func scroll(_ delta: CGPoint) {
        let g = viewport.geometry
        guard model.canControl, g.isValid else { return }
        model.queueInputScroll(point: pointer, delta: CGSize(width: delta.x / g.scale, height: delta.y / g.scale))
    }

    private func pan(_ delta: CGPoint) -> CGPoint {
        guard canPan else { return .zero }
        let previous = viewport.geometry
        let pointerOnScreen = previous.displayPoint(for: pointer)
        viewport.handle(.pan(CGSize(width: delta.x, height: delta.y)))

        // The picture moves underneath the client-side pointer. The next click
        // still lands where the arrow is visible, even after crossing the desktop.
        let current = viewport.geometry
        let applied = CGPoint(
            x: current.contentRect.minX - previous.contentRect.minX,
            y: current.contentRect.minY - previous.contentRect.minY
        )
        if model.canControl, applied != .zero {
            let center = CGPoint(x: current.viewport.width / 2, y: current.viewport.height / 2)
            cursor = current.sourcePoint(at: pointerOnScreen) ?? current.sourcePoint(at: center)
        }
        return applied
    }

    private func zoom(_ factor: CGFloat) {
        guard viewport.geometry.isValid else { return }
        viewport.handle(.zoom(factor, viewport.geometry.displayPoint(for: pointer)))
    }

    private func drag(_ phase: MiniPadDragPhase, _ delta: CGPoint) {
        guard model.canControl, viewport.geometry.isValid, model.miniPadControlSupported else { return }
        let kind: String
        switch phase {
        case .began: kind = "dragBegin"
        case .changed: move(delta); kind = "dragMove"
        case .ended: kind = "dragEnd"
        case .cancelled: kind = "dragCancel"
        }
        model.sendInput(kind: kind, x: pointer.x, y: pointer.y)
    }

    private func reportWorkspaceState(metrics: MiniPadLayoutMetrics, windowSize: CGSize) {
        onWorkspaceStateChange(metrics.form, activeCollapsed, queuedKeyCount, windowSize)
    }

    private static func currentWindowSafeArea() -> UIEdgeInsets {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first(where: { $0.activationState == .foregroundActive })?.windows.first(where: \.isKeyWindow)?.safeAreaInsets
        ?? UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first?.windows.first?.safeAreaInsets
        ?? .zero
    }
}

private struct WindowSafeAreaProbe: UIViewRepresentable {
    let onChange: (UIEdgeInsets) -> Void

    func makeUIView(context: Context) -> ProbeView {
        ProbeView(onChange: onChange)
    }

    func updateUIView(_ view: ProbeView, context: Context) {
        view.onChange = onChange
        view.reportIfChanged()
    }

    final class ProbeView: UIView {
        var onChange: (UIEdgeInsets) -> Void
        private var lastInsets: UIEdgeInsets?

        init(onChange: @escaping (UIEdgeInsets) -> Void) {
            self.onChange = onChange
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            backgroundColor = .clear
            isOpaque = false
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            reportIfChanged()
        }

        override func safeAreaInsetsDidChange() {
            super.safeAreaInsetsDidChange()
            reportIfChanged()
        }

        func reportIfChanged() {
            guard let window else { return }
            let insets = window.safeAreaInsets
            guard insets != lastInsets else { return }
            lastInsets = insets
            DispatchQueue.main.async { [weak self] in
                self?.onChange(insets)
            }
        }
    }
}
#endif
