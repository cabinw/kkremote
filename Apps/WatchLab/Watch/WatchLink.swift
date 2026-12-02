import SwiftUI
import WatchConnectivity

@MainActor final class WatchLink: NSObject, ObservableObject, WCSessionDelegate {
    @Published private(set) var reachable = false
    @Published private(set) var overview: UIImage?
    @Published private(set) var detail: UIImage?
    @Published private(set) var detailRect = WatchWire.full
    @Published private(set) var aspect: CGFloat = 1
    @Published private(set) var target: String?
    @Published var message = ""
    private var refreshing = false

    override init() {
        super.init()
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
        Task { @MainActor in self.updateReachability() }
    }
    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        Task { @MainActor in self.updateReachability() }
    }

    private func updateReachability() {
        let session = WCSession.default
        reachable = session.activationState == .activated && session.isReachable
        if !reachable { clearWindow(); message = "请打开 iPhone 上的 KKRemote Watch Test" }
    }

    private func clearWindow() {
        target = nil; overview = nil; detail = nil
    }

    private func request(_ value: WatchRequest) async throws -> WatchReply {
        let data = try WatchWire.encode(value)
        let result: Data = try await withCheckedThrowingContinuation { continuation in
            WCSession.default.sendMessageData(data, replyHandler: { continuation.resume(returning: $0) },
                                              errorHandler: { continuation.resume(throwing: $0) })
        }
        return try WatchWire.decode(WatchReply.self, result)
    }

    func refresh(crop: CGRect) async {
        guard reachable, !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        do {
            let result = try await request(WatchRequest(action: .snapshot, target: target, crop: crop))
            guard reachable else { return }
            guard let id = result.target, let jpeg = result.jpeg, let image = UIImage(data: jpeg),
                  let region = result.crop, let aspect = result.aspect, aspect > 0 else {
                clearWindow(); message = result.error ?? "画面不可用"; return
            }
            if target != id { clearWindow(); message = "" }
            target = id; self.aspect = aspect
            if region == WatchWire.full { overview = image; detail = nil }
            else { detail = image; detailRect = region }
        } catch {
            clearWindow(); message = "无法获取画面，请检查 iPhone 前台连接"
        }
    }
}
