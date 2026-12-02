import Foundation

struct WatchRequest: Codable {
    enum Action: String, Codable { case snapshot, click, submit }
    let action: Action
    var id = UUID()
    var target: String?
    var focus: String?
    var text: String?
    var point: CGPoint?
    var crop: CGRect?
}

struct WatchReply: Codable {
    var error: String?
    var target: String?
    var focus: String?
    var title: String?
    var aspect: CGFloat?
    var jpeg: Data?
    var crop: CGRect?
}

enum WatchWire {
    static let full = CGRect(x: 0, y: 0, width: 1, height: 1)
    static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        return try encoder.encode(value)
    }
    static func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        try PropertyListDecoder().decode(type, from: data)
    }
}
