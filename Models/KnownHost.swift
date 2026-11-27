import Foundation
import SwiftData

/// Host Key 指纹信任基线（TOFU: Trust On First Use）。
/// 首次连接由用户确认后保存；后续指纹变更多默认阻断并提示 MITM 风险。
@Model
final class KnownHost: Identifiable, Codable {
    var id: UUID
    var host: String
    var port: Int
    var fingerprint: String
    var firstSeenAt: Date
    var lastSeenAt: Date

    enum CodingKeys: String, CodingKey {
        case id, host, port, fingerprint, firstSeenAt, lastSeenAt
    }

    init(
        id: UUID = UUID(),
        host: String = "",
        port: Int = 22,
        fingerprint: String = "",
        firstSeenAt: Date = Date(),
        lastSeenAt: Date = Date()
    ) {
        self.id = id
        self.host = host
        self.port = port
        self.fingerprint = fingerprint
        self.firstSeenAt = firstSeenAt
        self.lastSeenAt = lastSeenAt
    }

    required init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        host = try container.decode(String.self, forKey: .host)
        port = try container.decode(Int.self, forKey: .port)
        fingerprint = try container.decode(String.self, forKey: .fingerprint)
        firstSeenAt = try container.decode(Date.self, forKey: .firstSeenAt)
        lastSeenAt = try container.decode(Date.self, forKey: .lastSeenAt)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(host, forKey: .host)
        try container.encode(port, forKey: .port)
        try container.encode(fingerprint, forKey: .fingerprint)
        try container.encode(firstSeenAt, forKey: .firstSeenAt)
        try container.encode(lastSeenAt, forKey: .lastSeenAt)
    }

    /// "host:port" 唯一键，用于快速查找与去重
    var endpointKey: String { "\(host):\(port)" }
}
