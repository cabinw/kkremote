#if os(iOS) && canImport(WebRTC)
import SwiftUI

/// The controls occupy the same rectangle in both modes, so the video and pointer stay put.
struct MiniPadWorkspace<Video: View>: View {
    @ObservedObject var model: LabModel
    @ObservedObject var viewport: MobileInteractionSession
    let hostName: String
    var deferToWindowRestore = false
    let connect: () -> Void
    let settings: () -> Void
    var onDesktopRevealed: () -> Void = {}
    @ViewBuilder let video: () -> Video

    private enum Entrance { case inactive, waitingForCatalog, openingDesktop }
    @State private var entrance = Entrance.inactive
    @State private var entranceID = UUID()
    @State private var firstFrameJPEG: Data?
    @State private var notice: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var trackpad = false
    @State private var dockAtEnd = false
    @State private var cursor: CGPoint?
    @State private var refreshedDesktopCatalog = false
    @State private var draft: Draft?
    @State private var measuredKeyboard: [Bool: CGFloat] = [:]
    @Environment(\.displayScale) private var displayScale
    @Environment(\.scenePhase) private var scenePhase

    private struct Draft: Identifiable {
        let id = UUID()
        let dictation: Bool
        let lease: String
        let source: String
    }

    private var desktop: RemoteWindow? { model.remoteWindows.first { $0.displayID != nil } }
    private var showingSession: Bool { model.running || entrance != .inactive }
    private var showingEntrance: Bool { entrance != .inactive || (model.running && model.selectedRemoteWindow == nil) }

    private struct DesktopSelectionState: Equatable {
        let running, supported, loading, switching, restoring: Bool
        let desktop, source, error: String?
    }
    private var selectionState: DesktopSelectionState {
        DesktopSelectionState(running: model.running, supported: model.windowSupported, loading: model.catalogLoading,
                              switching: model.windowBusy, restoring: deferToWindowRestore,
                              desktop: desktop?.id, source: model.selectedRemoteWindow?.id, error: model.windowError)
    }

    private var controllable: Bool { model.canControl && (model.selectedRemoteWindow?.displayID == nil || model.miniPadControlSupported) }
    private var canPan: Bool {
        viewport.zoom > 1 && model.running && !model.windowBusy && model.track != nil
            && model.sample.framesDecoded > 0 && viewport.geometry.isValid
    }
    private var sourceID: String { model.selectedRemoteWindow?.id ?? "" }
    private var lease: String { model.controlLease ?? "" }

