import SwiftUI
import WatchConnectivity

@MainActor final class WatchLink: NSObject, ObservableObject, WCSessionDelegate {
    @Published private(set) var reachable = false
    @Published private(set) var overview: UIImage?
    @Published private(set) var detail: UIImage?
    @Published private(set) var detailRect = WatchWire.full
    @Published private(set) var aspect: CGFloat = 1
    @Published private(set) var title = "Mac 窗口"
    @Published private(set) var target: String?
    @Published private(set) var focus: String?
    @Published var message = ""
    @Published private(set) var sending = false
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
        target = nil; focus = nil; overview = nil; detail = nil
        title = "Mac 窗口"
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
        guard reachable, !refreshing, !sending else { return }
        refreshing = true
        defer { refreshing = false }
        do {
            let result = try await request(WatchRequest(action: .snapshot, target: target, crop: crop))
            guard reachable, !sending else { return }
            guard let id = result.target, let jpeg = result.jpeg, let image = UIImage(data: jpeg),
                  let region = result.crop, let aspect = result.aspect, aspect > 0 else {
                clearWindow(); message = result.error ?? "画面不可用"; return
            }
            if target != id { clearWindow(); message = "" }
            target = id; focus = result.focus; title = result.title ?? "Mac 窗口"; self.aspect = aspect
            if region == WatchWire.full { overview = image; detail = nil }
            else { detail = image; detailRect = region }
        } catch {
            clearWindow(); message = "无法获取画面，请检查 iPhone 前台连接"
        }
    }

    func act(_ action: WatchRequest) async -> Bool {
        guard reachable, !sending, target != nil, target == action.target else {
            message = "窗口连接已改变，请刷新"; return false
        }
        sending = true
        defer { sending = false }
        do {
            let result = try await request(action)
            if let error = result.error { message = error; return false }
            guard result.target == target else { message = "窗口已改变，请检查 Mac"; return false }
            focus = result.focus
            message = action.action == .click ? "已点击输入位置" : "Mac 已确认回车"
            return true
        } catch {
            message = "未收到操作回执，请先检查 Mac"
            return false
        }
    }
}
