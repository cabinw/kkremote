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

    @State private var windowSafeArea: UIEdgeInsets = .zero
    @State private var currentForm: MiniPadDisplayForm = .innerPortrait
    @State private var panelCollapsed = false
    @State private var outerCollapsed = true
    @State private var dockExpanded = false
    @State private var topToolbarExpanded = false
    @State private var minimapImage: UIImage? = nil
    @State private var trackpad = false
    @State private var cursor: CGPoint?
    @AppStorage("miniPadAutoKeyboardOnTextInput") private var autoKeyboardOnTextInput = true
    @AppStorage("miniPadOuterEdgePanMode") private var outerEdgePanMode = true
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
    @State private var activeDesktopDockKey: String?
    @State private var visibleVoiceError: String? = nil

    private struct Draft: Identifiable {
        let id = UUID()
        let dictation: Bool
        let lease: String
        let source: String
    }

    private struct SourceSelectionState: Equatable {
        let running, supported, loading, switching, restoring, recovering, fastResuming: Bool
        let desktop, frontmost, source, error: String?
    }

    private var desktop: RemoteWindow? { model.remoteWindows.first { $0.displayID != nil } }
    private var isDesktopMode: Bool { model.selectedRemoteWindow?.displayID != nil }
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
            fastResuming: model.isFastResuming,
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
        let g = viewport.geometry
        guard model.running, !model.windowBusy, model.track != nil,
              model.sample.framesDecoded > 0, g.isValid else { return false }
        return viewport.zoom > 1
            || g.contentSize.width > g.viewport.width + 0.5
            || g.contentSize.height > g.viewport.height + 0.5
    }

    private var sourceID: String { model.selectedRemoteWindow?.id ?? "" }
    private var lease: String { model.controlLease ?? "" }
    private var outerEdgePanActive: Bool {
        isOuterDisplay && outerCollapsed && outerEdgePanMode && showingSession
    }
    private var minimapRefreshKey: String {
        "\(showingSession)-\(!activeCollapsed)-\(hasLiveVideoFrame)-\(sourceID)"
    }

    private var connectionStatusText: String {
        if model.windowBusy { return "正在打开画面…" }
        if model.windowSupported { return "正在等待首帧…" }
        return model.status.isEmpty ? "正在连接 Mac…" : model.status
    }

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let isPortrait = size.height >= size.width
            let isInnerPortrait = !isOuterDisplay && isPortrait
            let measuredSafeTop = max(proxy.safeAreaInsets.top, windowSafeArea.top)
            let measuredSafeBottom = max(proxy.safeAreaInsets.bottom, windowSafeArea.bottom)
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
                    .clipped()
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
                    controlsLayer(metrics: metrics, safeTop: effectiveSafeTop, safeBottom: effectiveSafeBottom)
                        .frame(width: size.width, height: size.height, alignment: .topLeading)

                    // Layer 3.5: Top collapsible clear Liquid Glass handle & expanded toolbar
                    if !isRecovering && recoveredElapsed == nil && !showingSessionPanel && !showingAllApps {
                        if topToolbarExpanded {
                            Color.black.opacity(0.001)
                                .frame(width: size.width, height: size.height)
                                .contentShape(Rectangle())
                                .onTapGesture { collapseTopToolbar() }
                        }

                        MiniPadTopToolbar(
                            expanded: topToolbarExpanded,
                            trackpad: trackpad,
                            panelCollapsed: activeCollapsed,
                            voiceActive: model.remoteVoiceActive,
                            onExpand: {
                                withAnimation(reduceMotion ? .easeInOut(duration: 0.14) : .spring(response: 0.30, dampingFraction: 0.84)) {
                                    topToolbarExpanded = true
                                }
                            },
                            onCollapse: collapseTopToolbar,
                            onVoice: {
                                collapseTopToolbar()
                                triggerVoiceInput()
                            },
                            onTrackpad: {
                                collapseTopToolbar()
                                expandPanel(trackpad: true)
                            },
                            onKeyboard: {
                                collapseTopToolbar()
                                expandPanel(trackpad: false)
                            },
                            onPaste: {
                                collapseTopToolbar()
                                pasteFromClipboardOrDraft()
                            },
                            onMore: {
                                collapseTopToolbar()
                                showingSessionPanel = true
                            }
                        )
                        .padding(.top, max(effectiveSafeTop + 4, 8))
                        .frame(width: size.width, height: size.height, alignment: .top)
                        .animation(
                            reduceMotion ? .easeInOut(duration: 0.14) : .spring(response: 0.30, dampingFraction: 0.84),
                            value: topToolbarExpanded
                        )
                    }
                }

                // Layer 4: Overlays
                overlaysLayer(metrics: metrics, winRect: winRect, safeTop: effectiveSafeTop, safeBottom: effectiveSafeBottom)
                    .environment(\.colorScheme, .dark)
            }
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .clipped()
            .coordinateSpace(name: MiniPadArrowFlowerOverlay.coordinateSpaceName)
            .onAppear {
                windowSafeArea = Self.currentWindowSafeArea()
                currentForm = metrics.form
                reportWorkspaceState(metrics: metrics, windowSize: winRect.size)
                if showingSession {
                    model.updateWindowViewport(winRect.size, displayScale: Double(displayScale))
                }
            }
            .onChange(of: size) { _, _ in
                windowSafeArea = Self.currentWindowSafeArea()
            }
            .onChange(of: metrics.form) { _, nextForm in
                windowSafeArea = Self.currentWindowSafeArea()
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
                    if !viewport.fillsViewport {
                        viewport.setFillsViewport(true)
                    }
                    model.updateWindowViewport(winRect.size, displayScale: Double(displayScale))
                }
            }
            .onChange(of: queuedKeyCount) { _, _ in
                reportWorkspaceState(metrics: metrics, windowSize: winRect.size)
            }
        }
        .ignoresSafeArea(.container, edges: .all)
        .ignoresSafeArea(.keyboard)
        .statusBarHidden(true)
        .defersSystemGestures(on: outerEdgePanActive ? [.leading] : [])
        .persistentSystemOverlays(outerEdgePanActive ? .hidden : .automatic)
        .sheet(item: $draft) { item in
            MiniPadDraftSheet(dictation: item.dictation) { value in
                guard controllable, lease == item.lease, sourceID == item.source else { return }
                text(value)
            }
        }
        .onAppear {
            if !viewport.fillsViewport {
                viewport.setFillsViewport(true)
            }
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
            if ready, entrance != .inactive {
                withAnimation(reduceMotion ? .easeOut(duration: 0.1) : .easeOut(duration: 0.35)) {
                    entrance = .inactive
                }
                onDesktopRevealed()
            }
        }
        .onChange(of: model.running) { _, running in
            if running {
                if !viewport.fillsViewport {
                    viewport.setFillsViewport(true)
                }
            } else if !isRecovering {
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
                activeDesktopDockKey = nil
                panelCollapsed = false
                outerCollapsed = true
                dockExpanded = false
                topToolbarExpanded = false
                minimapImage = nil
                visibleVoiceError = nil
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
            activeDesktopDockKey = nil
            minimapImage = nil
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
        .onChange(of: model.textInputActivationID) { _, newValue in
            guard newValue > 0, autoKeyboardOnTextInput, trackpad, !activeCollapsed else { return }
            toggleTrackpad(false)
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
                topToolbarExpanded = false
                if model.remoteVoiceActive {
                    model.stopRemoteVoiceInput()
                }
            }
        }
        .task(id: minimapRefreshKey) {
            guard showingSession, !activeCollapsed, hasLiveVideoFrame, let snapshotController else { return }
            while !Task.isCancelled {
                snapshotController.captureThumbnail(maxDimension: 160) { img in
                    if let img {
                        minimapImage = img
                    }
                }
                do { try await Task.sleep(for: .milliseconds(450)) } catch { return }
            }
        }
        .onChange(of: model.remoteVoiceError) { _, newError in
            visibleVoiceError = newError
        }
        .onChange(of: model.remoteVoiceActive) { _, active in
            if active {
                visibleVoiceError = nil
            }
        }
        .task(id: visibleVoiceError) {
            guard visibleVoiceError != nil else { return }
            do {
                try await Task.sleep(for: .seconds(4))
            } catch {
                return
            }
            visibleVoiceError = nil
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
                            cursorOverlay(at: viewport.geometry.displayPoint(for: cursor))
                        }
                    }
                    .allowsHitTesting(entrance == .inactive && !isRecovering)
                    .accessibilityHidden(entrance != .inactive || isRecovering)
            }

            if isRecovering && !hasLiveVideoFrame, let resumeSnapshot {
                Image(uiImage: resumeSnapshot)
                    .resizable()
                    .scaledToFill()
                    .frame(width: winRect.width, height: winRect.height)
                    .clipped()
                    .saturation(0.75)
                    .brightness(-0.18)
                    .allowsHitTesting(false)
            }

            if !useGlassConnectionEffect && showingEntrance {
                MiniPadPulseLoadingView(statusText: connectionStatusText)
                    .frame(width: winRect.width, height: winRect.height)
                    .transition(.opacity)
                    .allowsHitTesting(false)
            }
        }
        .animation(reduceMotion ? .easeOut(duration: 0.1) : .easeOut(duration: 0.35), value: showingEntrance)
    }

    @ViewBuilder
    private func cursorOverlay(at p: CGPoint) -> some View {
        if let shape = model.remoteCursor,
           let png = model.remoteCursorPNG(for: shape),
           let uiImage = UIImage(data: png) {
            let scale: CGFloat = 0.78
            let w = max(8, CGFloat(shape.widthPoints) * scale)
            let h = max(8, CGFloat(shape.heightPoints) * scale)
            let hx = CGFloat(shape.hotSpotX) * scale
            let hy = CGFloat(shape.hotSpotY) * scale
            Image(uiImage: uiImage)
                .interpolation(.high)
                .resizable()
                .frame(width: w, height: h)
                .shadow(color: .black.opacity(0.28), radius: 2, y: 1)
                .position(x: p.x - hx + w / 2, y: p.y - hy + h / 2)
                .allowsHitTesting(false)
        } else {
            ZStack {
                Image(systemName: "cursorarrow")
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(.white)
                Image(systemName: "cursorarrow")
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(.black)
            }
            .shadow(color: .black.opacity(0.45), radius: 1, y: 0.5)
            .position(x: p.x + 4, y: p.y + 5.5)
            .allowsHitTesting(false)
        }
    }

    // MARK: - Layer 3: Controls

    @ViewBuilder
    private func controlsLayer(metrics: MiniPadLayoutMetrics, safeTop: CGFloat, safeBottom: CGFloat) -> some View {
        switch metrics.form {
        case .innerPortrait:
            ZStack(alignment: .topLeading) {
                if !panelCollapsed {
                    innerPortraitPanel(metrics: metrics)
                        .environment(\.colorScheme, .dark)
                        .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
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
                        .environment(\.colorScheme, .dark)
                        .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(
                reduceMotion ? .easeInOut(duration: 0.15) : .spring(response: 0.35, dampingFraction: 0.9),
                value: panelCollapsed
            )

        case .outerPortrait, .outerLandscape:
            ZStack(alignment: .topLeading) {
                if outerCollapsed {
                    MiniPadOuterEdgePanOverlay(
                        zones: MiniPadOuterEdgeZones(
                            screenSize: metrics.screenSize,
                            safeTop: safeTop,
                            bottomExclusion: MiniPadOuterEdgeZones.recommendedBottomExclusion(safeBottom: safeBottom)
                        ),
                        enabled: outerEdgePanMode && !showingEntrance && !showingSessionPanel && !showingAllApps,
                        canPan: canPan,
                        onPan: panOuterEdge
                    )
                    outerVerticalRail(screenSize: metrics.screenSize)
                        .transition(.opacity)
                } else {
                    outerExpandedSheet(metrics: metrics)
                        .environment(\.colorScheme, .dark)
                        .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(
                reduceMotion ? .easeInOut(duration: 0.15) : .spring(response: 0.35, dampingFraction: 0.9),
                value: outerCollapsed
            )
        }
    }

    private func bottomGlassSheet(metrics: MiniPadLayoutMetrics) -> some View {
        let sheetShape = UnevenRoundedRectangle(
            topLeadingRadius: metrics.panelCornerRadius,
            bottomLeadingRadius: 0,
            bottomTrailingRadius: 0,
            topTrailingRadius: metrics.panelCornerRadius,
            style: .continuous
        )
        let isOuter = metrics.form == .outerPortrait || metrics.form == .outerLandscape
        return sheetShape
            .fill(
                LinearGradient(
                    colors: [
                        Color(red: 0.169, green: 0.180, blue: 0.212).opacity(isOuter ? 0.50 : 0.68),
                        Color(red: 0.090, green: 0.098, blue: 0.122).opacity(isOuter ? 0.62 : 0.78)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .frame(width: metrics.panelRect.width, height: metrics.panelRect.height)
            .miniPadGlass(sheetShape)
            .overlay(alignment: .top) {
                Rectangle()
                    .fill(.white.opacity(0.16))
                    .frame(height: 0.5)
                    .allowsHitTesting(false)
            }
    }

    @ViewBuilder
    private func bottomToolbarLayer(metrics: MiniPadLayoutMetrics, compact: Bool, isOuter: Bool) -> some View {
        let catalog = DuoDockCatalog(model.remoteWindows, order: model.remoteDockOrder)
        let dockItems = makeDockItems(from: catalog)
        let g = viewport.geometry
        let sourceAspect: CGFloat? = g.isValid ? (g.source.width / g.source.height) : nil
        let visibleRect = g.isValid
            ? MiniPadMinimapMath.visibleNormalizedRect(
                source: g.source,
                viewport: g.viewport,
                contentRect: g.contentRect,
                scale: g.scale
            )
            : CGRect(x: 0, y: 0, width: 1, height: 1)
        let cursorNormalized: CGPoint? = (trackpad && g.isValid)
            ? cursor.flatMap { MiniPadMinimapMath.normalizedPoint(forCursor: $0, source: g.source) }
            : nil

        let toggleDock = {
            withAnimation(reduceMotion ? .easeInOut(duration: 0.14) : .spring(response: 0.30, dampingFraction: 0.84)) {
                dockExpanded.toggle()
            }
        }
        let collapsePanel = {
            withAnimation(reduceMotion ? .easeInOut(duration: 0.15) : .spring(response: 0.35, dampingFraction: 0.9)) {
                if isOuter {
                    outerCollapsed = true
                } else {
                    panelCollapsed = true
                }
            }
        }

        Group {
            if isOuter {
                MiniPadOuterBottomToolbar(
                    dockExpanded: dockExpanded,
                    trackpad: trackpad,
                    stickyModifiers: stickyModifiers,
                    dockApps: dockItems,
                    sourceAspect: sourceAspect,
                    visibleNormalizedRect: visibleRect,
                    cursorNormalized: cursorNormalized,
                    minimapImage: minimapImage,
                    wallpaperJPEG: model.wallpaperJPEG,
                    onToggleDock: toggleDock,
                    onSelectApp: { item in handleDockItemTap(item, catalog: catalog) },
                    onAllApps: { showingAllApps = true },
                    onKey: key,
                    onStickyTap: handleStickyTap,
                    onStickyLock: handleStickyLock,
                    onToggleTrackpad: toggleTrackpad,
                    onCollapse: collapsePanel,
                    onPanToNormalized: { viewport.setNormalizedViewportCenter($0) },
                    onResetViewport: { viewport.fit() }
                )
            } else {
                MiniPadBottomToolbar(
                    dockExpanded: dockExpanded,
                    trackpad: trackpad,
                    stickyModifiers: stickyModifiers,
                    dockApps: dockItems,
                    compact: compact,
                    sourceAspect: sourceAspect,
                    visibleNormalizedRect: visibleRect,
                    cursorNormalized: cursorNormalized,
                    minimapImage: minimapImage,
                    wallpaperJPEG: model.wallpaperJPEG,
                    onToggleDock: toggleDock,
                    onSelectApp: { item in handleDockItemTap(item, catalog: catalog) },
                    onAllApps: { showingAllApps = true },
                    onKey: key,
                    onStickyTap: handleStickyTap,
                    onStickyLock: handleStickyLock,
                    onToggleTrackpad: toggleTrackpad,
                    onCollapse: collapsePanel,
                    onPanToNormalized: { viewport.setNormalizedViewportCenter($0) },
                    onResetViewport: { viewport.fit() }
                )
            }
        }
        .frame(width: metrics.dockBandRect.width, height: metrics.dockBandRect.height)
        .offset(x: metrics.dockBandRect.minX, y: metrics.dockBandRect.minY)
    }

    private func innerPortraitPanel(metrics: MiniPadLayoutMetrics) -> some View {
        ZStack(alignment: .topLeading) {
            bottomGlassSheet(metrics: metrics)
                .offset(x: metrics.panelRect.minX, y: metrics.panelRect.minY)

            inputSurface(metrics: metrics)
                .disabled(showingEntrance)

            bottomToolbarLayer(metrics: metrics, compact: true, isOuter: false)
        }
    }

    private func innerLandscapeControls(metrics: MiniPadLayoutMetrics) -> some View {
        ZStack(alignment: .topLeading) {
            bottomGlassSheet(metrics: metrics)
                .overlay(alignment: .bottom) {
                    Capsule()
                        .fill(.white.opacity(0.28))
                        .frame(width: 134, height: 4)
                        .padding(.bottom, 5)
                        .allowsHitTesting(false)
                }
                .offset(x: metrics.panelRect.minX, y: metrics.panelRect.minY)

            inputSurface(metrics: metrics)
                .disabled(showingEntrance)

            bottomToolbarLayer(metrics: metrics, compact: false, isOuter: false)
        }
    }

    private func outerVerticalRail(screenSize: CGSize) -> some View {
        let rail = VStack(spacing: 10) {
            // Group 1: Dictation / Trackpad / Keyboard / Arrow
            VStack(spacing: 0) {
                railButton(
                    icon: model.remoteVoiceActive ? "mic.fill" : "mic",
                    label: model.remoteVoiceActive ? "停止电脑语音输入" : "电脑语音输入",
                    tint: model.remoteVoiceActive ? .red : .primary,
                    id: "miniPadOuterDictate",
                    action: triggerVoiceInput
                )
                .background {
                    if model.remoteVoiceActive {
                        Circle()
                            .fill(Color.red.opacity(0.18))
                            .frame(width: 34, height: 34)
                    }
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
                railDivider
                MiniPadArrowButton(
                    defaultDirection: .right,
                    width: 46,
                    height: 40,
                    isCompact: false,
                    showsCapsuleChrome: false,
                    useSystemArrowIcon: true,
                    foregroundStyleColor: .primary,
                    accessibilityID: "miniPadOuterArrowRight",
                    onSend: {
                        MiniPadKeyboardFeedback.shared.play(.modifier)
                        key($0.keyName, [])
                    },
                    onFlowerChange: { arrowFlowerState = $0 }
                )
                railDivider
                railButton(icon: "return.left", label: "回车", id: "miniPadOuterReturn") {
                    MiniPadKeyboardFeedback.shared.play(.modifier)
                    key("return", [])
                }
            }
            .padding(2)
            .frame(width: 50)
            .miniPadOuterRailGlass(Capsule(), interactive: true)

            // Group 2: Dock / All Apps
            Button {
                showingAllApps = true
            } label: {
                Image(systemName: "square.grid.3x3")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 50, height: 50)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .miniPadOuterRailGlass(Capsule(), interactive: true)
            .accessibilityLabel("全部应用")
            .accessibilityIdentifier("miniPadAllApps")

            // Group 3: Command sticky / More
            VStack(spacing: 0) {
                let cmdActive = stickyModifiers.cmd != .off || stickyModifiers.ctrl != .off || stickyModifiers.opt != .off
                Button {
                    handleStickyTap("cmd")
                } label: {
                    Text(verbatim: "⌘")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(cmdActive ? Color.accentColor : Color.primary)
                        .frame(width: 46, height: 40)
                        .background {
                            if cmdActive {
                                Circle().fill(Color.accentColor.opacity(0.22))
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
            .miniPadOuterRailGlass(Capsule(), interactive: true)
        }
        .accessibilityElement(children: .contain)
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

    private func railButton(icon: String, label: String, tint: Color = .primary, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 46, height: 40)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }

    private var railDivider: some View {
        Rectangle()
            .fill(.primary.opacity(0.18))
            .frame(width: 24, height: 0.5)
    }

    private func outerExpandedSheet(metrics: MiniPadLayoutMetrics) -> some View {
        ZStack(alignment: .topLeading) {
            bottomGlassSheet(metrics: metrics)
                .offset(x: metrics.panelRect.minX, y: metrics.panelRect.minY)

            inputSurface(metrics: metrics)
                .disabled(showingEntrance)

            bottomToolbarLayer(metrics: metrics, compact: false, isOuter: true)
        }
    }

    @ViewBuilder
    private func inputSurface(metrics: MiniPadLayoutMetrics) -> some View {
        Group {
            if trackpad {
                MiniPadTrackpad(
                    onMove: move,
                    onClick: click,
                    onSecondaryClick: secondaryClick,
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
                    onDictate: triggerVoiceInput,
                    onSwitchInputSource: { _ = model.sendMiniPadShortcut("inputSource") },
                    voiceActive: model.remoteVoiceActive,
                    voiceLevel: model.remoteVoiceLevel
                )
                .frame(width: metrics.rowsRect.width, height: metrics.rowsRect.height)
                .offset(x: metrics.rowsRect.minX, y: metrics.rowsRect.minY)
                .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: trackpad)
    }

    private func collapseTopToolbar() {
        withAnimation(reduceMotion ? .easeInOut(duration: 0.14) : .spring(response: 0.28, dampingFraction: 0.88)) {
            topToolbarExpanded = false
        }
    }

    private func expandPanel(trackpad enableTrackpad: Bool) {
        withAnimation(reduceMotion ? .easeInOut(duration: 0.15) : .spring(response: 0.35, dampingFraction: 0.9)) {
            trackpad = enableTrackpad
            if isOuterDisplay {
                outerCollapsed = false
            } else {
                panelCollapsed = false
            }
        }
        if enableTrackpad, model.canControl, viewport.geometry.isValid {
            model.queuePointerHover(point: pointer)
        }
    }

    private func pasteFromClipboardOrDraft() {
        let pasted = UIPasteboard.general.string ?? ""
        if !pasted.isEmpty {
            text(pasted)
        } else {
            openDraft(false)
        }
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

        let voiceAnchorY = activeCollapsed
            ? (metrics.screenSize.height - max(14, safeBottom) - 74)
            : max(80, metrics.panelRect.minY - 26)
        let resolvedVoiceY = queuedKeyCount > 0 ? max(80, voiceAnchorY - 40) : voiceAnchorY
        if model.remoteVoiceActive {
            MiniPadVoiceActivePill(level: model.remoteVoiceLevel, onStop: { model.stopRemoteVoiceInput() })
                .position(x: metrics.screenSize.width / 2, y: resolvedVoiceY)
                .transition(.scale(scale: reduceMotion ? 1 : 0.92).combined(with: .opacity))
        } else if let voiceErr = visibleVoiceError {
            MiniPadVoiceErrorPill(message: voiceErr, maxWidth: min(metrics.screenSize.width - 32, 420))
                .position(x: metrics.screenSize.width / 2, y: resolvedVoiceY)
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
                desktopAudioEnabled: $model.desktopAudioEnabled,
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
        if !viewport.fillsViewport {
            viewport.setFillsViewport(true)
        }
        beginEntrance()
        connect()
        if model.running {
            resolveSourceRequest()
        } else {
            entrance = .inactive
        }
    }

    private func resolveSourceRequest() {
        guard model.running, !model.isFastResuming else { return }
        if !isRecovering, entrance == .inactive {
            guard model.selectedRemoteWindow == nil else { return }
            beginEntrance()
        }
        guard !deferToWindowRestore, !model.windowBusy else { return }
        if !isRecovering, entrance == .openingSource {
            if model.selectedRemoteWindow == nil && model.windowError != nil {
                entrance = .inactive
                notice = "Couldn’t open the Mac desktop. Tap to retry."
                model.stop()
            }
            return
        }
        if let selected = model.selectedRemoteWindow {
            if !isRecovering {
                entrance = liveSourceReady ? .inactive : .openingSource
            }
            if selected.displayID == nil && model.wallpaperJPEG == nil {
                model.requestWallpaper()
            }
            return
        }
        guard model.windowSupported, !model.catalogLoading else { return }

        switch currentForm {
        case .innerPortrait, .innerLandscape, .outerPortrait, .outerLandscape:
            if let target = desktop ?? model.preferredFrontmostWindow {
                selectInitialSource(target)
            } else if !refreshedCatalog {
                refreshedCatalog = true
                model.refreshRemoteWindows()
            }
        }
    }

    private func selectInitialSource(_ target: RemoteWindow) {
        if !isRecovering {
            entrance = .openingSource
        }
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
              !model.catalogLoading, !model.windowBusy, !model.isFastResuming, !deferToWindowRestore,
              model.selectedRemoteWindow == nil else { return }

        if let target = desktop ?? model.preferredFrontmostWindow {
            selectInitialSource(target)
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

    private func activateDockApp(_ app: RemoteWindow) {
        guard model.canControl else { return }
        activeDesktopDockKey = app.dockKey
        _ = model.activateRemoteApp(app)
    }

    private func makeDockItems(from catalog: DuoDockCatalog) -> [MiniPadDockItem] {
        let selectedKey = isDesktopMode
            ? (activeDesktopDockKey ?? model.preferredFrontmostWindow?.dockKey)
            : model.selectedRemoteWindow?.dockKey
        return catalog.apps.map { app in
            MiniPadDockItem(
                id: app.dockKey,
                name: app.application,
                iconData: model.remoteAppIcons[app.dockKey],
                isSelected: selectedKey == app.dockKey
            )
        }
    }

    private func handleDockItemTap(_ item: MiniPadDockItem, catalog: DuoDockCatalog) {
        if isDesktopMode {
            if let app = catalog.apps.first(where: { $0.dockKey == item.id }) {
                activateDockApp(app)
            }
            return
        }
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
        if enabled, model.canControl, viewport.geometry.isValid {
            model.queuePointerHover(point: pointer)
        }
    }

    private func handleStickyTap(_ modifier: String) {
        stickyModifiers.tap(modifier, at: ProcessInfo.processInfo.systemUptime)
    }

    private func handleStickyLock(_ modifier: String) {
        stickyModifiers.toggleLock(modifier)
    }

    private func triggerVoiceInput() {
        if model.voiceInputSupported && controllable {
            model.toggleRemoteVoiceInput()
        } else {
            openDraft(true)
        }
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
        if !isDesktopMode && model.controlState?.focus == nil {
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
        if !isDesktopMode && model.controlState?.focus == nil { model.sendInput(kind: "focus") }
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
        model.queuePointerHover(point: next)
        if canPan { viewport.reveal(CGRect(origin: next, size: CGSize(width: 1, height: 1))) }
    }

    private func click() {
        guard model.canControl, viewport.geometry.isValid else { return }
        cursor = pointer
        model.sendInput(kind: "click", x: pointer.x, y: pointer.y)
    }

    private func secondaryClick() {
        guard model.canControl, viewport.geometry.isValid else { return }
        cursor = pointer
        model.sendInput(kind: "secondary", x: pointer.x, y: pointer.y)
    }

    private func scroll(_ delta: CGPoint) {
        let g = viewport.geometry
        guard model.canControl, g.isValid else { return }
        model.queueInputScroll(point: pointer, delta: CGSize(width: delta.x / g.scale, height: delta.y / g.scale))
    }

    private func pan(_ delta: CGPoint) -> CGPoint {
        guard canPan else { return .zero }
        let previous = viewport.geometry
        let pointerOnScreen = cursor.map { previous.displayPoint(for: $0) }
        viewport.handle(.pan(CGSize(width: delta.x, height: delta.y)))

        // The picture moves underneath the client-side pointer. The next click
        // still lands where the arrow is visible, even after crossing the desktop.
        let current = viewport.geometry
        let applied = CGPoint(
            x: current.contentRect.minX - previous.contentRect.minX,
            y: current.contentRect.minY - previous.contentRect.minY
        )
        if model.canControl, applied != .zero, let pointerOnScreen {
            let center = CGPoint(x: current.viewport.width / 2, y: current.viewport.height / 2)
            cursor = current.sourcePoint(at: pointerOnScreen) ?? current.sourcePoint(at: center)
            if let pt = cursor {
                model.queuePointerHover(point: pt)
            }
        }
        return applied
    }

    private func panOuterEdge(_ delta: CGPoint) -> CGPoint {
        guard canPan else { return .zero }
        let previous = viewport.geometry
        viewport.handle(.pan(CGSize(width: delta.x, height: delta.y)))
        let current = viewport.geometry
        return CGPoint(
            x: current.contentRect.minX - previous.contentRect.minX,
            y: current.contentRect.minY - previous.contentRect.minY
        )
    }

    private func zoom(_ factor: CGFloat) {
        let g = viewport.geometry
        guard g.isValid else { return }
        let anchor: CGPoint
        if let cursor {
            let pt = g.displayPoint(for: cursor)
            if CGRect(origin: .zero, size: g.viewport).contains(pt) {
                anchor = pt
            } else {
                anchor = CGPoint(x: g.viewport.width / 2, y: g.viewport.height / 2)
            }
        } else {
            anchor = CGPoint(x: g.viewport.width / 2, y: g.viewport.height / 2)
        }
        viewport.handle(.zoom(factor, anchor))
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

private struct MiniPadVoiceActivePill: View {
    let level: Double
    var onStop: () -> Void = {}
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let barCount = 9
    private static let envelope: [Double] = [0.34, 0.52, 0.72, 0.90, 1.0, 0.90, 0.72, 0.52, 0.34]
    private static let barGradient = LinearGradient(
        colors: [
            Color(red: 0.36, green: 0.84, blue: 1.0),
            Color(red: 0.44, green: 0.56, blue: 1.0),
            Color(red: 0.98, green: 0.42, blue: 0.58)
        ],
        startPoint: .leading,
        endPoint: .trailing
    )

    var body: some View {
        let clamped = min(1, max(0, level))
        Button(action: onStop) {
            TimelineView(.animation(paused: reduceMotion)) { timeline in
                let t = reduceMotion ? 0.0 : timeline.date.timeIntervalSinceReferenceDate
                let rippleA = reduceMotion ? 0.0 : (t * 0.65).truncatingRemainder(dividingBy: 1.0)
                let rippleB = reduceMotion ? 0.0 : (t * 0.65 + 0.5).truncatingRemainder(dividingBy: 1.0)
                let energy = 0.25 + 0.75 * pow(clamped, 0.68)

                ZStack {
                    if !reduceMotion {
                        rippleHalo(progress: rippleA, energy: energy)
                        rippleHalo(progress: rippleB, energy: energy)
                    }

                    HStack(spacing: 4) {
                        ForEach(0..<Self.barCount, id: \.self) { index in
                            let phase = Double(index) * 0.68 - t * 5.2
                            let wave = reduceMotion
                                ? 0.55
                                : 0.5 + 0.34 * sin(phase) + 0.16 * cos(phase * 1.7 + Double(index))
                            let amplitude = Self.envelope[index] * (0.30 + 0.70 * energy) * max(0.22, wave)
                            let barHeight = 5.0 + 19.0 * min(1, amplitude)
                            Capsule()
                                .fill(Self.barGradient)
                                .frame(width: 3, height: barHeight)
                        }
                    }
                    .frame(height: 24)
                    .padding(.horizontal, 16)
                    .frame(height: 38)
                    .miniPadClearGlass(Capsule(), interactive: true)
                    .shadow(color: Color(red: 0.36, green: 0.68, blue: 1.0).opacity(0.22 + 0.18 * energy), radius: 10, y: 2)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("正在语音输入，轻点结束")
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("miniPadVoiceActivePill")
    }

    private func rippleHalo(progress: Double, energy: Double) -> some View {
        Capsule()
            .stroke(Self.barGradient.opacity((1.0 - progress) * (0.28 + 0.22 * energy)), lineWidth: 1.4)
            .frame(width: 96, height: 38)
            .scaleEffect(x: 1.0 + progress * 0.30, y: 1.0 + progress * 0.42)
            .allowsHitTesting(false)
    }
}

private struct MiniPadVoiceErrorPill: View {
    let message: String
    let maxWidth: CGFloat

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color(red: 1.0, green: 0.72, blue: 0.28))
            Text(verbatim: message)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.white)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .frame(minHeight: 34)
        .miniPadGlass(Capsule())
        .overlay {
            Capsule()
                .fill(
                    LinearGradient(
                        colors: [
                            Color(red: 0.90, green: 0.22, blue: 0.20).opacity(0.20),
                            Color(red: 0.75, green: 0.14, blue: 0.14).opacity(0.16)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .allowsHitTesting(false)
            Capsule()
                .strokeBorder(Color(red: 1.0, green: 0.56, blue: 0.28).opacity(0.45), lineWidth: 0.75)
                .allowsHitTesting(false)
        }
        .frame(maxWidth: maxWidth)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("miniPadVoiceErrorPill")
    }
}
#endif
