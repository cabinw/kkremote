import Foundation

extension FastResumeTicket {
    init(
        host: String,
        port: String,
        mediaPort: String,
        pairingKey: String,
        mediaRoute: MediaRoute,
        bridgeTransport: BridgeTransportKind,
        networkLabel: String,
        windowSession: String,
        resumeToken: String,
        selectedWindow: RemoteWindow?,
        hostDisplayName: String?,
        ttlSeconds: Int,
        suspendedAt: Date = Date()
    ) {
        self.init(
            host: host,
            port: port,
            mediaPort: mediaPort,
            pairingKey: pairingKey,
            mediaRoute: mediaRoute.rawValue,
            bridgeTransport: bridgeTransport.rawValue,
            networkLabel: networkLabel,
            windowSession: windowSession,
            resumeToken: resumeToken,
            selectedWindow: selectedWindow,
            hostDisplayName: hostDisplayName,
            ttlSeconds: ttlSeconds,
            suspendedAt: suspendedAt
        )
    }

    var resolvedMediaRoute: MediaRoute {
        MediaRoute(rawValue: mediaRoute) ?? .ponteUDP
    }

    var resolvedBridgeTransport: BridgeTransportKind {
        BridgeTransportKind(rawValue: bridgeTransport) ?? .network
    }
}

enum FastResumeProtocol {
    static let defaultRetentionMinutes = 10
    static let retentionChoices = [0, 5, 10, 30]

    static func formatRemaining(_ seconds: Int) -> String {
        let clamped = max(0, seconds)
        let minutes = clamped / 60
        let remainder = clamped % 60
        return String(format: "%d:%02d", minutes, remainder)
    }

    static func makeResumeSignal(
        ticket: FastResumeTicket,
        requestID: String = UUID().uuidString,
        viewport: WindowViewport?
    ) -> SignalMessage {
        SignalMessage(
            type: "resume",
            session: ticket.windowSession,
            resumeToken: ticket.resumeToken,
            window: WindowMessage(
                action: "resume",
                requestID: requestID,
                windowID: ticket.selectedWindow?.id,
                viewport: viewport
            )
        )
    }

    static func makeResumedMessage(
        requestID: String,
        selected: RemoteWindow?,
        mediaSession: String?,
        controlLease: String?,
        controlState: WindowControlState?,
        error: String?,
        resumeToken: String?,
        ttlSeconds: Int
    ) -> WindowMessage {
        WindowMessage(
            action: "resumed",
            requestID: requestID,
            selected: selected,
            mediaSession: mediaSession,
            error: error,
            controlLease: controlLease,
            controlState: controlState,
            resumeToken: resumeToken,
            fastResumeTTLSeconds: ttlSeconds,
            resumed: true
        )
    }

    static func makeRejectedMessage(requestID: String, reason: String) -> WindowMessage {
        WindowMessage(
            action: "resumeRejected",
            requestID: requestID,
            error: reason,
            resumed: false
        )
    }
}
