import Foundation
import Network
import Security
import CryptoKit

struct SignalMessage: Codable {
    var type: String
    var session: String
    var sdp: String? = nil
    var candidate: String? = nil
    var mid: String? = nil
    var line: Int32? = nil
    var bridgeVersion: Int? = nil
    var mediaPort: UInt16? = nil
    var mediaKey: String? = nil
    var videoFormat: String? = nil
    var windowProtocol: Int? = nil
    var windowSession: String? = nil
    var windowLayout: Bool? = nil
    var windowControl: Bool? = nil
    var windowShortcuts: Bool? = nil
    var physicalKeyboard: Bool? = nil
    var windowKeyboard: Bool? = nil
    var miniPadControl: Bool? = nil
    var wallpaperSupported: Bool? = nil
    var voiceInputSupported: Bool? = nil
    var hostDisplayName: String? = nil
    var fastResumeSupported: Bool? = nil
    var fastResumeTTLSeconds: Int? = nil
    var resumeToken: String? = nil
    var window: WindowMessage? = nil
}

struct FastResumeTicket: Codable, Equatable {
    var host: String
    var port: String
    var mediaPort: String
    var pairingKey: String
    var mediaRoute: String
    var bridgeTransport: String
    var networkLabel: String
    var windowSession: String
    var resumeToken: String
    var selectedWindow: RemoteWindow?
    var hostDisplayName: String?
    var ttlSeconds: Int
    var suspendedAt: Date

    var expiresAt: Date {
        suspendedAt.addingTimeInterval(TimeInterval(max(0, ttlSeconds)))
    }

    func isExpired(at now: Date = Date()) -> Bool {
        ttlSeconds <= 0 || now >= expiresAt
    }

    func remainingSeconds(at now: Date = Date()) -> Int {
        max(0, Int(ceil(expiresAt.timeIntervalSince(now))))
    }
}

final class HostResumeSessionStore {
    static let defaultTTLSeconds = 600

    struct Entry: Equatable {
        let windowSession: String
        let resumeToken: String
        let selectedWindow: RemoteWindow?
        let controlLease: String?
        let cachedCatalog: [RemoteWindow]
        let cachedIcons: [String: Data]
        let cachedDockOrder: [String]
        let ttlSeconds: Int
        let createdAt: Date
        let expiresAt: Date

        func isExpired(at now: Date = Date()) -> Bool {
            ttlSeconds <= 0 || now >= expiresAt
        }
    }

    private(set) var current: Entry?

    static func generateToken() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw LabError.message("无法生成恢复令牌")
        }
        return Data(bytes).base64EncodedString()
    }

    static func constantTimeEquals(_ lhs: String, _ rhs: String) -> Bool {
        let a = Array(lhs.utf8)
        let b = Array(rhs.utf8)
        guard !a.isEmpty, a.count == b.count else { return false }
        var diff: UInt8 = 0
        for index in 0..<a.count {
            diff |= a[index] ^ b[index]
        }
        return diff == 0
    }

    @discardableResult
    func park(
        windowSession: String,
        resumeToken: String,
        selectedWindow: RemoteWindow?,
        controlLease: String?,
        cachedCatalog: [RemoteWindow] = [],
        cachedIcons: [String: Data] = [:],
        cachedDockOrder: [String] = [],
        ttlSeconds: Int = HostResumeSessionStore.defaultTTLSeconds,
        now: Date = Date()
    ) -> Entry? {
        guard ttlSeconds > 0, !windowSession.isEmpty, !resumeToken.isEmpty else {
            current = nil
            return nil
        }
        let entry = Entry(
            windowSession: windowSession,
            resumeToken: resumeToken,
            selectedWindow: selectedWindow,
            controlLease: controlLease,
            cachedCatalog: cachedCatalog,
            cachedIcons: cachedIcons,
            cachedDockOrder: cachedDockOrder,
            ttlSeconds: ttlSeconds,
            createdAt: now,
            expiresAt: now.addingTimeInterval(TimeInterval(ttlSeconds))
        )
        current = entry
        return entry
    }

    func activeEntry(at now: Date = Date()) -> Entry? {
        guard let entry = current else { return nil }
        if entry.isExpired(at: now) {
            current = nil
            return nil
        }
        return entry
    }

    func validate(windowSession: String, resumeToken: String, at now: Date = Date()) -> Bool {
        guard let entry = activeEntry(at: now) else { return false }
        return Self.constantTimeEquals(entry.windowSession, windowSession) &&
               Self.constantTimeEquals(entry.resumeToken, resumeToken)
    }

    func consume(windowSession: String, resumeToken: String, at now: Date = Date()) -> Entry? {
        guard validate(windowSession: windowSession, resumeToken: resumeToken, at: now),
              let entry = current else { return nil }
        current = nil
        return entry
    }

    func clear() {
        current = nil
    }
}

