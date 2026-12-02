#if os(iOS)
import OSLog
import SwiftUI
import WebKit

/// Runs the same Canvas renderer as the desktop study over the live video surface.
/// The workspace mounts a new instance for each connection and owns the actual video.
struct MiniPadConnectionGrid: UIViewRepresentable {
    let preview: MiniPadPreview?
    let firstFrameJPEG: Data?
    let liveReady: Bool
    let onRevealed: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let controller = configuration.userContentController
        let settings = "window.KKRemoteEmbedded = true;"
        controller.addUserScript(WKUserScript(source: settings, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        controller.add(context.coordinator, name: "kkConnect")
        let web = WKWebView(frame: .zero, configuration: configuration)
        web.isOpaque = false
        web.backgroundColor = UIColor(red: 243/255, green: 237/255, blue: 225/255, alpha: 1)
        web.scrollView.backgroundColor = .clear
        web.scrollView.contentInsetAdjustmentBehavior = .never
        web.scrollView.isScrollEnabled = false
        web.isUserInteractionEnabled = false
        web.isAccessibilityElement = true
        web.accessibilityIdentifier = "miniPadConnectionGrid"
        web.accessibilityLabel = "Connecting to the Mac desktop"
        context.coordinator.load(web)
        return web
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        context.coordinator.update(preview: preview, frame: firstFrameJPEG, liveReady: liveReady,
                                   reduced: reduceMotion, onRevealed: onRevealed)
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        coordinator.stop()
        webView.navigationDelegate = nil
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "kkConnect")
        webView.stopLoading()
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        private let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "KKRemote", category: "MiniPadEntrance")
        private weak var web: WKWebView?
        private var preview: MiniPadPreview?
        private var frame: Data?
        private var liveReady = false
        private var reduced = false
        private var onRevealed: (() -> Void)?
        private var pageReady = false
        private var sentReduced: Bool?
        private var sentPreview = false
        private var sentFrame = false
        private var rendererEnded = false
        private var revealPending = false
        private var revealed = false
        private var watchdog: Task<Void, Never>?

        func load(_ web: WKWebView) {
            self.web = web
            web.navigationDelegate = self
            guard let url = Bundle.main.url(forResource: "connect-demo", withExtension: "html") else {
                endRenderer(reason: "missing resource")
                return
            }
            web.loadFileURL(url, allowingReadAccessTo: url)
        }

        func update(preview: MiniPadPreview?, frame: Data?, liveReady: Bool, reduced: Bool,
                    onRevealed: @escaping () -> Void) {
            self.preview = preview
            self.frame = frame
            self.liveReady = liveReady
            self.reduced = reduced
            self.onRevealed = onRevealed
            synchronize()
        }

        func stop() {
            watchdog?.cancel()
            watchdog = nil
            web = nil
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
            rendererEnded = true
            synchronize()
        }

        private func synchronize() {
            guard let web, !revealed else { return }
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

        private func call(_ script: String, value: Any, in web: WKWebView) {
            web.callAsyncJavaScript(script + "; return true;", arguments: ["value": value], in: nil, in: .page) { [weak self] result in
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
                guard web != nil, liveReady, !revealed, rendererEnded || reduced else { return }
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
