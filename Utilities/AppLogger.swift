import Foundation
import OSLog

/// 统一日志分类。关键 SwiftData / Keychain / SSH 错误必须用这里记录，禁止 `try?` 静默吞错。
enum AppLogger {
    static let auth = Logger(subsystem: "com.nexusshell.app", category: "Auth")
    static let database = Logger(subsystem: "com.nexusshell.app", category: "Database")
    static let keychain = Logger(subsystem: "com.nexusshell.app", category: "Keychain")
    static let ssh = Logger(subsystem: "com.nexusshell.app", category: "SSH")
    static let sftp = Logger(subsystem: "com.nexusshell.app", category: "SFTP")
    static let health = Logger(subsystem: "com.nexusshell.app", category: "Health")
    static let network = Logger(subsystem: "com.nexusshell.app", category: "Network")
    static let notification = Logger(subsystem: "com.nexusshell.app", category: "Notification")
    static let backup = Logger(subsystem: "com.nexusshell.app", category: "Backup")
    static let ui = Logger(subsystem: "com.nexusshell.app", category: "UI")
}