    var body: some View {
        GeometryReader { proxy in
            let portrait = proxy.size.height >= proxy.size.width
            // The reference inner screen is 669 × 951 pt. The docked keyboard occupies
            // its bottom 367 pt, including the input accessory and home-indicator area.
            let reference: CGFloat = portrait ? (UIDevice.current.userInterfaceIdiom == .pad ? 350 : 367) : 242
            let controls = min(measuredKeyboard[portrait] ?? reference, proxy.size.height * (portrait ? 0.50 : 0.58))
            let topBarHeight = controls * (52 / 367)
            let bottomBarHeight = controls * (73 / 367)
            ZStack {
                MiniPadPalette.surface
                VStack(spacing: 0) {
                    picture.frame(maxWidth: .infinity, maxHeight: .infinity).clipped()
                        .background {
                            GeometryReader { area in
                                Color.clear.onChange(of: area.size, initial: true) { _, size in
                                    model.updateWindowViewport(size, displayScale: Double(displayScale))
                                }
                            }
                        }
                    ZStack {
                        if showingSession {
                            VStack(spacing: 0) {
                                dockBar(width: proxy.size.width, rowHeight: min(44, topBarHeight))
                                    .frame(height: topBarHeight)
                                Group {
                                    if trackpad {
                                        MiniPadTrackpad(onMove: move, onClick: click, onScroll: scroll,
                                                        onZoom: zoom, onDrag: drag, onScrollEnd: model.flushInputScroll,
                                                        canPan: canPan, onPan: pan)
                                            .padding(.horizontal, min(18, proxy.size.width * 0.027))
                                            .id(lease + sourceID)
                                    } else {
                                        MiniPadKeyboard(onKey: key, onText: text,
                                                        onSystemInput: { openDraft(false) }, onDictate: { openDraft(true) })
                                    }
                                }.frame(height: controls - topBarHeight - bottomBarHeight)
                                    .disabled(showingEntrance)
                                MiniPadShortcutRow(onKey: key)
                                    .frame(height: topBarHeight)
                                    .frame(height: bottomBarHeight, alignment: .top)
                                    .disabled(showingEntrance)
                            }
                            .frame(height: controls)
                            .foregroundStyle(MiniPadPalette.primaryText)
                            .background(MiniPadPalette.surface)
                            .transition(reduceMotion ? .opacity : .move(edge: .bottom))
                        }
                    }
                    .frame(height: controls)
                    .animation(reduceMotion ? .easeOut(duration: 0.15) : .easeOut(duration: 0.52), value: showingSession)
                }
                .accessibilityHidden(!showingSession)
                .allowsHitTesting(showingSession)

                if !showingSession {
                    MiniPadStartView(hostName: hostName,
                                     notice: notice ?? (model.error == nil ? nil : "Couldn’t connect. Check the Mac and try again."),
                                     connect: openDesktop, settings: settings)
                        .transition(.opacity.animation(.easeOut(duration: reduceMotion ? 0.1 : 0.22)))
                }
            }
            .clipped()
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { note in
                // Only learn a docked system keyboard from this scene. A floating iPad
                // keyboard or a hardware-keyboard accessory must not shrink both modes.
                guard draft != nil,
                      let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect,
                      frame.width >= proxy.size.width - 2, frame.height >= 200,
                      abs(frame.maxY - proxy.frame(in: .global).maxY) < 3,
                      frame.height < proxy.size.height * 0.6 else { return }
                measuredKeyboard[portrait] = frame.height
            }
        }
        .ignoresSafeArea(.container, edges: .all)
        .ignoresSafeArea(.keyboard)
        .statusBarHidden()
        .preferredColorScheme(.light)
        .background(MiniPadPalette.surface)
        .sheet(item: $draft) { item in
            MiniPadDraftSheet(dictation: item.dictation) { value in
                guard controllable, lease == item.lease, sourceID == item.source else { return }
                text(value)
            }
        }
        .onAppear {
            if entrance == .inactive, model.running, model.selectedRemoteWindow?.displayID != nil, !liveDesktopReady {
                // The workspace can be recreated after selection but before the first video frame.
                beginEntrance()
                entrance = .openingDesktop
            }
        }
        .onChange(of: selectionState, initial: true) { _, _ in resolveDesktopRequest() }
        .onChange(of: model.running) { _, running in
            if !running {
                entranceID = UUID()
                entrance = .inactive
                trackpad = false
                cursor = nil
                draft = nil
            }
        }
        .onChange(of: entrance) { _, next in
            if next == .inactive { firstFrameJPEG = nil }
        }
        .task(id: liveDesktopReady ? Entrance.inactive : entrance) {
            guard entrance != .inactive, !liveDesktopReady else { return }
            let expected = entrance
            do { try await Task.sleep(for: .seconds(28)) } catch { return }
            guard model.running, entrance == expected, !liveDesktopReady else { return }
            notice = expected == .waitingForCatalog ? "The Mac didn’t provide a desktop. Tap to retry." : "The desktop didn’t arrive. Tap to reconnect."
            entrance = .inactive
            model.stop()
        }
        .onChange(of: sourceID) { _, _ in
            cursor = nil
            draft = nil
        }
        .onChange(of: model.track.map(ObjectIdentifier.init)) { old, new in
            if entrance == .openingDesktop, old != nil, old != new {
                entranceID = UUID()
                firstFrameJPEG = nil
            }
        }
        .onChange(of: lease) { _, _ in cursor = nil; draft = nil }
        .onChange(of: model.canControl) { _, enabled in if !enabled { draft = nil } }
        .onChange(of: scenePhase) { _, phase in if phase == .background { draft = nil } }
    }

    private func beginEntrance() {
        notice = nil
        if model.selectedRemoteWindow != nil { entranceID = UUID() }
        firstFrameJPEG = nil
        refreshedDesktopCatalog = false
        entrance = .waitingForCatalog
    }

    private func openDesktop() {
        guard !model.running else { return }
        beginEntrance()
        connect()
        if model.running { resolveDesktopRequest() }
        else { entrance = .inactive }
    }

