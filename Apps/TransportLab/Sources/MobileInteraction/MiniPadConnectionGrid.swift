#if os(iOS)
import OSLog
import SwiftUI
import WebKit

/// Runs the same Canvas renderer as the desktop study over the live video surface.
/// The start card warms this surface while it is still covered. Each attempt owns its document.
struct MiniPadConnectionGrid: UIViewRepresentable {
    let active: Bool
    let preview: MiniPadPreview?
    let firstFrameJPEG: Data?
    let liveReady: Bool
    let onRevealed: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> Surface {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let controller = configuration.userContentController
        let settings = "window.KKRemoteEmbedded = true; window.KKRemoteStandby = true;"
        controller.addUserScript(WKUserScript(source: settings, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        controller.add(context.coordinator, name: "kkConnect")
        let web = WKWebView(frame: .zero, configuration: configuration)
        web.isOpaque = false
        web.backgroundColor = UIColor(MiniPadPalette.surface)
        web.scrollView.backgroundColor = .clear
        web.scrollView.contentInsetAdjustmentBehavior = .never
        web.scrollView.isScrollEnabled = false
        web.isUserInteractionEnabled = false
        let surface = Surface(web: web)
        context.coordinator.load(surface)
        return surface
    }

    func updateUIView(_ surface: Surface, context: Context) {
        surface.accessibilityElementsHidden = !active
        surface.isAccessibilityElement = active
        surface.accessibilityIdentifier = active ? "miniPadConnectionGrid" : nil
        surface.accessibilityLabel = active ? "Connecting to the Mac desktop" : nil
        context.coordinator.update(active: active, preview: preview, frame: firstFrameJPEG, liveReady: liveReady,
                                   reduced: reduceMotion, onRevealed: onRevealed)
    }

    static func dismantleUIView(_ surface: Surface, coordinator: Coordinator) {
        let webView = surface.web
        coordinator.stop()
        webView.navigationDelegate = nil
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "kkConnect")
        webView.stopLoading()
    }

    final class Surface: UIView {
        let web: WKWebView
        let cover = InkStartView()

        init(web: WKWebView) {
            self.web = web
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            accessibilityElementsHidden = true
            web.accessibilityElementsHidden = true
            addSubview(web)
            cover.backgroundColor = web.backgroundColor
            cover.isAccessibilityElement = false
            addSubview(cover)
        }

        required init?(coder: NSCoder) { return nil }

        override func layoutSubviews() {
            super.layoutSubviews()
            web.frame = bounds
            cover.frame = bounds
        }
    }

    /// One color sample per original time-zero cell. Reflow and clip the samples to
    /// round dots, using the same point pitch and centered bounds as the live canvas.
    final class InkStartView: UIView {
        private static let samples = UIImage(named: "MiniPadInkStart")?.cgImage

        override init(frame: CGRect) {
            super.init(frame: frame)
            contentMode = .redraw
            isOpaque = true
        }

        required init?(coder: NSCoder) { return nil }

        override func draw(_ rect: CGRect) {
            UIColor(MiniPadPalette.surface).setFill()
            UIRectFill(rect)
            guard let samples = Self.samples, let context = UIGraphicsGetCurrentContext() else { return }
            let shortSide = min(bounds.width, bounds.height)
            let inset = min(20, max(12, shortSide * 0.025))
            let pitch = max(min(12, max(9, shortSide / 60)), max(bounds.width, bounds.height) / 128)
            let columns = max(2, Int((bounds.width - 2 * inset) / pitch))
            let rows = max(2, Int((bounds.height - 2 * inset) / pitch))
            let width = CGFloat(columns) * pitch, height = CGFloat(rows) * pitch
            let grid = CGRect(x: (bounds.width - width) / 2, y: (bounds.height - height) / 2, width: width, height: height)
            guard let palette = CGContext(data: nil, width: columns, height: rows, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return }
            palette.interpolationQuality = .none
            palette.draw(samples, in: CGRect(x: 0, y: 0, width: columns, height: rows))
            guard let colors = palette.makeImage() else { return }
            let dots = CGMutablePath()
            // Match the embedded canvas's resting dots during the first-frame handoff.
            let radius = pitch * 0.23 * 0.82
            for row in 0..<rows {
                for column in 0..<columns {
                    let x = grid.minX + (CGFloat(column) + 0.5) * pitch
                    let y = grid.minY + (CGFloat(row) + 0.5) * pitch
                    dots.addEllipse(in: CGRect(x: x - radius, y: y - radius, width: 2 * radius, height: 2 * radius))
                }
            }
            context.addPath(dots)
            context.clip()
            context.interpolationQuality = .none
            UIImage(cgImage: colors).draw(in: grid)
        }
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        private let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "KKRemote", category: "MiniPadEntrance")
        private weak var surface: Surface?
        private var web: WKWebView? { surface?.web }
        private var active = false
        private var started = false
        private var preview: MiniPadPreview?
        private var frame: Data?
        private var liveReady = false
        private var reduced = false
        private var onRevealed: (() -> Void)?
        private var pageReady = false
        private var reloadOnStart = false
        private var sentReduced: Bool?
        private var sentPreview = false
        private var sentFrame = false
        private var rendererEnded = false
        private var revealPending = false
        private var revealed = false
        private var watchdog: Task<Void, Never>?

        func load(_ surface: Surface) {
            self.surface = surface
            let web = surface.web
            web.navigationDelegate = self
            guard let url = Bundle.main.url(forResource: "connect-demo", withExtension: "html") else {
                endRenderer(reason: "missing resource")
                return
            }
            web.loadFileURL(url, allowingReadAccessTo: url)
        }

        func update(active: Bool, preview: MiniPadPreview?, frame: Data?, liveReady: Bool, reduced: Bool,
                    onRevealed: @escaping () -> Void) {
            self.active = active
            self.preview = preview
            self.frame = frame
            self.liveReady = liveReady
            self.reduced = reduced
            self.onRevealed = onRevealed
            if active, reloadOnStart, let surface {
                reloadOnStart = false
                load(surface)
            }
            synchronize()
        }

        func stop() {
            watchdog?.cancel()
            watchdog = nil
            surface = nil
            onRevealed = nil
            preview = nil
            frame = nil
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame, message.webView === web else { return }
            switch message.body as? String {
            case "ready":
                pageReady = true
                log.notice("Canvas ready")
            case "finished":
                rendererEnded = true
                log.notice("Canvas finished desktop reveal")
            case "error":
                endRenderer(reason: "renderer error")
                return
            default: return
            }
            synchronize()
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { endRenderer(reason: "web process terminated") }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { endRenderer(reason: "navigation failed") }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { endRenderer(reason: "navigation failed") }

        private func endRenderer(reason: String) {
            guard web != nil, !rendererEnded, !revealed else { return }
            log.error("Canvas fallback: \(reason, privacy: .public)")
            surface?.cover.layer.removeAllAnimations()
            surface?.cover.alpha = 1
            surface?.cover.isHidden = false
            if !active && !started {
                // WebKit may reclaim the preloaded process while the start card is idle.
                pageReady = false
                reloadOnStart = true
                return
            }
            rendererEnded = true
            synchronize()
        }

        private func synchronize() {
            guard active, let web, !revealed else { return }
            if !liveReady {
                watchdog?.cancel()
                watchdog = nil
            } else if rendererEnded || reduced {
                revealOnNextUpdate()
                return
            } else if watchdog == nil {
                // If an image cannot be encoded or WebKit stops responding, still let the
                // user reach the already-presented desktop. No timer can fake a live frame.
                watchdog = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(9)) } catch { return }
                    self?.endRenderer(reason: "live frame watchdog")
                }
            }

