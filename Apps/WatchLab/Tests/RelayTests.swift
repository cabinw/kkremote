import XCTest
import WatchConnectivity
@testable import KKRemoteWatchPhone

@MainActor final class RelayTests: XCTestCase {
    func testZoomMapsTouchesAndCropToWindow() throws {
        for aspect in [0.6, 1.0, 2.2] {
            let canvas = CGSize(width: 183, height: 120)
            let fill = WatchViewport(canvas: canvas, aspect: aspect, zoom: 1, center: .zero)
            XCTAssertGreaterThanOrEqual(fill.size.width + 0.00001, canvas.width)
            XCTAssertGreaterThanOrEqual(fill.size.height + 0.00001, canvas.height)
            XCTAssertEqual(fill.size.width / fill.size.height, aspect, accuracy: 0.00001)
            for zoom in [fill.fitZoom, 1.0, 2.5, 5.0] {
                let v = WatchViewport(canvas: canvas, aspect: aspect, zoom: zoom,
                                      center: CGPoint(x: 0.95, y: 0.1))
                XCTAssertTrue(WatchWire.full.contains(v.crop))
                XCTAssertEqual(v.point(at: CGPoint(x: 91.5, y: 60)).x, v.center.x, accuracy: 0.00001)
                XCTAssertEqual(v.point(at: CGPoint(x: 91.5, y: 60)).y, v.center.y, accuracy: 0.00001)
                if zoom == fill.fitZoom {
                    XCTAssertEqual(v.crop.width, 1, accuracy: 0.00001)
                    XCTAssertEqual(v.crop.height, 1, accuracy: 0.00001)
                }
            }
        }
    }

    func testMacWindowRoundTrip() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let config = env["WATCH_TEST_CONFIG"] else { throw XCTSkip("需要独立的 Mac 输入测试窗口和 Host") }
        let values = try JSONDecoder().decode([String: String].self, from: Data(config.utf8))
        let model = LabModel()
        model.host = "127.0.0.1"
        model.port = try XCTUnwrap(values["port"])
        model.mediaPort = try XCTUnwrap(values["mediaPort"])
        model.pairingKey = try XCTUnwrap(values["key"])
        model.mediaRoute = .directICE
        model.bridgeTransport = .socket
        model.keepDecodedPreview = true
        let relay = WatchRelay(model: model)
        relay.active = true
        model.connect()
        defer { model.stop() }
        let title = try XCTUnwrap(values["title"])
        try await wait("目录中的测试窗口") { model.remoteWindows.contains { $0.title == title } }
        let window = try XCTUnwrap(model.remoteWindows.first { $0.title == title })
        model.selectRemoteWindow(window)
        do {
            try await wait("测试窗口首帧和控制租约") { model.watchPixelBuffer != nil && model.canControl }
        } catch {
            XCTFail("frames=\(model.decodedFrames) native=\(model.watchPixelBuffer != nil) lease=\(model.controlLease != nil) transport=\(model.status) status=\(model.windowError ?? model.error ?? model.windowStatus)")
            throw error
        }

        func send(_ request: WatchRequest) async throws -> WatchReply {
            let bytes = try WatchWire.encode(request)
            let data: Data = await withCheckedContinuation { continuation in
                relay.session(.default, didReceiveMessageData: bytes) { continuation.resume(returning: $0) }
            }
            return try WatchWire.decode(WatchReply.self, data)
        }
        let overview = try await send(WatchRequest(action: .snapshot))
        XCTAssertNil(overview.error)
        XCTAssertNotNil(overview.jpeg.flatMap { UIImage(data: $0) })
        let id = try XCTUnwrap(overview.target)
        let crop = CGRect(x: 0.2, y: 0.3, width: 0.4, height: 0.5)
        let zoom = try await send(WatchRequest(action: .snapshot, target: id, crop: crop))
        XCTAssertEqual(zoom.crop, crop)
        XCTAssertNotNil(zoom.jpeg.flatMap { UIImage(data: $0) })
        let stale = try await send(WatchRequest(action: .click, target: UUID().uuidString, point: .zero))
        XCTAssertNotNil(stale.error)
        let click = try await send(WatchRequest(action: .click, target: id, point: CGPoint(x: 0.4, y: 0.53)))
        XCTAssertNil(click.error)
        let focus = try XCTUnwrap(click.focus)
        let prompt = "手表输入验证 42"
        let submit = WatchRequest(action: .submit, target: id, focus: focus, text: prompt)
        let sent = try await send(submit)
        XCTAssertNil(sent.error)
        let acknowledgements = model.inputAcknowledged
        let again = try await send(submit)
        XCTAssertNil(again.error)
        XCTAssertEqual(model.inputAcknowledged, acknowledgements)

    }

    private func wait(_ stage: String, until done: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(25)
        while !done() {
            if Date() > deadline { throw NSError(domain: stage, code: 1) }
            try await Task.sleep(for: .milliseconds(150))
        }
    }
}
