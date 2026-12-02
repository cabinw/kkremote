import CoreImage
import ImageIO
import WatchConnectivity

/// All session and input state runs on the same main queue as LabModel.
final class WatchRelay: NSObject, WCSessionDelegate {
    private let model: LabModel
    var active = false
    private let encoder = DispatchQueue(label: "KKRemote.watch.snapshot")
    private let context = CIContext(options: [.cacheIntermediates: false])
    private var encoding = false
    private var pendingAction: UUID?
    private let fixtureMode = CommandLine.arguments.contains("--watch-input-fixture")
    private var testCounts: [String: Int] = [:]
    private func countFixtureEvent(_ event: String) {
        guard fixtureMode, let directory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        testCounts[event, default: 0] += 1
        try? JSONEncoder().encode(testCounts).write(to: directory.appendingPathComponent("watch-fixture-counts.json"), options: .atomic)
    }
    private var recentActions: [(UUID, WatchReply)] = []

    init(model: LabModel) {
        self.model = model
        super.init()
        if WCSession.isSupported() {
            WCSession.default.delegate = self
            WCSession.default.activate()
        }
    }

    func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {}
    func sessionDidBecomeInactive(_ session: WCSession) {}
    func sessionDidDeactivate(_ session: WCSession) { session.activate() }

    func session(_ session: WCSession, didReceiveMessageData data: Data, replyHandler: @escaping (Data) -> Void) {
        DispatchQueue.main.async {
            let reply: (WatchReply) -> Void = { replyHandler((try? WatchWire.encode($0)) ?? Data()) }
            guard let request = try? WatchWire.decode(WatchRequest.self, data) else {
                reply(WatchReply(error: "消息格式错误")); return
            }
            self.handle(request, reply)
        }
    }

    private func handle(_ request: WatchRequest, _ reply: @escaping (WatchReply) -> Void) {
        guard active, let target = model.watchTarget, let window = model.selectedRemoteWindow,
              window.displayID == nil else {
            reply(WatchReply(error: "请在 iPhone 前台连接 Mac 并选择应用窗口")); return
        }
        if request.action == .snapshot {
            guard !encoding, let buffer = model.watchPixelBuffer else {
                reply(WatchReply(error: "正在等待窗口画面")); return
            }
            let aspect = window.widthPoints / max(1, window.heightPoints)
            let crop = request.target == target ? request.crop ?? WatchWire.full : WatchWire.full
            guard WatchWire.full.contains(crop), crop.width > 0, crop.height > 0 else {
                reply(WatchReply(error: "缩放区域无效")); return
            }
            encoding = true
            encoder.async {
                let jpeg = self.snapshot(buffer, aspect: aspect, region: crop)
                DispatchQueue.main.async {
                    self.encoding = false
                    guard self.active, self.model.watchTarget == target, let jpeg else {
                        reply(WatchReply(error: "窗口已改变或画面不可用")); return
                    }
                    self.countFixtureEvent(crop == WatchWire.full ? "overview" : "detail")
                    reply(WatchReply(target: target, focus: self.model.controlState?.focus,
                                     title: String(window.label.prefix(96)), aspect: aspect, jpeg: jpeg, crop: crop))
                }
            }
            return
        }

        guard request.target == target else { reply(WatchReply(error: "目标窗口已改变，请刷新")); return }
        guard model.canControl else {
            reply(WatchReply(error: model.windowError ?? "所选窗口暂不可控，请在 iPhone 查看主机状态")); return
        }
        if let saved = recentActions.first(where: { $0.0 == request.id }) { reply(saved.1); return }
        guard pendingAction == nil, model.inputQueueCount == 0 else {
            reply(WatchReply(error: "正在处理另一个操作")); return
        }
        pendingAction = request.id
        let finish: (String?) -> Void = { error in
            self.pendingAction = nil
            if error == nil {
                self.countFixtureEvent(request.action == .click ? "clickAcknowledged" : "returnAcknowledged")
            }
            let result = WatchReply(error: error, target: target, focus: self.model.controlState?.focus)
            self.recentActions.append((request.id, result))
            if self.recentActions.count > 32 { self.recentActions.removeFirst() }
            reply(result)
        }
        switch request.action {
        case .click:
            guard let point = request.point, (0..<1).contains(point.x), (0..<1).contains(point.y) else {
                finish("请点在输入框内"); return
            }
            model.watchInput(kind: "click", x: point.x * window.widthPoints, y: point.y * window.heightPoints,
                             completion: finish)
        case .submit:
            guard let focus = request.focus, model.controlState?.focus == focus,
                  let text = request.text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  text.utf16.count <= 4000, text.rangeOfCharacter(from: .controlCharacters) == nil else {
                finish("请重新定位输入框并确认单行听写内容"); return
            }
            model.watchInput(kind: "insertText", text: text) { error in
                if let error { finish(error); return }
                guard self.active, self.model.watchTarget == target, self.model.controlState?.focus == focus else {
                    finish("文字已输入，焦点已改变，请检查 Mac"); return
                }
                self.model.watchInput(kind: "key", key: "return") { error in
                    finish(error.map { "文字已输入，回车未确认：" + $0 })
                }
            }
        case .snapshot: break
        }
    }

    private func snapshot(_ buffer: CVPixelBuffer, aspect: CGFloat, region: CGRect) -> Data? {
        let image = CIImage(cvPixelBuffer: buffer)
        let extent = image.extent
        let width = min(extent.width, extent.height * aspect)
        let height = width / aspect
        // Window streams can have padding on the bottom/right. Watch coordinates start at the top left.
        let rect = CGRect(x: extent.minX + width * region.minX, y: extent.maxY - height * region.maxY,
                          width: width * region.width, height: height * region.height)
        let cropped = image.cropped(to: rect).transformed(by: .init(translationX: -rect.minX, y: -rect.minY))
        let quality = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
        guard let rgb = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        for side in [800, 600, 440, 320, 220] {
            let scale = min(1, CGFloat(side) / max(rect.width, rect.height))
            let still = cropped.transformed(by: .init(scaleX: scale, y: scale))
            if let data = context.jpegRepresentation(of: still, colorSpace: rgb, options: [quality: 0.72]),
               data.count <= 48 * 1024 { return data }
        }
        return nil
    }
}
