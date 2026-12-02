import Foundation
import CoreGraphics

@main
enum SignalTransportTests {
    static func require(_ condition: @autoclosure () -> Bool, _ label: String) {
        guard condition() else { print("FAIL: \(label)"); exit(1) }
    }

    static func wait(seconds: TimeInterval = 8, until condition: () -> Bool) -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + seconds
        while !condition() && ProcessInfo.processInfo.systemUptime < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        return condition()
    }

    static func runPair(wrongKey: Bool, shortCode: Bool = false) throws {
        let server = SignalTransport(), client = SignalTransport()
        defer { server.stop(); client.stop() }
        let key = try shortCode ? "482691" : SignalTransport.newPairingKey()
        let port = UInt16.random(in: 49000...59000)
        var listening = false, ready = false, failed = false
        var received: [SignalMessage] = []
        server.onStatus = { if $0.hasPrefix("等待连接") { listening = true } }
        server.onFailure = { _ in failed = true }
        client.onFailure = { _ in failed = true }
        client.onReady = { ready = true }
        server.onMessage = { received.append($0) }
        try server.listen(key: key, port: port)
        require(wait { listening || failed } && listening && !failed, "listener starts")
        try client.connect(host: "127.0.0.1", key: wrongKey ? SignalTransport.newPairingKey() : key, port: port)
        if wrongKey {
            require(wait { ready || failed } && failed && !ready, "wrong key never authenticates")
            require(received.isEmpty, "wrong key delivers no messages")
            print("PASS: wrong pairing key rejected")
            return
        }
        require(wait { ready || failed } && ready && !failed, "matching key authenticates")
        // Larger than a receive chunk, with UTF-8 and newlines; followed immediately by another frame.
        let payload = String(repeating: "窗口测试\n", count: 6000)
        client.send(SignalMessage(type: "offer", session: "test", sdp: payload))
        client.send(SignalMessage(type: "candidate", session: "test", candidate: "second-frame"))
        require(wait { received.count == 2 || failed } && !failed && received.count == 2, "framing survives chunk boundaries")
        require(received[0].sdp == payload && received[1].candidate == "second-frame", "payloads remain intact and ordered")
        client.send(SignalMessage(type: "offer", session: "test", sdp: String(repeating: "x", count: SignalTransport.maximumMessage + 1)))
        require(wait { failed }, "oversized message rejected")
        require(received.count == 2, "oversized message not delivered")
        print("PASS: TLS pairing, fragmented framing, message size bound")
    }

    static func testMiniPadPreview() throws {
        let wide = MiniPadPreview.gridSize(for: CGSize(width: 1920, height: 1080))
        let tall = MiniPadPreview.gridSize(for: CGSize(width: 576, height: 1024))
        require(wide?.columns == 32 && wide?.rows == 18 && tall?.columns == 18 && tall?.rows == 32,
                "tiny grid follows source orientation")
        require(MiniPadPreview.gridSize(for: .zero) == nil, "no grid for empty source")

        // CGImage stores its first scanline at the top. Verify no flip or channel swap in the wire bytes.
        let rgba = Data([255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 255, 255, 255, 255])
        let provider = CGDataProvider(data: rgba as CFData)!
        let image = CGImage(width: 2, height: 2, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 8,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        let sample = MiniPadPreview.pack(image, columns: 2, rows: 2, aspectRatio: 1)
        require(sample?.rgb == Data([255, 0, 0, 0, 255, 0, 0, 0, 255, 255, 255, 255]), "top-down RGB888")
        let packet = WindowMessage(action: "miniPadPreview", requestID: "pick", windowID: "source", mediaSession: "media",
                                   miniPadPreview: sample)
        var received = try JSONDecoder().decode(WindowMessage.self, from: JSONEncoder().encode(packet))
        require(received.preview(for: "pick", window: "source", media: "media") == sample, "preview round trip")
        require(received.preview(for: nil, window: "source", media: "media") == nil &&
                received.preview(for: "pick", window: "next", media: "media") == nil &&
                received.preview(for: "pick", window: "source", media: "old") == nil,
                "ignore unsolicited or stale source and media generations")
        received.miniPadPreview = MiniPadPreview(columns: Int.max, rows: Int.max, sourceAspectRatio: 1, rgb: Data())
        require(received.preview(for: "pick", window: "source", media: "media") == nil, "reject oversized grid before multiplication")
        received.miniPadPreview = MiniPadPreview(columns: 2, rows: 2, sourceAspectRatio: 1, rgb: Data(count: 4))
        require(received.preview(for: "pick", window: "source", media: "media") == nil, "reject truncated preview")
        let old = try JSONDecoder().decode(WindowMessage.self, from: Data(#"{"version":1,"action":"select","requestID":"old"}"#.utf8))
        require(old.wantsMiniPadPreview == nil && old.miniPadPreview == nil, "legacy selects do not request screenshots")
        print("PASS: opt-in scoped preview, pixel orientation and wire bounds")
    }

    static func testMiniPadControl() throws {
        let offer = SignalMessage(type: "offer", session: "media", miniPadControl: true)
        let decodedOffer = try JSONDecoder().decode(SignalMessage.self, from: JSONEncoder().encode(offer))
        let legacy = try JSONDecoder().decode(SignalMessage.self, from: Data(#"{"type":"offer","session":"old"}"#.utf8))
        require(decodedOffer.miniPadControl == true && legacy.miniPadControl == nil, "new control requires opt-in")
        let viewport = WindowViewport(width: 669, height: 584, displayScale: 2)
        let mode = WindowMessage(action: "miniPadMode", requestID: "enter", windowID: "desktop", mediaSession: "media",
                                 viewport: viewport, controlLease: "lease", miniPadActive: true)
        let decoded = try JSONDecoder().decode(WindowMessage.self, from: JSONEncoder().encode(mode))
        require(decoded.miniPadActive == true && decoded.controlLease == "lease" && decoded.viewport == viewport,
                "desktop mode is scoped to a lease and carries the pixel viewport")
        let canvas = viewport.desktopCanvas(native: CGSize(width: 2560, height: 1440))
        require(canvas == CGSize(width: 1338, height: 752), "physical desktop fits remaining client pixels without cropping")
        require(viewport.desktopCanvas(native: CGSize(width: 640, height: 480)) == CGSize(width: 640, height: 480),
                "desktop does not upscale native pixels")
        for kind in ["dragBegin", "dragMove", "dragEnd"] {
            var input = WindowInput(lease: "lease", sequence: 2, kind: kind, x: 499, y: 10)
            require(input.valid(width: 500, height: 300), "drag positions use source points")
            input.x = 500
            require(!input.valid(width: 500, height: 300), "out of bounds drag is rejected")
        }
        require(WindowInput(lease: "lease", sequence: 3, kind: "dragCancel").valid(width: 500, height: 300),
                "cancellation requires no last location")
        var shortcut = WindowInput(lease: "lease", sequence: 3, kind: "systemShortcut")
        for name in ["spotlight", "inputSource"] {
            shortcut.key = name
            require(shortcut.valid(width: 500, height: 300), "known Mac shortcuts accepted")
        }
        shortcut.key = "q"
        require(!shortcut.valid(width: 500, height: 300), "system shortcuts are allowlisted")

        var queued: [WindowMessage] = []
        func queue(_ kind: String, media: String = "first") {
            let input = WindowInput(lease: "lease", sequence: 1, kind: kind, x: 20, y: 13)
            WindowMessage(action: "input", requestID: "test", windowID: "desktop", mediaSession: media,
                          input: input).enqueueInput(in: &queued)
        }
        queue("dragBegin")
        for _ in 0..<500 { queue("dragMove") }
        queue("dragEnd")
        queue("dragBegin")
        queue("dragMove")
        queue("dragMove", media: "new")
        queue("dragCancel", media: "new")
        require(queued.compactMap { $0.input?.kind } == ["dragBegin", "dragMove", "dragEnd", "dragBegin", "dragMove", "dragMove", "dragCancel"],
                "move bursts stay bounded without replacing releases or crossing a media generation")

        var events: [(CGEventType, CGPoint)] = []
        let drag = HostPointerDrag { events.append(($0, $1)) }
        let start = CGPoint(x: 10, y: 15), middle = CGPoint(x: 20, y: 15), end = CGPoint(x: 30, y: 22)
        try drag.handle("dragBegin", at: start)
        try drag.handle("dragMove", at: middle)
        try drag.handle("dragEnd", at: end)
        drag.cancel()
        require(events.map { $0.0 } == [.leftMouseDown, .leftMouseDragged, .leftMouseDragged, .leftMouseUp] &&
                events.last?.1 == end, "drag selects through final position and releases once")
        do {
            try drag.handle("dragMove", at: start)
            require(false, "stale drag must not resume")
        } catch {}
        events.removeAll()
        try drag.handle("dragBegin", at: start)
        try drag.handle("dragMove", at: middle)
        drag.cancel()
        require(events.last?.0 == .leftMouseUp && events.last?.1 == middle, "interrupted drag releases at last accepted point")

        for originallyHidden in [false, true] {
            var hidden = originallyHidden, writes: [Bool] = []
            let dock = MiniPadDockVisibility(read: { hidden }, write: { hidden = $0; writes.append($0) })
            try dock.enter()
            try dock.enter()
            require(hidden, "entering desktop mode hides Dock")
            dock.restore()
            dock.restore()
            require(writes == (originallyHidden ? [] : [true, false]), "restore exactly the Dock state owned by this session")
        }
        print("PASS: Mini Pad capability, desktop pixel fitting, drag release and Dock restoration")
    }

    @MainActor static func main() throws {
        if CommandLine.arguments.contains("--capture-mini-pad-preview") {
            try MiniPadPreviewCaptureProbe.run()
            return
        }
        try testMiniPadPreview()
        try testMiniPadControl()
        let oldViewport=try JSONDecoder().decode(WindowViewport.self,from:Data(#"{"width":430,"height":873}"#.utf8))
        require(oldViewport.isValid && oldViewport.displayScale==nil,"legacy viewport remains valid")
        struct LegacyViewport:Decodable {let width:Double;let height:Double}
        let denseViewport=WindowViewport(width:430,height:873,displayScale:3)
        let oldClient=try JSONDecoder().decode(LegacyViewport.self,from:JSONEncoder().encode(denseViewport))
        require(oldClient.width==430 && oldClient.height==873,"pixel density never changes logical layout geometry")
        require(!WindowViewport(width:430,height:873,displayScale:0).isValid && !WindowViewport(width:430,height:873,displayScale:Double.infinity).isValid,"invalid pixel density rejected")
        // Build 5's synthesized Codable ignores the added optional property.
        struct LegacyMessage: Decodable { let type: String; let session: String; let sdp: String? }
        let hdrOffer = SignalMessage(type: "offer", session: "hdr-test", sdp: "sdp", videoFormat: "hevc-main10-pq")
        let legacy = try JSONDecoder().decode(LegacyMessage.self, from: JSONEncoder().encode(hdrOffer))
        require(legacy.type == "offer" && legacy.sdp == "sdp", "legacy receiver ignores optional HDR field")
        let oldAnswer = try JSONDecoder().decode(SignalMessage.self, from: Data(#"{"type":"answer","session":"old","sdp":"h264"}"#.utf8))
        require(oldAnswer.videoFormat == nil, "old answer has no HDR capability")
        print("PASS: optional HDR signaling is backward compatible")
        let windowOffer = SignalMessage(type: "offer", session: "media-generation", sdp: "sdp",
            windowProtocol: WindowMessage.version, windowSession: "stable-window-session")
        let oldViewer = try JSONDecoder().decode(LegacyMessage.self, from: JSONEncoder().encode(windowOffer))
        require(oldViewer.session == "media-generation", "legacy viewer keeps media session with window capability")
        require(oldAnswer.windowProtocol == nil && oldAnswer.window == nil, "old peer has no window capability")
        let target = RemoteWindow(id: "opaque-handle", number: 42, processID: 123,
            application: "Fixture", title: "窗口 A", widthPoints: 1280, heightPoints: 720)
        let selection = SignalMessage(type: "window", session: "stable-window-session",
            window: WindowMessage(action: "selected", requestID: "transaction", selected: target, mediaSession: "next-media"))
        let decoded = try JSONDecoder().decode(SignalMessage.self, from: JSONEncoder().encode(selection))
        require(decoded.window?.selected == target && decoded.window?.mediaSession == "next-media" &&
            decoded.session != decoded.window?.mediaSession, "window identity and media generation round trip independently")
        let layout=SignalMessage(type:"offer",session:"media",windowLayout:true)
        let decodedLayout=try JSONDecoder().decode(SignalMessage.self,from:JSONEncoder().encode(layout))
        require(decodedLayout.windowLayout == true,"layout is an explicit optional capability")
        require(oldAnswer.windowLayout == nil,"legacy peers cannot resize")
        let viewport=WindowViewport(width:430,height:873)
        let resize=WindowMessage(action:"resize",requestID:"resize-1",windowID:target.id,viewport:viewport)
        let decodedResize=try JSONDecoder().decode(WindowMessage.self,from:JSONEncoder().encode(resize))
        require(decodedResize.viewport == viewport,"layout viewport round trip")
        require(viewport.isValid && !WindowViewport(width:0,height:873).isValid &&
            !WindowViewport(width:Double.nan,height:873).isValid && !WindowViewport(width:430,height:2001).isValid,"reject invalid viewport dimensions")
        print("PASS: versioned window signaling and legacy compatibility")
        require(oldAnswer.windowControl == nil && oldAnswer.windowKeyboard == nil,"legacy peer cannot control or type")
        require(!WindowInput(lease:"lease",sequence:1,kind:"text",text:"legacy",focus:"focus").valid(width:500,height:1000),"legacy replacement operation is not interpreted as direct text")
        let click=WindowInput(lease:"lease",sequence:1,kind:"click",x:10,y:20)
        let inputMessage=WindowMessage(action:"input",requestID:"click-1",windowID:target.id,mediaSession:"media",input:click)
        let decodedInput=try JSONDecoder().decode(WindowMessage.self,from:JSONEncoder().encode(inputMessage))
        require(decodedInput.input?.lease == "lease" && decodedInput.input?.sequence == 1,"input identity round trip")
        require(click.valid(width:500,height:1000),"valid source-space click")
        for x in [-1.0,500,Double.nan,Double.infinity] {
            var bad=click;bad.x=x;require(!bad.valid(width:500,height:1000),"invalid coordinate rejected")
        }
        var stale=click;stale.sequence=0;require(!stale.valid(width:500,height:1000),"invalid sequence rejected")
        var scroll=click;scroll.kind="scroll";scroll.dx=0;scroll.dy=1001
        require(!scroll.valid(width:500,height:1000),"scroll bounds enforced")
        var textInput=WindowInput(lease:"lease",sequence:2,kind:"insertText",text:"中文🙂",focus:"focus")
        require(textInput.valid(width:500,height:1000),"Chinese and emoji allowed")
        textInput.focus=nil;require(!textInput.valid(width:500,height:1000),"text requires acknowledged focus")
        textInput.focus="focus";textInput.text=String(repeating:"🙂",count:2001)
        require(!textInput.valid(width:500,height:1000),"UTF16 text bound enforced")
        print("PASS: optional control payload identity and validation")
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("pairing.key").path
        let key = try LabHostKey.loadOrCreate(at: path, reuseExisting: true)
        let reused = try LabHostKey.loadOrCreate(at: path, reuseExisting: true)
        require(key == reused && Data(base64Encoded: key)?.count == 32, "persistent host reuses key")
        func rejects(_ path: String, reuse: Bool = true) -> Bool {
            do { _ = try LabHostKey.loadOrCreate(at: path, reuseExisting: reuse); return false }
            catch { return true }
        }
        require(rejects(path, reuse: false), "ephemeral host refuses existing file")
        let link = directory.appendingPathComponent("link.key").path
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: path)
        require(rejects(link), "persistent host rejects symlink")
        chmod(path, 0o644)
        require(rejects(path), "persistent host rejects shared-readable key")
        chmod(path, 0o600)
        try Data("invalid-key".utf8).write(to: URL(fileURLWithPath: path))
        require(rejects(path), "persistent host rejects invalid key")
        print("PASS: persistent key reuse, exclusive creation, private file checks")
        try runPair(wrongKey: false)
        try runPair(wrongKey: false, shortCode: true)
        try runPair(wrongKey: true)
        print("SIGNAL_TESTS_PASSED")
    }
}