/// TLS-PSK is only the lab's authenticated signaling transport.
/// Audio/video use WebRTC DTLS-SRTP, never this reliable byte stream.
final class SignalTransport {
    static let defaultPort: UInt16 = 45990
    static let maximumMessage = 256 * 1024
    private let queue = DispatchQueue(label: "kkremote.signaling")
    private let configLock = NSLock()
    private var listener: NWListener?
    private var listeningKey: String?
    private var listeningPort: UInt16 = 0
    private var listenerRetryCount = 0
    private var listenerRetryWork: DispatchWorkItem?
    private var listenerStopped = false
    private var connection: NWConnection?
    private var pendingConnection: NWConnection?
    private var connectionWasReady = false
    private var receiveBuffer = Data()
    private var pendingBytes = 0
    private var _keepListenerAlive = false
    var keepListenerAlive: Bool {
        get { configLock.lock(); defer { configLock.unlock() }; return _keepListenerAlive }
        set { configLock.lock(); _keepListenerAlive = newValue; configLock.unlock() }
    }
    var onReady: (() -> Void)?
    var onMessage: ((SignalMessage) -> Void)?
    var onStatus: ((String) -> Void)?
    var onFailure: ((String) -> Void)?
    var onClientDisconnected: ((String) -> Void)?
    var onClientReplaced: (() -> Void)?

