import SwiftUI

@main
struct WatchApp: App {
    var body: some Scene {
        WindowGroup { WatchWindow() }
            .persistentSystemOverlays(.hidden)
    }
}

private struct WatchWindow: View {
    @StateObject private var link = WatchLink()
    @Environment(\.scenePhase) private var phase
    @State private var zoom = 1.0
    @State private var center = CGPoint(x: 0.5, y: 0.5)
    @State private var dragStart: CGPoint?
    @FocusState private var crownFocused: Bool

    var body: some View {
        GeometryReader { proxy in
            let viewport = WatchViewport(canvas: proxy.size, aspect: link.aspect, zoom: zoom, center: center)
            Color.black.overlay(alignment: .topLeading) {
                if let image = link.overview {
                    tile(image, rect: WatchWire.full, in: viewport)
                    if let detail = link.detail { tile(detail, rect: link.detailRect, in: viewport) }
                } else {
                    Text(link.message.isEmpty ? "正在获取窗口…" : link.message)
                        .font(.caption).multilineTextAlignment(.center)
                        .padding(.horizontal).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .clipped().contentShape(Rectangle())
            .focusable().focused($crownFocused).focusEffectDisabled()
            .digitalCrownRotation($zoom, from: viewport.fitZoom, through: 5, by: 0.05,
                                  sensitivity: .medium, isContinuous: false, isHapticFeedbackEnabled: false)
            .digitalCrownAccessory(.hidden)
            .gesture(DragGesture(minimumDistance: 3).onChanged { event in
                let start = dragStart ?? viewport.center
                dragStart = start
                let next = CGPoint(x: start.x - event.translation.width / max(1, viewport.size.width),
                                   y: start.y - event.translation.height / max(1, viewport.size.height))
                center = WatchViewport(canvas: proxy.size, aspect: link.aspect, zoom: zoom, center: next).center
            }.onEnded { _ in dragStart = nil })
            .task(id: RefreshKey(crop: viewport.crop, active: phase == .active && link.reachable)) {
                guard phase == .active, link.reachable, !viewport.crop.isEmpty else { return }
                do {
                    try await Task.sleep(for: .milliseconds(180))
                    while !Task.isCancelled {
                        await link.refresh(crop: viewport.crop)
                        try await Task.sleep(for: .seconds(2))
                    }
                } catch {}
            }
        }
        .ignoresSafeArea()
        .onChange(of: phase, initial: true) { _, value in
            if value == .active { crownFocused = true }
        }
        .onChange(of: link.target) { _, _ in
            zoom = 1
            center = CGPoint(x: 0.5, y: 0.5)
            dragStart = nil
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
