import AppKit

/// Opt-in WindowServer / paired signaling check. Only this process's disposable window is sampled.
/// Regenerate locally with scripts/test-signaling.sh --capture-mini-pad-preview.
enum MiniPadPreviewCaptureProbe {
    private final class Swatches: NSView {
        override var isFlipped: Bool { true }
        override func draw(_ dirtyRect: NSRect) {
            let half = CGSize(width: bounds.width / 2, height: bounds.height / 2)
            for (index, color) in [NSColor.red, .green, .blue, .white].enumerated() {
                color.setFill()
                NSRect(x: CGFloat(index % 2) * half.width, y: CGFloat(index / 2) * half.height,
                       width: half.width, height: half.height).fill()
            }
        }
    }

    @MainActor static func run() throws {
        guard CGPreflightScreenCaptureAccess() else {
            throw LabError.message("Screen Recording permission is unavailable for this probe")
        }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        let rect = NSRect(x: 10, y: 20, width: 400, height: 250)
        let window = NSWindow(contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.hasShadow = false
        window.contentView = Swatches(frame: NSRect(origin: .zero, size: rect.size))
        window.orderBack(nil)
        window.display()
        defer { window.close() }
        let target = RemoteWindow(id: UUID().uuidString, number: UInt32(window.windowNumber),
                                  processID: ProcessInfo.processInfo.processIdentifier, application: "Fixture", title: "Swatches",
                                  widthPoints: rect.width, heightPoints: rect.height)
        let host = SignalTransport(), viewer = SignalTransport()
        defer { host.stop(); viewer.stop() }
        let key = try SignalTransport.newPairingKey()
        let port = UInt16.random(in: 49000...59000)
        let session = UUID().uuidString, media = UUID().uuidString, request = UUID().uuidString
        var listening = false, received: MiniPadPreview?, failed = false
        host.onStatus = { if $0.hasPrefix("等待连接") { listening = true } }
        host.onFailure = { _ in failed = true }
        viewer.onFailure = { _ in failed = true }
        viewer.onReady = {
            viewer.send(SignalMessage(type: "window", session: session, window: WindowMessage(
                action: "select", requestID: request, windowID: target.id, wantsMiniPadPreview: true)))
        }
        host.onMessage = { message in
            guard message.session == session, let select = message.window, select.action == "select",
                  select.windowID == target.id, select.wantsMiniPadPreview == true else { return }
            Task { @MainActor in
                do {
                    guard let grid = try await MiniPadPreview.capture(target) else { failed = true; return }
                    host.send(SignalMessage(type: "window", session: session, window: WindowMessage(
                        action: "miniPadPreview", requestID: select.requestID, windowID: target.id,
                        mediaSession: media, miniPadPreview: grid)))
                } catch {
                    failed = true
                    print("ScreenCaptureKit error:", (error as NSError).domain, (error as NSError).code)
                }
            }
        }
        viewer.onMessage = { message in
            guard message.session == session else { return }
            received = message.window?.preview(for: request, window: target.id, media: media)
        }
        try host.listen(key: key, port: port)
        guard SignalTransportTests.wait(until: { listening || failed }), listening, !failed else {
            throw LabError.message("Temporary preview listener failed")
        }
        try viewer.connect(host: "127.0.0.1", key: key, port: port)
        guard SignalTransportTests.wait(seconds: 10, until: { received != nil || failed }),
              let grid = received, !failed else { throw LabError.message("No authenticated window preview received") }
        guard grid.columns == 32, grid.rows == 20, abs(grid.sourceAspectRatio - 1.6) < 0.001 else {
            throw LabError.message("Unexpected preview dimensions")
        }
        for (index, expected) in [[255,0,0], [0,255,0], [0,0,255], [255,255,255]].enumerated() {
            let column = (index % 2 * 2 + 1) * grid.columns / 4
            let row = (index / 2 * 2 + 1) * grid.rows / 4
            let offset = (row * grid.columns + column) * 3
            guard (0..<3).allSatisfy({ abs(Int(grid.rgb[offset + $0]) - expected[$0]) <= 10 }) else {
                throw LabError.message("Swatch mismatch at quadrant \(index)")
            }
        }
        print("PASS: live synthetic 400x250 window → 32x20 sRGB, \(grid.rgb.count) bytes via paired TLS; four quadrants verified")
    }
}