    static func newPairingKey() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw LabError.message("无法生成配对密钥")
        }
        return Data(bytes).base64EncodedString()
    }

    static func pairingSecret(_ text: String) throws -> Data {
        let key = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if key.utf8.count == 6, key.utf8.allSatisfy({ (48...57).contains($0) }) {
            // Explicit lab convenience; hashing does not add entropy to a short code.
            return Data(SHA256.hash(data: Data(("kkremote-lab-pairing-code-v1:" + key).utf8)))
        }
        guard let secret = Data(base64Encoded: key), secret.count == 32 else {
            throw LabError.message("配对码应为 6 位数字或完整配对密钥")
        }
        return secret
    }

    private static func parameters(key: String) throws -> NWParameters {
        let secret = try Self.pairingSecret(key)
        let tls = NWProtocolTLS.Options()
        // Apple Network.framework's external PSK support currently requires TLS 1.2.
        // This pins an authenticated AES-GCM suite, with no plaintext fallback or trust bypass.
        sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
        sec_protocol_options_append_tls_ciphersuite(tls.securityProtocolOptions, tls_ciphersuite_t(rawValue: 0x00A8)!)
        let secretData = secret.withUnsafeBytes { DispatchData(bytes: $0) }
        let identity = Data("kkremote-lab-v1".utf8).withUnsafeBytes { DispatchData(bytes: $0) }
        sec_protocol_options_add_pre_shared_key(tls.securityProtocolOptions, secretData as __DispatchData, identity as __DispatchData)
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 10
        tcp.keepaliveInterval = 5
        tcp.keepaliveCount = 3
        return NWParameters(tls: tls, tcp: tcp)
    }

    func listen(key: String, port: UInt16) throws {
        let listener = try NWListener(using: Self.parameters(key: key), on: NWEndpoint.Port(rawValue: port)!)
        queue.async { [weak self] in
            guard let self else { listener.cancel(); return }
            self.listenerRetryWork?.cancel()
            self.listenerRetryWork = nil
            self.listeningKey = key
            self.listeningPort = port
            self.listenerStopped = false
            self.listenerRetryCount = 0
            self.installListener(listener, port: port)
        }
    }

    private func installListener(_ listener: NWListener, port: UInt16) {
        self.listener = listener
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            guard let self, let listener, self.listener === listener, !self.listenerStopped else { return }
            switch state {
            case .ready:
                self.listenerRetryCount = 0
                self.status("等待连接 · TLS 端口 \(port)")
            case .failed(let error):
                if self.keepListenerAlive, let key = self.listeningKey {
                    listener.cancel()
                    self.listener = nil
                    self.scheduleListenerRecovery(key: key, port: port, reason: error.localizedDescription)
                } else {
                    self.failListener("监听失败：\(error.localizedDescription)")
                }
            default:
                break
            }
        }
        listener.newConnectionHandler = { [weak self, weak listener] connection in
            guard let self, let listener, self.listener === listener, !self.listenerStopped else {
                connection.cancel()
                return
            }
            if self.connection != nil {
                if self.keepListenerAlive {
                    self.attachPendingTakeover(connection)
                } else {
                    connection.cancel()
                }
                return
            }
            self.attach(connection)
        }
        listener.start(queue: queue)
    }

    private func scheduleListenerRecovery(key: String, port: UInt16, reason: String) {
        listenerRetryWork?.cancel()
        listenerRetryCount += 1
        if listenerRetryCount > 6 {
            failListener("监听失败（重试已达上限）：\(reason)")
            return
        }
        status("监听中断，正在自动恢复端口 \(port)…")
        let delay = min(5.0, 1.5 * Double(listenerRetryCount))
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.listenerStopped, self.keepListenerAlive,
                  self.listener == nil, self.listeningKey == key, self.listeningPort == port else { return }
            do {
                let recreated = try NWListener(using: Self.parameters(key: key), on: NWEndpoint.Port(rawValue: port)!)
                self.installListener(recreated, port: port)
            } catch {
                self.scheduleListenerRecovery(key: key, port: port, reason: error.localizedDescription)
            }
        }
        listenerRetryWork = work
        queue.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func ensureListenerHealthy() {
        queue.async { [weak self] in
            guard let self, !self.listenerStopped, self.keepListenerAlive,
                  self.listeningPort > 0, let key = self.listeningKey else { return }
            if let existing = self.listener {
                switch existing.state {
                case .failed, .cancelled:
                    existing.cancel()
                    self.listener = nil
                default:
                    return
                }
            }
            self.listenerRetryWork?.cancel()
            self.listenerRetryWork = nil
            self.listenerRetryCount = 0
            let port = self.listeningPort
            do {
                let recreated = try NWListener(using: Self.parameters(key: key), on: NWEndpoint.Port(rawValue: port)!)
                self.installListener(recreated, port: port)
            } catch {
                self.scheduleListenerRecovery(key: key, port: port, reason: error.localizedDescription)
            }
        }
    }

    func connect(host: String, key: String, port: UInt16) throws {
        let host = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty, !host.contains("://"), port > 0 else {
            throw LabError.message("请填写主机名称或 IP，以及有效端口")
        }
        let connection = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: try Self.parameters(key: key))
        queue.async { self.attach(connection) }
    }

    private func bindConnectionStateHandler(_ target: NWConnection) {
        target.stateUpdateHandler = { [weak self, weak target] state in
            guard let self, let target, self.connection === target else { return }
            switch state {
            case .ready:
                self.connectionWasReady = true
                self.status("配对信令已连接；正在建立媒体")
                DispatchQueue.main.async { self.onReady?() }
                self.receive(target)
            case .failed(let error): self.handleConnectionLoss("信令连接失败：\(error.localizedDescription)")
            case .waiting(let error): self.status("等待网络：\(error.localizedDescription)")
            default: break
            }
        }
    }

    private func attach(_ newConnection: NWConnection) {
        connection = newConnection
        connectionWasReady = false
        receiveBuffer.removeAll(keepingCapacity: true)
        pendingBytes = 0
        bindConnectionStateHandler(newConnection)
        newConnection.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 15) { [weak self, weak newConnection] in
            guard let self, let newConnection, self.connection === newConnection else { return }
            if case .ready = newConnection.state { return }
            self.handleConnectionLoss("信令握手超时：检查端点、网络与配对码")
        }
    }

    private func attachPendingTakeover(_ candidate: NWConnection) {
        pendingConnection?.cancel()
        pendingConnection = candidate
        candidate.stateUpdateHandler = { [weak self, weak candidate] state in
            guard let self, let candidate, self.pendingConnection === candidate else { return }
            switch state {
            case .ready:
                self.pendingConnection = nil
                let previous = self.connection
                self.connection = candidate
                self.connectionWasReady = true
                self.receiveBuffer.removeAll(keepingCapacity: true)
                self.pendingBytes = 0
                self.bindConnectionStateHandler(candidate)
                previous?.cancel()
                self.status("配对信令已连接；正在建立媒体")
                DispatchQueue.main.async {
                    self.onClientReplaced?()
                    self.onReady?()
                }
                self.receive(candidate)
            case .failed, .waiting:
                candidate.cancel()
                self.pendingConnection = nil
            default:
                break
            }
        }
        candidate.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 10) { [weak self, weak candidate] in
            guard let self, let candidate, self.pendingConnection === candidate else { return }
            if case .ready = candidate.state { return }
            candidate.cancel()
            self.pendingConnection = nil
        }
    }

    func send(_ message: SignalMessage, completion: (() -> Void)? = nil) {
        queue.async { [self] in
            guard let connection = self.connection else {
                if let completion { DispatchQueue.main.async { completion() } }
                return
            }
            do {
                let payload = try JSONEncoder().encode(message)
                guard payload.count <= Self.maximumMessage, self.pendingBytes + payload.count + 4 <= 1024 * 1024 else {
                    self.handleConnectionLoss("信令队列超出上限")
                    if let completion { DispatchQueue.main.async { completion() } }
                    return
                }
                var size = UInt32(payload.count).bigEndian
                var frame = withUnsafeBytes(of: &size) { Data($0) }
                frame.append(payload)
                let count = frame.count
                self.pendingBytes += count
                connection.send(content: frame, completion: .contentProcessed { [weak self, weak connection] error in
                    if let completion { DispatchQueue.main.async { completion() } }
                    guard let self, let connection, self.connection === connection else { return }
                    self.pendingBytes -= count
                    if let error { self.handleConnectionLoss("信令发送失败：\(error.localizedDescription)") }
                })
            } catch {
                self.handleConnectionLoss("信令序列化失败")
                if let completion { DispatchQueue.main.async { completion() } }
            }
        }
    }

    private func receive(_ connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self, weak connection] data, _, complete, error in
            guard let self, let connection, self.connection === connection else { return }
            if let data {
                self.receiveBuffer.append(data)
                while self.receiveBuffer.count >= 4 {
                    let length = self.receiveBuffer.prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
                    guard length > 0, length <= Self.maximumMessage else { self.handleConnectionLoss("无效信令帧长度"); return }
                    let total = 4 + Int(length)
                    guard self.receiveBuffer.count >= total else { break }
                    let payload = self.receiveBuffer.subdata(in: 4..<total)
                    self.receiveBuffer = Data(self.receiveBuffer.dropFirst(total))
                    do {
                        let message = try JSONDecoder().decode(SignalMessage.self, from: payload)
                        DispatchQueue.main.async { self.onMessage?(message) }
                    } catch { self.handleConnectionLoss("无效信令消息"); return }
                }
            }
            if let error { self.handleConnectionLoss("信令接收失败：\(error.localizedDescription)"); return }
            if complete { self.handleConnectionLoss("对端已断开信令"); return }
            self.receive(connection)
        }
    }

    func detachActiveConnection() {
        queue.async { [self] in
            self.pendingConnection?.cancel()
            self.pendingConnection = nil
            self.connection?.cancel()
            self.connection = nil
            self.connectionWasReady = false
            self.receiveBuffer.removeAll()
            self.pendingBytes = 0
            if self.listener != nil {
                self.status("等待连接 · TLS 端口 \(self.listeningPort)")
            }
        }
    }

    func stop() {
        queue.async {
            self.listenerStopped = true
            self.listenerRetryWork?.cancel(); self.listenerRetryWork = nil
            self.listeningKey = nil; self.listenerRetryCount = 0
            self.listener?.cancel(); self.listener = nil
            self.pendingConnection?.cancel(); self.pendingConnection = nil
            self.connection?.cancel(); self.connection = nil
            self.connectionWasReady = false
            self.receiveBuffer.removeAll(); self.pendingBytes = 0
        }
    }

    private func status(_ value: String) { DispatchQueue.main.async { self.onStatus?(value) } }
    private func failListener(_ value: String) {
        listener?.cancel(); listener = nil
        pendingConnection?.cancel(); pendingConnection = nil
        connection?.cancel(); connection = nil
        connectionWasReady = false
        receiveBuffer.removeAll(); pendingBytes = 0
        DispatchQueue.main.async { self.onFailure?(value) }
    }
    private func handleConnectionLoss(_ value: String) {
        let wasReady = connectionWasReady
        connection?.cancel(); connection = nil
        connectionWasReady = false
        receiveBuffer.removeAll(); pendingBytes = 0
        if keepListenerAlive, listener != nil {
            status("等待连接 · TLS 端口 \(listeningPort)")
            if wasReady {
                DispatchQueue.main.async { self.onClientDisconnected?(value) }
            }
        } else {
            DispatchQueue.main.async { self.onFailure?(value) }
        }
    }
}

enum LabError: LocalizedError {
    case message(String)
    var errorDescription: String? { if case .message(let text) = self { return text }; return nil }
}
