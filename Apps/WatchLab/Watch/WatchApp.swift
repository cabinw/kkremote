import SwiftUI

@main
struct WatchApp: App {
    var body: some Scene { WindowGroup { WatchWindow() } }
}

private struct WatchWindow: View {
    @StateObject private var link = WatchLink()
    @Environment(\.scenePhase) private var phase
    @State private var zoom = 1.0
    @State private var center = CGPoint(x: 0.5, y: 0.5)
    @State private var dragStart: CGPoint?
    @State private var locating = false
    @State private var composing = false
    @State private var draft = ""
    @State private var draftTarget: String?
    @State private var draftFocus: String?
    @State private var draftID = UUID()
    @FocusState private var crownFocused: Bool

    var body: some View {
        VStack(spacing: 3) {
            Text(link.title).font(.caption2).lineLimit(1)
            GeometryReader { proxy in
                let view = WatchViewport(canvas: proxy.size, aspect: link.aspect, zoom: zoom, center: center)
                ZStack(alignment: .topLeading) {
                    Color.black
                    if let image = link.overview {
                        tile(image, rect: WatchWire.full, in: view)
                        if let detail = link.detail { tile(detail, rect: link.detailRect, in: view) }
                    } else {
                        Text(link.message.isEmpty ? "正在获取窗口…" : link.message)
                            .font(.caption).frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .frame(width: proxy.size.width, height: proxy.size.height)
                .clipped().contentShape(Rectangle())
                .focusable().focused($crownFocused)
                .digitalCrownRotation($zoom, from: 1, through: 5, by: 0.1,
                                      sensitivity: .medium, isContinuous: false, isHapticFeedbackEnabled: false)
                .gesture(DragGesture(minimumDistance: 3).onChanged { event in
                    let start = dragStart ?? view.center
                    dragStart = start
                    let next = CGPoint(x: start.x - event.translation.width / max(1, view.size.width),
                                       y: start.y - event.translation.height / max(1, view.size.height))
                    center = WatchViewport(canvas: proxy.size, aspect: link.aspect, zoom: zoom, center: next).center
                }.onEnded { _ in dragStart = nil })
                .simultaneousGesture(SpatialTapGesture().onEnded { event in
                    let point = view.point(at: event.location)
                    guard WatchWire.full.contains(point) else { return }
                    if locating {
                        locating = false
                        let request = WatchRequest(action: .click, target: link.target, point: point)
                        Task { _ = await link.act(request) }
                    } else { center = point }
                    crownFocused = true
                })
                .task(id: RefreshKey(crop: view.crop, active: phase == .active && !composing && link.reachable)) {
                    guard phase == .active, !composing, link.reachable else { return }
                    do {
                        try await Task.sleep(for: .milliseconds(180))
                        while !Task.isCancelled {
                            await link.refresh(crop: view.crop)
                            try await Task.sleep(for: .seconds(2))
                        }
                    } catch {}
                }
            }
            if link.overview != nil {
                Text(locating ? "请点 Mac 输入框" : link.message.isEmpty ? "转表冠缩放 · 拖动画面" : link.message)
                    .font(.caption2).lineLimit(2)
            }
            HStack {
                Button(locating ? "取消" : "定位") { locating.toggle(); crownFocused = true }
                Button("回复") {
                    draftTarget = link.target; draftFocus = link.focus
                    composing = true
                }.disabled(link.focus == nil)
            }.font(.caption).disabled(link.overview == nil || link.sending)
        }
        .onAppear { crownFocused = true }
        .onChange(of: link.target) { _, _ in
            zoom = 1; center = CGPoint(x: 0.5, y: 0.5); locating = false
            if !link.sending { draft = ""; draftID = UUID(); composing = false }
        }
        .sheet(isPresented: $composing, onDismiss: { crownFocused = true }) {
            ScrollView {
                Text(link.title).font(.caption2)
                TextField("听写或输入", text: $draft)
                    .onChange(of: draft) { _, _ in draftID = UUID() }
                Button(link.sending ? "发送中…" : "发送并回车") {
                    let request = WatchRequest(action: .submit, id: draftID, target: draftTarget,
                                               focus: draftFocus, text: draft)
                    Task {
                        if await link.act(request) { draft = ""; composing = false }
                    }
                }.disabled(link.sending || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if !link.message.isEmpty { Text(link.message).font(.caption2) }
            }.interactiveDismissDisabled(link.sending)
        }
    }

    private func tile(_ image: UIImage, rect: CGRect, in view: WatchViewport) -> some View {
        Image(uiImage: image).resizable()
            .frame(width: rect.width * view.size.width, height: rect.height * view.size.height)
            .offset(x: view.origin.x + rect.minX * view.size.width,
                    y: view.origin.y + rect.minY * view.size.height)
    }

    private struct RefreshKey: Equatable { let crop: CGRect; let active: Bool }
}