    private func resolveDesktopRequest() {
        guard model.running else { return }
        if entrance == .inactive {
            // A settings connection or a workspace mounted mid-handshake has no local tap state.
            guard model.selectedRemoteWindow == nil else { return }
            beginEntrance()
        }
        guard !deferToWindowRestore, !model.windowBusy else { return }
        if entrance == .openingDesktop {
            if model.selectedRemoteWindow?.displayID == nil, model.windowError != nil {
                entrance = .inactive
                if model.selectedRemoteWindow == nil {
                    notice = "Couldn’t open the Mac desktop. Tap to retry."
                    model.stop()
                }
            }
            return
        }
        if let selected = model.selectedRemoteWindow {
            // A restored or in-flight source selection has already succeeded.
            entrance = selected.displayID == nil ? .inactive : .openingDesktop
            return
        }
        guard model.windowSupported, !model.catalogLoading else { return }
        if let desktop {
            selectDesktop(desktop)
        } else if !refreshedDesktopCatalog {
            // A catalog requested before the layout changed can contain only application windows.
            refreshedDesktopCatalog = true
            model.refreshRemoteWindows()
        }
        // The Host can still announce its desktop after an otherwise valid empty list.
        // Later catalog changes and the overall timeout both keep this request bounded.
    }

    private func selectDesktop(_ desktop: RemoteWindow) {
        entrance = .openingDesktop
        model.selectRemoteWindow(desktop, wantsMiniPadPreview: true)
    }

    private var liveDesktopReady: Bool {
        model.running && !model.windowBusy && model.selectedRemoteWindow?.displayID != nil
            && model.track != nil && model.sample.framesDecoded > 0
            && model.sample.receiverDetails?.presentations.contains { $0.active && $0.enqueued > 0 } == true
    }

    private var entranceFrameRequest: MiniPadFrameRequest? {
        guard entrance == .openingDesktop, firstFrameJPEG == nil, !model.windowBusy,
              let window = model.selectedRemoteWindow, window.displayID != nil,
              window.widthPoints > 0, window.heightPoints > 0, let track = model.track else { return nil }
        let id = entranceID
        return MiniPadFrameRequest(id: id, track: track, sourceAspect: window.widthPoints / window.heightPoints) { [weak track] jpeg in
            guard entranceID == id, entrance == .openingDesktop, let track, model.track === track,
                  model.selectedRemoteWindow?.id == window.id, !model.windowBusy else { return }
            firstFrameJPEG = jpeg
        }
    }

    private var picture: some View {
        ZStack {
            MiniPadPalette.surface
            if model.running {
                if model.selectedRemoteWindow != nil && (model.track != nil || model.windowBusy) {
                    video()
                        .environment(\.miniPadFrameRequest, entranceFrameRequest)
                        .overlay(alignment: .topLeading) {
                            if trackpad, let cursor, viewport.geometry.isValid {
                                let p = viewport.geometry.displayPoint(for: cursor)
                                Image(systemName: "cursorarrow")
                                    .font(.system(size: 19, weight: .bold)).foregroundStyle(.white)
                                    .shadow(color: .black, radius: 1.5)
                                    .position(x: p.x + 6, y: p.y + 8).allowsHitTesting(false)
                            }
                        }
                        .allowsHitTesting(entrance == .inactive)
                        .accessibilityHidden(entrance != .inactive)
                }
            }
            if showingEntrance || !showingSession {
                MiniPadConnectionGrid(active: showingEntrance, preview: model.miniPadPreview, firstFrameJPEG: firstFrameJPEG,
                                      liveReady: liveDesktopReady) {
                    if liveDesktopReady {
                        entrance = .inactive
                        onDesktopRevealed()
                    }
                }
                .id(entranceID)
                .accessibilityHidden(!showingEntrance)
            }
        }
    }

