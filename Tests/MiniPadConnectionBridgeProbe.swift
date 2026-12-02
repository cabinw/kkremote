// On a Mac with a graphical session: swift Tests/MiniPadConnectionBridgeProbe.swift
// Pass a local connect-demo.html as the optional argument to test another build.
import AppKit
import WebKit

@MainActor
private final class Probe: NSObject, NSApplicationDelegate, WKScriptMessageHandler {
    private let page: URL
    private let size = NSSize(width: 460, height: 580)
    private var window: NSWindow!
    private var web: WKWebView!
    private var frameSentAt: ContinuousClock.Instant?
    private var checkingReconnect = false

    init(page: URL) { self.page = page }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.addUserScript(WKUserScript(source: "window.KKRemoteEmbedded = true; window.KKRemoteStandby = true;",
                                                                injectionTime: .atDocumentStart, forMainFrameOnly: true))
        config.userContentController.add(self, name: "kkConnect")
        web = WKWebView(frame: NSRect(origin: .zero, size: size), configuration: config)
        // WebKit needs a window to drive requestAnimationFrame.
        window = NSWindow(contentRect: web.frame, styleMask: .borderless, backing: .buffered, defer: true)
        window.setFrameOrigin(NSPoint(x: 2 - size.width, y: 2 - size.height))
        window.contentView = web
        window.ignoresMouseEvents = true
        window.orderBack(nil)
        web.loadFileURL(page, allowingReadAccessTo: page)
        Task {
            try? await Task.sleep(for: .seconds(25))
            fail("Timed out waiting for the native animation")
        }
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        switch message.body as? String {
        case "ready": Task { await verifyStandbyAndStart() }
        case "finished":
            guard let sent = frameSentAt, sent.duration(to: .now) >= .seconds(1.6) else {
                fail("Finished before the delayed image could expand and zoom")
            }
            Task { await verifyDesktop() }
        default: fail("Unexpected renderer event")
        }
    }

    private func verifyStandbyAndStart() async {
        do {
            // Inspect canvas pixels, not just the ready message or the native paper background.
            let hasInk = try await web.callAsyncJavaScript("""
                const c = document.querySelector('#c');
                const p = c.getContext('2d').getImageData(0, 0, c.width, c.height).data;
                let ink = 0, paper = 0, left = c.width, right = 0, top = c.height, bottom = 0;
                for (let i = 0; i < p.length; i += 16) {
                    if (p[i + 3] < 240) continue;
                    if (p[i] < 170) ink++;
                    if (p[i] < 233) {
                        const x = (i / 4) % c.width, y = Math.floor((i / 4) / c.width);
                        left = Math.min(left, x); right = Math.max(right, x);
                        top = Math.min(top, y); bottom = Math.max(bottom, y);
                    }
                    if (p[i] > 225 && p[i+1] > 215 && p[i+2] > 195) paper++;
                }
                return p[0] === 245 && p[1] === 245 && p[2] === 245 && ink > 40 && paper > 200
                    && (right-left) / c.width >= 0.86 && (bottom-top) / c.height >= 0.86;
                """, in: nil, contentWorld: .page) as? Bool
            guard hasInk == true else { fail("Ready arrived without a viewport-filling ink field on the shared grey surface") }

            let sample = "document.querySelector('#c').toDataURL()"
            let first = try await web.evaluateJavaScript(sample) as? String
            try await Task.sleep(for: .milliseconds(300))
            let idle = try await web.evaluateJavaScript(sample) as? String
            guard let first, first == idle else { fail("The standby canvas was animating behind the card") }

            _ = try await web.evaluateJavaScript("window.kkConnect.start(); true")
            // On a busy Mac, WebKit may throttle this background test window to 1 fps.
            let deadline = ContinuousClock.now.advanced(by: .seconds(2))
            var moved = false
            repeat {
                try await Task.sleep(for: .milliseconds(200))
                if let image = try await web.evaluateJavaScript(sample) as? String { moved = image != first }
            } while !moved && ContinuousClock.now < deadline
            guard moved else { fail("The connection tap did not start the ink animation") }
            if checkingReconnect {
                print("PASS: the reconnect rendered fresh ink and started on tap")
                exit(0)
            }
            await sendImages()
        } catch { fail("Could not inspect the standby canvas: \(error.localizedDescription)") }
    }

    private func sendImages() async {
        do {
            // Four low-resolution swatches precede a completely different two-color sharp frame.
            let rgb = Data([200, 60, 50, 70, 120, 190, 110, 60, 150, 160, 170, 50])
            let preview: [String: Any] = ["columns": 2, "rows": 2, "rgb": rgb.base64EncodedString(), "aspect": 1.6]
            _ = try await web.callAsyncJavaScript("window.kkConnect.preview(value); return true;",
                                                  arguments: ["value": preview], in: nil, contentWorld: .page)
            try await Task.sleep(for: .seconds(2.7))
            let sample = "document.querySelector('#c').toDataURL()"
            // Change the canvas aspect after the thumbnail has settled, as on a device rotation.
            window.setContentSize(NSSize(width: 680, height: 360))
            try await Task.sleep(for: .milliseconds(350))
            let held = try await web.evaluateJavaScript(sample) as? String
            try await Task.sleep(for: .seconds(2.3))
            let later = try await web.evaluateJavaScript(sample) as? String
            guard let held, held == later else { fail("The settled dots changed while waiting for the sharp image") }

            frameSentAt = .now
            _ = try await web.callAsyncJavaScript("""
                const image = document.createElement('canvas');
                image.width = 800; image.height = 500;
                const g = image.getContext('2d');
                g.fillStyle = '#d96852'; g.fillRect(0, 0, 400, 500);
                g.fillStyle = '#56b596'; g.fillRect(400, 0, 400, 500);
                await window.kkConnect.frame(image.toDataURL('image/jpeg'));
                return true;
                """, in: nil, contentWorld: .page)
        } catch { fail("Could not deliver the synthetic images: \(error.localizedDescription)") }
    }

    private func verifyDesktop() async {
        do {
            let matches = try await web.callAsyncJavaScript("""
                const c = document.querySelector('#c'), g = c.getContext('2d');
                function matches(x, expected) {
                    const data = g.getImageData(Math.floor(c.width*x), Math.floor(c.height*.5), 1, 1).data;
                    return expected.every((v, i) => Math.abs(v - data[i]) < 12);
                }
                // The source has a 1.6 aspect in a wider viewport. Its outer bars must match
                // the keyboard and start screen through the very last frame.
                return c.width / c.height > 1.8 && matches(.25, [217,104,82]) && matches(.75, [86,181,150])
                    && [.01, .99].every(x => {
                        const data = g.getImageData(Math.floor(c.width*x), c.height >> 1, 1, 1).data;
                        return data[0] === 245 && data[1] === 245 && data[2] === 245;
                    });
                """, in: nil, contentWorld: .page) as? Bool
            guard matches == true else { fail("Finished without the two sharp-frame swatches on screen") }
            print("PASS: WebKit held the desktop dots for the delayed first frame, then revealed both sharp swatches")
            checkingReconnect = true
            frameSentAt = nil
            web.loadFileURL(page, allowingReadAccessTo: page)
        } catch { fail("Could not read the final canvas: \(error.localizedDescription)") }
    }
}

private func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("FAIL: \(message)\n".utf8))
    exit(1)
}

MainActor.assumeIsolated {
    guard CommandLine.arguments.count <= 2 else { fail("Expected at most one HTML path") }
    let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    let page = CommandLine.arguments.dropFirst().first.map { URL(fileURLWithPath: $0) }
        ?? repo.appendingPathComponent("docs/design/connect-animation/connect-demo.html")
    guard FileManager.default.isReadableFile(atPath: page.path) else { fail("Could not find the connection HTML") }
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let probe = Probe(page: page)
    app.delegate = probe
    withExtendedLifetime(probe) { app.run() }
}
