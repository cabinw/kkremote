import Foundation
import CoreGraphics
import Darwin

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

    static func freePort() -> UInt16? {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = INADDR_ANY
        addr.sin_port = 0
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0 else { return nil }
        var local = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let got = withUnsafeMutablePointer(to: &local) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getsockname(fd, $0, &len)
            }
        }
        guard got == 0 else { return nil }
        let port = UInt16(bigEndian: local.sin_port)
        return port > 0 ? port : nil
    }

    static func startListener(key: String, keepListenerAlive: Bool = false) -> (server: SignalTransport, port: UInt16) {
        var lastError = "unknown"
        for _ in 0..<5 {
            let server = SignalTransport()
            server.keepListenerAlive = keepListenerAlive
            let port = freePort() ?? UInt16.random(in: 49000...59000)
            var listening = false
            var failure: String?
            server.onStatus = { if $0.hasPrefix("等待连接") { listening = true } }
            server.onFailure = { failure = $0 }
            do {
                try server.listen(key: key, port: port)
                if wait(until: { listening || failure != nil }), listening, failure == nil {
                    return (server, port)
                }
                lastError = failure ?? "listener timed out on port \(port)"
            } catch {
                lastError = error.localizedDescription
            }
            server.stop()
        }
        require(false, "listener failed after retries: \(lastError)")
        fatalError("unreachable")
    }

    static func runPair(wrongKey: Bool, shortCode: Bool = false) throws {
        let key = try shortCode ? "482691" : SignalTransport.newPairingKey()
        let (server, port) = startListener(key: key)
        let client = SignalTransport()
        defer { server.stop(); client.stop() }
        var ready = false, failed = false
        var received: [SignalMessage] = []
        server.onFailure = { _ in failed = true }
        client.onFailure = { _ in failed = true }
        client.onReady = { ready = true }
        server.onMessage = { received.append($0) }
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

    static func testAuthenticatedReconnectTakeover() throws {
        let key = try SignalTransport.newPairingKey()
        let (server, port) = startListener(key: key, keepListenerAlive: true)
        let client1 = SignalTransport()
        let badClient = SignalTransport()
        let client2 = SignalTransport()
        defer { server.stop(); client1.stop(); badClient.stop(); client2.stop() }

        var serverReadyCount = 0
        var replacedCount = 0
        var disconnectedCount = 0
        var serverMessages: [SignalMessage] = []
        server.onReady = { serverReadyCount += 1 }
        server.onClientReplaced = { replacedCount += 1 }
        server.onClientDisconnected = { _ in disconnectedCount += 1 }
        server.onMessage = { serverMessages.append($0) }

        var client1Ready = false, client1Failed = false
        client1.onReady = { client1Ready = true }
        client1.onFailure = { _ in client1Failed = true }
        try client1.connect(host: "127.0.0.1", key: key, port: port)
        require(wait { client1Ready && serverReadyCount == 1 } && !client1Failed, "initial client connects")

        var badReady = false, badFailed = false
        badClient.onReady = { badReady = true }
        badClient.onFailure = { _ in badFailed = true }
        try badClient.connect(host: "127.0.0.1", key: SignalTransport.newPairingKey(), port: port)
        require(wait(seconds: 17) { badFailed } && !badReady, "unauthenticated takeover attempt fails")
        require(replacedCount == 0 && disconnectedCount == 0 && !client1Failed, "failed takeover preserves active client")

        client1.send(SignalMessage(type: "candidate", session: "initial", candidate: "still-alive"))
        require(wait { serverMessages.count == 1 } && serverMessages[0].candidate == "still-alive",
                "active client stays functional after rejected takeover")

        var client2Ready = false, client2Failed = false
        client2.onReady = { client2Ready = true }
        client2.onFailure = { _ in client2Failed = true }
        try client2.connect(host: "127.0.0.1", key: key, port: port)
        require(wait { client2Ready && replacedCount == 1 && serverReadyCount == 2 } && !client2Failed,
                "authenticated takeover promotes replacement client")
        require(wait { client1Failed }, "superseded client connection is closed")
        require(disconnectedCount == 0, "replacement does not emit disconnect handler")

        client2.send(SignalMessage(type: "offer", session: "takeover", sdp: "second-client"))
        require(wait { serverMessages.count == 2 } && serverMessages[1].sdp == "second-client",
                "replacement client delivers messages")
        print("PASS: authenticated takeover and wrong-key protection with keepListenerAlive")
    }

    static func testDesktopAudioPacketAndRingBuffer() throws {
        // Stereo packet round trip
        let stereoSamples: [Int16] = [1000, -1000, 2000, -2000, 3000, -3000]
        let stereoEncoded = DesktopAudioPacket.encode(interleavedInt16: stereoSamples, channels: 2, sampleRate: 48_000, sequence: 42)
        guard let stereoDecoded = DesktopAudioPacket.decode(stereoEncoded) else {
            require(false, "valid stereo desktop audio packet decodes")
            return
        }
        require(stereoDecoded.channels == 2 && stereoDecoded.sampleRate == 48_000 && stereoDecoded.sequence == 42,
                "stereo packet metadata preserved")
        require(stereoDecoded.pcm16Data.count == stereoSamples.count * 2, "stereo payload size preserved")

        // Mono packet round trip
        let monoSamples: [Int16] = [4096, -4096, 8192]
        let monoEncoded = DesktopAudioPacket.encode(interleavedInt16: monoSamples, channels: 1, sampleRate: 24_000, sequence: 7)
        guard let monoDecoded = DesktopAudioPacket.decode(monoEncoded) else {
            require(false, "valid mono desktop audio packet decodes")
            return
        }
        require(monoDecoded.channels == 1 && monoDecoded.sampleRate == 24_000 && monoDecoded.sequence == 7,
                "mono packet metadata preserved")

        // Malformed rejection
        require(DesktopAudioPacket.decode(Data([0x01, 0x02])) == nil, "short header rejected")
        var badMagic = stereoEncoded; badMagic[0] = 0xFF
        require(DesktopAudioPacket.decode(badMagic) == nil, "bad magic rejected")
        var badVersion = stereoEncoded; badVersion[2] = 9
        require(DesktopAudioPacket.decode(badVersion) == nil, "bad version rejected")
        var badChannels = stereoEncoded; badChannels[3] = 3
        require(DesktopAudioPacket.decode(badChannels) == nil, "unsupported channel count rejected")
        var badRate = stereoEncoded; badRate[4] = 0x10; badRate[5] = 0x00; badRate[6] = 0x00; badRate[7] = 0x00
        require(DesktopAudioPacket.decode(badRate) == nil, "invalid sample rate rejected")
        require(DesktopAudioPacket.decode(stereoEncoded.dropLast(1)) == nil, "truncated payload rejected")

        // Ring buffer prefill, fade-in, L/R separation, underrun fade-out
        let ring = DesktopStereoPCMRingBuffer()
        let smallFrames = [Int16](repeating: 16_384, count: 100 * 2)
        let smallData = DesktopAudioPacket.decode(
            DesktopAudioPacket.encode(interleavedInt16: smallFrames, channels: 2, sampleRate: 48_000, sequence: 0)
        )!.pcm16Data
        ring.enqueue(int16Data: smallData, channels: 2, sourceSampleRate: 48_000)
        var outL = [Float](repeating: 1, count: 128)
        var outR = [Float](repeating: 1, count: 128)
        outL.withUnsafeMutableBufferPointer { lBuf in
            outR.withUnsafeMutableBufferPointer { rBuf in
                ring.tryPopStereoNonInterleaved(left: lBuf.baseAddress!, right: rBuf.baseAddress!, frameCount: 128)
            }
        }
        require(outL.allSatisfy { $0 == 0 } && outR.allSatisfy { $0 == 0 }, "ring stays silent during prefill")

        // Fill past prefill with distinct L (+0.5) / R (-0.5)
        ring.reset()
        var distinct = [Int16](repeating: 0, count: 2048 * 2)
        for i in 0..<2048 {
            distinct[i * 2] = 16_384
            distinct[i * 2 + 1] = -16_384
        }
        let distinctData = DesktopAudioPacket.decode(
            DesktopAudioPacket.encode(interleavedInt16: distinct, channels: 2, sampleRate: 48_000, sequence: 1)
        )!.pcm16Data
        ring.enqueue(int16Data: distinctData, channels: 2, sourceSampleRate: 48_000)
        require(ring.queuedFrameCount == 2048, "ring stores exact stereo frame count")
        var popL = [Float](repeating: 0, count: 256)
        var popR = [Float](repeating: 0, count: 256)
        popL.withUnsafeMutableBufferPointer { lBuf in
            popR.withUnsafeMutableBufferPointer { rBuf in
                ring.tryPopStereoNonInterleaved(left: lBuf.baseAddress!, right: rBuf.baseAddress!, frameCount: 256)
            }
        }
        require(abs(popL[0]) < abs(popL[128]) && popL[128] > 0.45 && popR[128] < -0.45,
                "ring fades in cleanly and preserves L/R separation")

        // Mono duplication + resampling (24 kHz -> 48 kHz doubles frame count)
        ring.reset()
        let monoResample = [Int16](repeating: 8_192, count: 1_000)
        let monoResampleData = DesktopAudioPacket.decode(
            DesktopAudioPacket.encode(interleavedInt16: monoResample, channels: 1, sampleRate: 24_000, sequence: 2)
        )!.pcm16Data
        ring.enqueue(int16Data: monoResampleData, channels: 1, sourceSampleRate: 24_000, targetSampleRate: 48_000)
        require(ring.queuedFrameCount == 2_000, "24 kHz -> 48 kHz linear resample doubles frames")
        var monoL = [Float](repeating: 0, count: 128)
        var monoR = [Float](repeating: 0, count: 128)
        monoL.withUnsafeMutableBufferPointer { lBuf in
            monoR.withUnsafeMutableBufferPointer { rBuf in
                ring.tryPopStereoNonInterleaved(left: lBuf.baseAddress!, right: rBuf.baseAddress!, frameCount: 128)
            }
        }
        require(monoL[100] > 0.2 && abs(monoL[100] - monoR[100]) < 0.001, "mono duplicates identically to L and R")

        // Overflow trimming caps at maxQueuedFrames
        let huge = [Int16](repeating: 1000, count: 4_000 * 2)
        let hugeData = DesktopAudioPacket.decode(
            DesktopAudioPacket.encode(interleavedInt16: huge, channels: 2, sampleRate: 48_000, sequence: 3)
        )!.pcm16Data
        for _ in 0..<4 {
            ring.enqueue(int16Data: hugeData, channels: 2, sourceSampleRate: 48_000)
        }
        require(ring.queuedFrameCount == DesktopStereoPCMRingBuffer.maxQueuedFrames,
                "overflow trimming caps ring depth")

        // Reset clears buffer
        ring.reset()
        require(ring.queuedFrameCount == 0, "reset empties desktop ring buffer")

        print("PASS: DesktopAudioPacket and DesktopStereoPCMRingBuffer")
    }

    static func testListenerHealthCheckAcceptsReconnect() throws {
        let key = try SignalTransport.newPairingKey()
        let (server, port) = startListener(key: key, keepListenerAlive: true)
        defer { server.stop() }

        server.ensureListenerHealthy()

        let client = SignalTransport()
        defer { client.stop() }
        var serverMessages: [SignalMessage] = []
        server.onMessage = { serverMessages.append($0) }

        var clientReady = false, clientFailed = false
        client.onReady = { clientReady = true }
        client.onFailure = { _ in clientFailed = true }
        try client.connect(host: "127.0.0.1", key: key, port: port)
        require(wait { clientReady } && !clientFailed, "client connects after ensureListenerHealthy()")
        client.send(SignalMessage(type: "candidate", session: "health", candidate: "after-check"))
        require(wait { serverMessages.count == 1 } && serverMessages[0].candidate == "after-check",
                "listener continues forwarding messages after health check")
        print("PASS: ensureListenerHealthy keeps persistent listener accepting connections")
    }

    static func testRejectsSecondClientWhenKeepListenerAliveFalse() throws {
        let key = try SignalTransport.newPairingKey()
        let (server, port) = startListener(key: key, keepListenerAlive: false)
        let client1 = SignalTransport()
        let client2 = SignalTransport()
        defer { server.stop(); client1.stop(); client2.stop() }

        var serverMessages: [SignalMessage] = []
        server.onMessage = { serverMessages.append($0) }

        var client1Ready = false, client1Failed = false
        client1.onReady = { client1Ready = true }
        client1.onFailure = { _ in client1Failed = true }
        try client1.connect(host: "127.0.0.1", key: key, port: port)
        require(wait { client1Ready } && !client1Failed, "first client connects")

        var client2Ready = false, client2Failed = false
        client2.onReady = { client2Ready = true }
        client2.onFailure = { _ in client2Failed = true }
        try client2.connect(host: "127.0.0.1", key: key, port: port)
        require(wait(seconds: 17) { client2Failed } && !client2Ready, "second client rejected when keepListenerAlive is false")

        client1.send(SignalMessage(type: "candidate", session: "single", candidate: "primary-ok"))
        require(wait { serverMessages.count == 1 } && serverMessages[0].candidate == "primary-ok" && !client1Failed,
                "first client unaffected by rejected second client")
        print("PASS: keepListenerAlive=false rejects second client")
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

        let activateInput = WindowInput(lease: "lease", sequence: 4, kind: "activateApp", key: "com.apple.Terminal", processID: 42)
        require(activateInput.valid(width: 500, height: 300), "activateApp validates with bundle ID or positive processID")
        let decodedActivate = try JSONDecoder().decode(WindowInput.self, from: JSONEncoder().encode(activateInput))
        require(decodedActivate.kind == "activateApp" && decodedActivate.key == "com.apple.Terminal" && decodedActivate.processID == 42,
                "activateApp round-trips through JSON")
        require(!WindowInput(lease: "lease", sequence: 4, kind: "activateApp").valid(width: 500, height: 300),
                "empty activateApp without processID or key is rejected")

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
        let desktopKey = WindowInput(lease: "lease", sequence: 5, kind: "key", key: "c", modifiers: ["cmd"])
        require(desktopKey.valid(width: 500, height: 300), "desktop key shortcut validates without coordinates")
        let desktopInsert = WindowInput(lease: "lease", sequence: 6, kind: "insertText", text: "Hello 世界", focus: "desktop")
        require(desktopInsert.valid(width: 500, height: 300), "desktop insertText validates with non-nil focus")
        let desktopNoFocus = WindowInput(lease: "lease", sequence: 7, kind: "insertText", text: "Hello", focus: nil)
        require(!desktopNoFocus.valid(width: 500, height: 300), "insertText still requires non-nil focus")
        let desktopSelected = WindowMessage(action: "selected", requestID: "sel-desktop", windowID: "desktop",
                                            mediaSession: "media", controlLease: "lease",
                                            controlState: WindowControlState(focus: "desktop-session-token"))
        let decodedSelected = try JSONDecoder().decode(WindowMessage.self, from: JSONEncoder().encode(desktopSelected))
        require(decodedSelected.controlState?.focus == "desktop-session-token",
                "selected WindowMessage round-trips initial Desktop Mode controlState.focus")

        var tracker = HostClickStateTracker()
        let p0 = CGPoint(x: 100, y: 200)
        require(tracker.nextClick(at: p0, right: false, time: 10.0) == 1 && tracker.count == 1, "first click is 1")
        require(tracker.nextClick(at: CGPoint(x: 104, y: 203), right: false, time: 10.25) == 2 && tracker.count == 2,
                "second click within interval and distance is 2")
        require(tracker.nextClick(at: CGPoint(x: 102, y: 199), right: false, time: 10.45) == 3 && tracker.count == 3,
                "third click within interval and distance is 3")
        require(tracker.nextClick(at: p0, right: false, time: 10.60) == 3 && tracker.count == 3,
                "fourth click clamps at 3")
        require(tracker.nextClick(at: p0, right: false, time: 11.20) == 1 && tracker.count == 1,
                "click exceeding interval resets to 1")
        require(tracker.nextClick(at: CGPoint(x: 110, y: 200), right: false, time: 11.30) == 1 && tracker.count == 1,
                "click exceeding distance resets to 1")
        require(tracker.nextClick(at: CGPoint(x: 110, y: 200), right: true, time: 11.40) == 1 && tracker.count == 1,
                "switching left to right resets to 1")
        require(tracker.nextClick(at: CGPoint(x: 110, y: 200), right: true, time: 11.50) == 2 && tracker.count == 2,
                "consecutive right clicks increment to 2")
        require(tracker.nextClick(at: CGPoint(x: 110, y: 200), right: false, time: 11.60) == 1 && tracker.count == 1,
                "switching right to left resets to 1")
        tracker.reset()
        require(tracker.count == 0, "reset clears click count")
        require(tracker.nextClick(at: p0, right: false, time: 11.65) == 1 && tracker.count == 1,
                "click after reset starts at 1")

        let cursorShape = RemoteCursorShape(
            id: "0123456789abcdef",
            widthPoints: 24,
            heightPoints: 24,
            hotSpotX: 4.5,
            hotSpotY: 3.5,
            pngData: Data([0x89, 0x50, 0x4E, 0x47])
        )
        let decodedShape = try JSONDecoder().decode(RemoteCursorShape.self, from: JSONEncoder().encode(cursorShape))
        require(decodedShape == cursorShape, "RemoteCursorShape JSON round-trip")

        let hoverMsg = WindowMessage(
            action: "pointerHover",
            requestID: "hover-1",
            windowID: "desktop",
            mediaSession: "media",
            controlLease: "lease",
            pointerX: 123.5,
            pointerY: 456.25
        )
        let decodedHover = try JSONDecoder().decode(WindowMessage.self, from: JSONEncoder().encode(hoverMsg))
        require(decodedHover.action == "pointerHover" && decodedHover.pointerX == 123.5 && decodedHover.pointerY == 456.25 &&
                decodedHover.controlLease == "lease", "pointerHover WindowMessage JSON round-trip")

        let cursorMsg = WindowMessage(
            action: "cursorShape",
            requestID: "cursor-1",
            windowID: "desktop",
            mediaSession: "media",
            cursor: cursorShape
        )
        let decodedCursorMsg = try JSONDecoder().decode(WindowMessage.self, from: JSONEncoder().encode(cursorMsg))
        require(decodedCursorMsg.action == "cursorShape" && decodedCursorMsg.cursor == cursorShape,
                "cursorShape WindowMessage JSON round-trip")

        let textState = WindowControlState(focus: "desktop-token", textInputActive: true)
        let decodedTextState = try JSONDecoder().decode(WindowControlState.self, from: JSONEncoder().encode(textState))
        require(decodedTextState.focus == "desktop-token" && decodedTextState.textInputActive == true,
                "WindowControlState textInputActive JSON round-trip")

        print("PASS: Mini Pad capability, desktop pixel fitting, drag release and Dock restoration")
    }

    static func testWallpaperProtocol() throws {
        require(SignalTransport.maximumMessage == 256 * 1024, "maximumMessage unchanged at 256 KB")
        let offer = SignalMessage(type: "offer", session: "wall", wallpaperSupported: true, hostDisplayName: "Studio Mac")
        let decodedOffer = try JSONDecoder().decode(SignalMessage.self, from: JSONEncoder().encode(offer))
        require(decodedOffer.wallpaperSupported == true && decodedOffer.hostDisplayName == "Studio Mac",
                "wallpaper capability and host display name round trip")

        let legacyOffer = try JSONDecoder().decode(SignalMessage.self, from: Data(#"{"type":"offer","session":"legacy"}"#.utf8))
        require(legacyOffer.wallpaperSupported == nil && legacyOffer.hostDisplayName == nil,
                "legacy offer has nil wallpaper fields")

        require(WallpaperChunkAssembler.split(Data()) == nil, "empty wallpaper rejected")
        let oversized = Data(repeating: 0xAB, count: WallpaperChunkAssembler.maximumBytes + 1)
        require(WallpaperChunkAssembler.split(oversized) == nil, "oversized (> 600 KB) wallpaper rejected")

        let payload = Data((0..<(300 * 1024)).map { UInt8($0 & 0xFF) })
        guard let chunks = WallpaperChunkAssembler.split(payload, width: 1600, height: 900, requestID: "wp-1") else {
            require(false, "300 KB wallpaper should split into chunks")
            return
        }
        require(chunks.count == 3, "300 KB splits into 3 chunks <= 128 KB")
        require(chunks.allSatisfy { ($0.wallpaperData?.count ?? 0) <= WallpaperChunkAssembler.chunkSize },
                "every chunk <= 128 KB")
        let encodedFirst = try JSONEncoder().encode(chunks[0])
        require(encodedFirst.count <= SignalTransport.maximumMessage, "encoded wallpaper chunk fits inside 256 KB signaling frame")

        let assembler = WallpaperChunkAssembler()
        // Deliver out of order via Codable round-trip
        var reassembled: Data?
        for message in [chunks[2], chunks[0], chunks[1]] {
            let roundTripped = try JSONDecoder().decode(WindowMessage.self, from: JSONEncoder().encode(message))
            if let done = try assembler.append(roundTripped) {
                reassembled = done
            }
        }
        require(reassembled == payload, "out-of-order wallpaper chunks reassemble identically")

        // Reject digest corruption
        var corrupted = chunks
        corrupted[1].wallpaperData?[0] ^= 0xFF
        do {
            for msg in corrupted { _ = try assembler.append(msg) }
            require(false, "corrupted wallpaper chunk must fail digest verification")
        } catch {}

        // Reject invalid index / chunkCount / > 600 KB assembled
        var badIndex = chunks[0]
        badIndex.wallpaperChunkIndex = 5
        do {
            _ = try assembler.append(badIndex)
            require(false, "out-of-range chunk index rejected")
        } catch {}

        let tooManyDigest = WallpaperChunkAssembler.sha256Hex(Data(repeating: 1, count: 5 * 128 * 1024))
        do {
            for idx in 0..<5 {
                let hugeChunk = WindowMessage(
                    action: "wallpaper",
                    requestID: "huge",
                    wallpaperData: Data(repeating: 1, count: 128 * 1024),
                    wallpaperChunkIndex: idx,
                    wallpaperChunkCount: 5,
                    wallpaperDigest: tooManyDigest
                )
                _ = try assembler.append(hugeChunk)
            }
            require(false, "total > 600 KB rejected")
        } catch {}
        print("PASS: H2 wallpaper chunking, reassembly, bounds and digest verification")
    }

    static func testFrontmostMetadata() throws {
        let win = RemoteWindow(
            id: "w1", number: 77, processID: 456, application: "Terminal", title: "zsh",
            widthPoints: 800, heightPoints: 600, frontmost: true, zOrder: 0
        )
        let decoded = try JSONDecoder().decode(RemoteWindow.self, from: JSONEncoder().encode(win))
        require(decoded.frontmost == true && decoded.zOrder == 0, "H3 frontmost and zOrder round trip")

        let legacyWindowJSON = #"{"id":"w0","number":10,"processID":11,"application":"Old","title":"T","widthPoints":500,"heightPoints":400}"#
        let legacyWin = try JSONDecoder().decode(RemoteWindow.self, from: Data(legacyWindowJSON.utf8))
        require(legacyWin.frontmost == nil && legacyWin.zOrder == nil, "legacy RemoteWindow decodes with nil frontmost/zOrder")
        print("PASS: H3 frontmost and zOrder metadata compatibility")
    }

    static func testFastResumeProtocol() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let win = RemoteWindow(id: "w1", number: 9, processID: 12, application: "Xcode", title: "Project", widthPoints: 1000, heightPoints: 800, frontmost: true, zOrder: 0)
        let token = try HostResumeSessionStore.generateToken()
        require(Data(base64Encoded: token)?.count == 32, "resume token is 32-byte base64")
        require(HostResumeSessionStore.constantTimeEquals(token, token), "constant-time check matches equal tokens")
        require(!HostResumeSessionStore.constantTimeEquals(token, token + "x"), "constant-time check rejects differing length")
        require(!HostResumeSessionStore.constantTimeEquals("", ""), "constant-time check rejects empty tokens")

        let ticket = FastResumeTicket(
            host: "100.64.0.2", port: "45990", mediaPort: "45991", pairingKey: "482691",
            mediaRoute: "fixed-udp-v2", bridgeTransport: "network", networkLabel: "Tailscale",
            windowSession: "sess-1", resumeToken: token, selectedWindow: win,
            hostDisplayName: "MacBook Pro", ttlSeconds: HostResumeSessionStore.defaultTTLSeconds, suspendedAt: now
        )
        let decodedTicket = try JSONDecoder().decode(FastResumeTicket.self, from: JSONEncoder().encode(ticket))
        require(decodedTicket == ticket, "FastResumeTicket Codable and Equatable round trip")
        require(!ticket.isExpired(at: now.addingTimeInterval(599)) && ticket.remainingSeconds(at: now.addingTimeInterval(590)) == 10,
                "ticket valid before TTL")
        require(ticket.isExpired(at: now.addingTimeInterval(600)), "ticket expires at TTL boundary")

        let store = HostResumeSessionStore()
        store.park(windowSession: "sess-1", resumeToken: token, selectedWindow: win, controlLease: "lease-1", ttlSeconds: 600, now: now)
        require(store.validate(windowSession: "sess-1", resumeToken: token, at: now.addingTimeInterval(100)),
                "store validates matching session and token")
        require(!store.validate(windowSession: "sess-1", resumeToken: "wrong-token", at: now.addingTimeInterval(100)),
                "store rejects wrong token")
        require(!store.validate(windowSession: "sess-1", resumeToken: token, at: now.addingTimeInterval(601)),
                "store rejects expired entry")
        require(store.activeEntry(at: now.addingTimeInterval(601)) == nil, "expired entry clears store")

        store.park(windowSession: "sess-2", resumeToken: token, selectedWindow: win, controlLease: "lease-2", ttlSeconds: 600, now: now)
        let consumed = store.consume(windowSession: "sess-2", resumeToken: token, at: now.addingTimeInterval(10))
        require(consumed?.windowSession == "sess-2" && consumed?.selectedWindow == win, "consume returns parked entry")
        require(store.consume(windowSession: "sess-2", resumeToken: token, at: now.addingTimeInterval(11)) == nil,
                "consume invalidates token after single use")

        store.park(windowSession: "sess-3", resumeToken: token, selectedWindow: win, controlLease: nil, ttlSeconds: 600, now: now)
        store.clear()
        require(store.activeEntry(at: now) == nil, "clear invalidates parked session")

        let resumeSig = SignalMessage(
            type: "resume", session: "sess-1", fastResumeSupported: true, fastResumeTTLSeconds: 600, resumeToken: token,
            window: WindowMessage(action: "resume", requestID: "r1", windowID: win.id, viewport: WindowViewport(width: 649, height: 541))
        )
        let decodedResume = try JSONDecoder().decode(SignalMessage.self, from: JSONEncoder().encode(resumeSig))
        require(decodedResume.type == "resume" && decodedResume.resumeToken == token && decodedResume.window?.action == "resume",
                "resume SignalMessage round trip")

        let resumedWin = WindowMessage(
            action: "resumed", requestID: "r1", selected: win, mediaSession: "m2",
            controlLease: "lease-new", resumeToken: "next-tok", fastResumeTTLSeconds: 600, resumed: true
        )
        let decodedResumed = try JSONDecoder().decode(WindowMessage.self, from: JSONEncoder().encode(resumedWin))
        require(decodedResumed.resumed == true && decodedResumed.resumeToken == "next-tok" && decodedResumed.fastResumeTTLSeconds == 600,
                "resumed WindowMessage round trip")

        let legacyWin = try JSONDecoder().decode(WindowMessage.self, from: Data(#"{"version":1,"action":"select","requestID":"old"}"#.utf8))
        require(legacyWin.resumeToken == nil && legacyWin.fastResumeTTLSeconds == nil && legacyWin.resumed == nil &&
                legacyWin.wallpaperData == nil && legacyWin.wallpaperDigest == nil,
                "legacy WindowMessage decodes with nil H2/H4 fields")

        // Verify keepListenerAlive allows second client connection on same port with zero rebind
        let key = try SignalTransport.newPairingKey()
        let (server, port) = startListener(key: key, keepListenerAlive: true)
        let client1 = SignalTransport(), client2 = SignalTransport()
        defer { server.stop(); client1.stop(); client2.stop() }
        var disconnected = false, serverFailed = false, serverFailureReason = ""
        var c1Ready = false, c2Ready = false
        var messages: [SignalMessage] = []
        server.onFailure = { serverFailureReason = $0; serverFailed = true }
        server.onClientDisconnected = { _ in disconnected = true }
        server.onMessage = { messages.append($0) }
        client1.onReady = { c1Ready = true }
        client2.onReady = { c2Ready = true }

        try client1.connect(host: "127.0.0.1", key: key, port: port)
        require(wait { c1Ready || serverFailed } && c1Ready && !serverFailed, "first client authenticates (\(serverFailureReason))")
        client1.send(SignalMessage(type: "window", session: "s1", window: WindowMessage(action: "suspend", requestID: "s")))
        require(wait { messages.count == 1 }, "first client message delivered")
        client1.stop()
        require(wait { disconnected || serverFailed } && disconnected && !serverFailed, "disconnect invokes onClientDisconnected without failing listener (\(serverFailureReason))")

        try client2.connect(host: "127.0.0.1", key: key, port: port)
        require(wait { c2Ready || serverFailed } && c2Ready && !serverFailed, "second client connects on kept-alive listener without rebind (\(serverFailureReason))")
        client2.send(SignalMessage(type: "resume", session: "s1", resumeToken: token))
        require(wait { messages.count == 2 } && messages[1].type == "resume", "second client message delivered")
        print("PASS: H4 fast resume ticket, store, messages, and keepListenerAlive reconnect")
    }

    static func testVoiceAudioProtocolAndRingBuffer() throws {
        require(VoiceAudioConstants.rightCommandKeyCode == 54, "Right Command key code is 54")
        require(VoiceAudioConstants.rightCommandDeviceMask == 0x10, "Right Command device mask is 0x10")
        require(VoiceAudioConstants.rightCommandPressFlagsRaw == 0x100010, "Right Command press flags raw is 0x100010")
        require(VoiceAudioConstants.virtualMicDeviceUID == "com.cabinw.kkremote.microphone.device", "virtual mic UID matches")
        require(VoiceAudioConstants.virtualMicDeviceName == "KKRemote Microphone", "virtual mic name matches")
        require(VoiceAudioConstants.defaultSampleRate == 48_000, "default sample rate is 48 kHz")
        require(VoiceAudioConstants.packetFrameCount == 960, "packet frame count is 960")

        // SignalMessage & WindowMessage round-trips
        let voiceOffer = SignalMessage(type: "offer", session: "voice-s", voiceInputSupported: true)
        let decodedOffer = try JSONDecoder().decode(SignalMessage.self, from: JSONEncoder().encode(voiceOffer))
        require(decodedOffer.voiceInputSupported == true, "SignalMessage voiceInputSupported round-trips")
        let legacyOffer = try JSONDecoder().decode(SignalMessage.self, from: Data(#"{"type":"offer","session":"old"}"#.utf8))
        require(legacyOffer.voiceInputSupported == nil, "legacy SignalMessage has nil voiceInputSupported")

        let startMsg = WindowMessage(action: "voiceStart", requestID: "v1", windowID: "w1", mediaSession: "m1", controlLease: "lease", voiceSampleRate: 48_000)
        let decodedStart = try JSONDecoder().decode(WindowMessage.self, from: JSONEncoder().encode(startMsg))
        require(decodedStart.action == "voiceStart" && decodedStart.voiceSampleRate == 48_000 && decodedStart.controlLease == "lease",
                "voiceStart WindowMessage round-trips")

        let stopMsg = WindowMessage(action: "voiceStop", requestID: "v2", windowID: "w1", mediaSession: "m1", controlLease: "lease")
        let decodedStop = try JSONDecoder().decode(WindowMessage.self, from: JSONEncoder().encode(stopMsg))
        require(decodedStop.action == "voiceStop", "voiceStop WindowMessage round-trips")

        let stateMsg = WindowMessage(action: "voiceState", requestID: "v1", mediaSession: "m1", voiceActive: true, voiceMicInstalled: true, voiceSampleRate: 48_000)
        let decodedState = try JSONDecoder().decode(WindowMessage.self, from: JSONEncoder().encode(stateMsg))
        require(decodedState.action == "voiceState" && decodedState.voiceActive == true && decodedState.voiceMicInstalled == true && decodedState.voiceSampleRate == 48_000,
                "voiceState WindowMessage round-trips")

        let legacyWin = try JSONDecoder().decode(WindowMessage.self, from: Data(#"{"version":1,"action":"select","requestID":"old"}"#.utf8))
        require(legacyWin.voiceActive == nil && legacyWin.voiceMicInstalled == nil && legacyWin.voiceSampleRate == nil,
                "legacy WindowMessage decodes with nil voice fields")

        // VoiceAudioPacket encode / decode / validation
        let samples: [Int16] = (0..<960).map { Int16(($0 % 200) * 100 - 10_000) }
        let encoded = VoiceAudioPacket.encode(samples: samples, sampleRate: 48_000, sequence: 42)
        require(encoded.count == VoiceAudioPacket.headerBytes + 960 * 2, "packet size matches 12-byte header + PCM16")
        require(encoded[0] == 0x4B && encoded[1] == 0x56 && encoded[2] == 1 && encoded[3] == 1, "KV header bytes are little-endian")
        guard let decoded = VoiceAudioPacket.decode(encoded) else {
            require(false, "valid VoiceAudioPacket must decode")
            return
        }
        require(decoded.sampleRate == 48_000 && decoded.sequence == 42 && decoded.pcm16Data.count == 960 * 2,
                "decoded VoiceAudioPacket preserves metadata and payload")

        require(VoiceAudioPacket.decode(Data(count: 11)) == nil, "reject < 12 bytes")
        require(VoiceAudioPacket.decode(encoded.prefix(12)) == nil, "reject empty payload")

        var badMagic = encoded
        badMagic[0] = 0x00
        require(VoiceAudioPacket.decode(badMagic) == nil, "reject invalid magic")

        var badVersion = encoded
        badVersion[2] = 2
        require(VoiceAudioPacket.decode(badVersion) == nil, "reject invalid version")

        var badChannels = encoded
        badChannels[3] = 2
        require(VoiceAudioPacket.decode(badChannels) == nil, "reject channels != 1")

        let lowRate = VoiceAudioPacket.encode(samples: [100, -100], sampleRate: 7_999, sequence: 1)
        require(VoiceAudioPacket.decode(lowRate) == nil, "reject sampleRate < 8000")
        let highRate = VoiceAudioPacket.encode(samples: [100, -100], sampleRate: 96_001, sequence: 1)
        require(VoiceAudioPacket.decode(highRate) == nil, "reject sampleRate > 96000")

        var oddPayload = encoded
        oddPayload.append(0x01)
        require(VoiceAudioPacket.decode(oddPayload) == nil, "reject odd payload byte count")

        let tooMany = VoiceAudioPacket.encode(samples: [Int16](repeating: 1, count: 4_801), sampleRate: 48_000, sequence: 1)
        require(VoiceAudioPacket.decode(tooMany) == nil, "reject > 4800 samples")

        // normalizedRMS bounds and ordering
        require(VoiceAudioPacket.normalizedRMS(int16Samples: []) == 0, "empty RMS is 0")
        require(VoiceAudioPacket.normalizedRMS(int16Samples: [0, 0, 0, 0]) == 0, "silence RMS is 0")
        let quietRMS = VoiceAudioPacket.normalizedRMS(int16Samples: [300, -300, 300, -300])
        let loudRMS = VoiceAudioPacket.normalizedRMS(int16Samples: [10_000, -10_000, 10_000, -10_000])
        let maxRMS = VoiceAudioPacket.normalizedRMS(int16Samples: [32_767, -32_768])
        require(quietRMS > 0 && loudRMS > quietRMS && maxRMS <= 1.0 && maxRMS > 0.9, "normalizedRMS scales monotonically in 0...1")

        // VoicePCMRingBuffer prefill, stereo duplication, resampling, cap clamp, underrun, reset
        let ring = VoicePCMRingBuffer()
        let firstHalf = VoiceAudioPacket.encode(samples: [Int16](repeating: 16_384, count: 960), sampleRate: 48_000, sequence: 0)
        let firstPacket = VoiceAudioPacket.decode(firstHalf)!
        ring.enqueue(int16Data: firstPacket.pcm16Data, sourceSampleRate: firstPacket.sampleRate)

        var out = [Float](repeating: -1, count: 512 * 2)
        out.withUnsafeMutableBufferPointer { buf in
            ring.tryPopStereoInterleaved(into: buf.baseAddress!, frameCount: 512)
        }
        require(out.allSatisfy { $0 == 0 }, "ring buffer outputs silence during < 1920 prefill")

        let secondHalf = VoiceAudioPacket.encode(samples: [Int16](repeating: 16_384, count: 960), sampleRate: 48_000, sequence: 1)
        let secondPacket = VoiceAudioPacket.decode(secondHalf)!
        ring.enqueue(int16Data: secondPacket.pcm16Data, sourceSampleRate: secondPacket.sampleRate)
        require(ring.queuedSampleCount == 1_920, "prefill threshold reached at 1920 samples")

        out.withUnsafeMutableBufferPointer { buf in
            ring.tryPopStereoInterleaved(into: buf.baseAddress!, frameCount: 512)
        }
        require(abs(out[0] - 0.5) < 0.001 && out[0] == out[1] && out[1022] == out[1023],
                "ring buffer duplicates mono sample to L/R stereo interleaved output")

        // Drain remaining 1408 + trigger sustained underrun (>= 1920 frames)
        var drain = [Float](repeating: 0, count: 4096 * 2)
        drain.withUnsafeMutableBufferPointer { buf in
            ring.tryPopStereoInterleaved(into: buf.baseAddress!, frameCount: 4096)
        }
        require(ring.queuedSampleCount == 0, "ring buffer drained")

        // After sustained underrun, 960 samples should re-enter prefill
        ring.enqueue(int16Data: firstPacket.pcm16Data, sourceSampleRate: 48_000)
        out.withUnsafeMutableBufferPointer { buf in
            ring.tryPopStereoInterleaved(into: buf.baseAddress!, frameCount: 512)
        }
        require(out.allSatisfy { $0 == 0 }, "ring buffer re-prefills after sustained underrun")

        // Reset clears buffer and resets prefill state
        ring.reset()
        require(ring.queuedSampleCount == 0, "reset empties ring buffer")

        // 44.1 kHz -> 48 kHz resampling
        let samples44k = (0..<2_205).map { Int16(min(32_767, max(-32_768, ($0 % 100) * 200))) }
        let pkt44k = VoiceAudioPacket.decode(VoiceAudioPacket.encode(samples: samples44k, sampleRate: 44_100, sequence: 1))!
        ring.enqueue(int16Data: pkt44k.pcm16Data, sourceSampleRate: pkt44k.sampleRate)
        require(ring.queuedSampleCount == 2_400, "44.1kHz 2205 samples resample to 2400 samples @ 48kHz")
        out.withUnsafeMutableBufferPointer { buf in
            ring.tryPopStereoInterleaved(into: buf.baseAddress!, frameCount: 512)
        }
        require(out[0] == out[1] && out.contains(where: { $0 != 0 }), "resampled audio pops as stereo")

        // Max depth clamp (12,000 samples) drops oldest cleanly
        ring.reset()
        for batch in 0..<15 {
            let val = Int16((batch + 1) * 1000)
            let chunk = VoiceAudioPacket.encode(samples: [Int16](repeating: val, count: 1_000), sampleRate: 48_000, sequence: UInt32(batch))
            let pkt = VoiceAudioPacket.decode(chunk)!
            ring.enqueue(int16Data: pkt.pcm16Data, sourceSampleRate: 48_000)
        }
        require(ring.queuedSampleCount == 12_000, "ring buffer clamps queued depth to 12000 samples")
        var headOut = [Float](repeating: 0, count: 4 * 2)
        headOut.withUnsafeMutableBufferPointer { buf in
            ring.tryPopStereoInterleaved(into: buf.baseAddress!, frameCount: 4)
        }
        let expectedHead = Float(4000) / 32_768.0 // batches 0..2 (3000 samples) dropped, batch 3 (val=4000) is oldest
        require(abs(headOut[0] - expectedHead) < 0.001 && headOut[0] == headOut[1], "overflow drops oldest samples cleanly")

        print("PASS: VoiceAudioPacket, VoicePCMRingBuffer, VoiceAudioConstants, and voice signaling")
    }

    @MainActor static func main() throws {
        if CommandLine.arguments.contains("--capture-mini-pad-preview") {
            try MiniPadPreviewCaptureProbe.run()
            return
        }
        try testMiniPadPreview()
        try testMiniPadControl()
        try testWallpaperProtocol()
        try testFrontmostMetadata()
        try testFastResumeProtocol()
        try testVoiceAudioProtocolAndRingBuffer()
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
        try testDesktopAudioPacketAndRingBuffer()
        try testAuthenticatedReconnectTakeover()
        try testListenerHealthCheckAcceptsReconnect()
        try testRejectsSecondClientWhenKeepListenerAliveFalse()
        print("SIGNAL_TESTS_PASSED")
    }
}