    private func dockBar(width: CGFloat, rowHeight: CGFloat) -> some View {
        let catalog = DuoDockCatalog(model.remoteWindows, order: model.remoteDockOrder)
        let sideInset = min(18, width * 0.025)
        let buttonWidth: CGFloat = 44
        let overlap: CGFloat = 12
        let visibleWidth = max(0, width - 2 * (sideInset + buttonWidth))
        // A full row ends halfway through an icon, even when the screen fits an exact multiple of 44 pt.
        let peek: CGFloat = 0.55
        let fullSlots = max(1, floor(visibleWidth / buttonWidth - peek))
        let appWidth = max(buttonWidth, visibleWidth / (fullSlots + peek))
        let itemCount = catalog.apps.count + (desktop == nil ? 0 : 1)
        let overflows = CGFloat(itemCount) * appWidth > visibleWidth
        return ZStack(alignment: .trailing) {
            ScrollView(.horizontal) {
                HStack(spacing: 0) {
                    if let desktop {
                        Button {
                            guard sourceID != desktop.id else { return }
                            beginEntrance()
                            selectDesktop(desktop)
                        } label: {
                            Image(systemName: "desktopcomputer").font(.system(size: 25))
                                .frame(width: appWidth, height: rowHeight).contentShape(Rectangle())
                        }.accessibilityLabel("Mac desktop").accessibilityIdentifier("miniPadDesktop")
                    }
                    ForEach(catalog.apps, id: \.dockKey) { app in
                        let windows = catalog.windows[app.dockKey] ?? []
                        if windows.count > 1 {
                            Menu {
                                ForEach(windows) { window in
                                    Button(window.title.isEmpty ? window.application : window.title) { model.selectRemoteWindow(window) }
                                }
                            } label: { dockIcon(app, width: appWidth, rowHeight: rowHeight) }
                            .accessibilityLabel(app.application)
                        } else {
                            Button { model.selectRemoteWindow(app) } label: { dockIcon(app, width: appWidth, rowHeight: rowHeight) }
                                .accessibilityLabel(app.application)
                        }
                    }
                }
                // Let the last icon scroll completely clear of the fixed controls.
                .padding(.trailing, overflows ? overlap + 4 : 0)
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
            .overlay(alignment: .trailing) {
                if overflows && !dockAtEnd {
                    LinearGradient(stops: [
                        .init(color: MiniPadPalette.surface.opacity(0), location: 0),
                        .init(color: MiniPadPalette.surface.opacity(0.30), location: 0.48),
                        .init(color: MiniPadPalette.surface, location: 1)
                    ], startPoint: .leading, endPoint: .trailing)
                    .frame(width: 24 + overlap)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
            .padding(.trailing, 2 * buttonWidth - overlap)

            HStack(spacing: 0) {
                Button { trackpad.toggle() } label: {
                    Image(systemName: trackpad ? "keyboard" : "rectangle.split.2x1")
                        .font(.system(size: 23, weight: .regular)).frame(width: buttonWidth, height: rowHeight).contentShape(Rectangle())
                }
                .accessibilityLabel(trackpad ? "Show keyboard" : "Show trackpad")
                .accessibilityIdentifier("miniPadInputMode")
                Button(action: settings) {
                    Image(systemName: "gearshape").font(.system(size: 20, weight: .regular))
                        .frame(width: buttonWidth, height: rowHeight).contentShape(Rectangle())
                }.accessibilityLabel("Settings").accessibilityIdentifier("miniPadSettings")
            }
            .foregroundStyle(MiniPadPalette.secondaryText)
            .background(MiniPadPalette.surface)
        }
        .padding(.horizontal, sideInset)
        .buttonStyle(.plain)
        .frame(height: rowHeight)
    }

    private func dockIcon(_ app: RemoteWindow, width: CGFloat, rowHeight: CGFloat) -> some View {
        let iconSize = min(40, rowHeight)
        return DockIcon(data: model.remoteAppIcons[app.dockKey], name: app.application)
            .equatable().frame(width: iconSize, height: iconSize).frame(width: width, height: rowHeight).contentShape(Rectangle())
    }

    private func openDraft(_ dictation: Bool) {
        guard controllable else { return }
        draft = Draft(dictation: dictation, lease: lease, source: sourceID)
    }

    private func key(_ key: String, _ modifiers: [String]) {
        guard model.canControl else { return }
        if key == " ", modifiers == ["cmd"] { model.sendMiniPadShortcut("spotlight"); return }
        if key == " ", modifiers == ["ctrl"] { model.sendMiniPadShortcut("inputSource"); return }
        if model.controlState?.focus == nil { model.sendInput(kind: "focus") }
        model.sendInput(kind: "key", key: key, modifiers: modifiers)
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
        let next = CGPoint(x: min(max(0, pointer.x + delta.x / g.scale), g.source.width - 0.01),
                           y: min(max(0, pointer.y + delta.y / g.scale), g.source.height - 0.01))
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
        let applied = CGPoint(x: current.contentRect.minX - previous.contentRect.minX,
                              y: current.contentRect.minY - previous.contentRect.minY)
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
}
#endif