            guard pageReady, !rendererEnded else { return }
            if !started {
                started = true
                call("window.kkConnect.start()", in: web)
                if let cover = surface?.cover {
                    // A cold tap and a warm tap begin with the same responsive ink field.
                    UIView.animate(withDuration: reduced ? 0 : 0.22, animations: { cover.alpha = 0 }) { finished in
                        if finished && cover.alpha == 0 { cover.isHidden = true }
                    }
                }
            }
            if sentReduced != reduced {
                sentReduced = reduced
                call("window.kkConnect.setReducedMotion(value)", value: reduced, in: web)
            }
            if !sentPreview, !sentFrame, let preview, preview.isValid {
                sentPreview = true
                log.notice("Sending desktop color preview")
                let payload: [String: Any] = ["columns": preview.columns, "rows": preview.rows,
                                              "aspect": preview.sourceAspectRatio, "rgb": preview.rgb.base64EncodedString()]
                call("window.kkConnect.preview(value)", value: payload, in: web)
            }
            if !sentFrame, let frame {
                sentFrame = true
                log.notice("Sending first decoded desktop frame")
                call("await window.kkConnect.frame(value)", value: "data:image/jpeg;base64," + frame.base64EncodedString(), in: web)
            }
        }

        private func call(_ script: String, value: Any? = nil, in web: WKWebView) {
            let arguments = value.map { ["value": $0] } ?? [:]
            web.callAsyncJavaScript(script + "; return true;", arguments: arguments, in: nil, in: .page) { [weak self] result in
                if case .failure = result { self?.endRenderer(reason: "bridge call failed") }
            }
        }

        private func revealOnNextUpdate() {
            guard !revealPending else { return }
            revealPending = true
            // A very fast live frame can arrive inside SwiftUI's updateUIView pass.
            // Change the workspace state only after that pass returns.
            Task { @MainActor [weak self] in
                guard let self else { return }
                revealPending = false
                guard web != nil, active, liveReady, !revealed, rendererEnded || reduced else { return }
                revealed = true
                watchdog?.cancel()
                watchdog = nil
                if reduced { log.notice("Showing live desktop with reduced motion") }
                onRevealed?()
            }
        }
    }
}
#endif
