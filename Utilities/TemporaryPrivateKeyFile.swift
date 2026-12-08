import Foundation

/// 临时私钥文件的统一安全管理：先创建空文件并设为 0600，再写入真实内容；
/// 使用结束（含抛错退出）后覆写清零并删除，错误统一走 `AppLogger.keychain`。
///
/// 提供两种使用方式：
/// - `withKeyData(_:prefix:body:)`：RAII 闭包式，闭包结束自动清理，适用于单连接场景。
/// - `create(_:prefix:)` / `cleanup(path:)`：手动式，适用于批量连接等需要跨作用域存活的场景。
enum TemporaryPrivateKeyFile {
    /// RAII 风格：闭包正常返回或抛错后都会覆写清零并删除临时文件。
    static func withKeyData<R>(
        _ keyData: Data,
        prefix: String,
        body: (String) async throws -> R
    ) async throws -> R {
        let path = try create(keyData, prefix: prefix)
        defer { cleanup(path: path) }
        return try await body(path)
    }

    /// 创建临时私钥文件并返回其路径；调用方负责在适当时机调用 `cleanup(path:)`。
    static func create(_ keyData: Data, prefix: String) throws -> String {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)_\(UUID().uuidString)_key")
        do {
            // 先创建空文件并立即设为 0600，再写入真实内容，避免默认权限窗口。
            try Data().write(to: url)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            try keyData.write(to: url, options: [])
        } catch {
            cleanup(path: url.path, byteCount: keyData.count)
            throw error
        }
        return url.path
    }

    /// 覆写清零并删除指定临时私钥文件；可安全重复调用。
    static func cleanup(path: String) {
        let sizeNumber = try? FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber
        cleanup(path: path, byteCount: sizeNumber?.intValue ?? 0)
    }

    private static func cleanup(path: String, byteCount: Int) {
        let url = URL(fileURLWithPath: path)
        do {
            try Data(repeating: 0, count: max(byteCount, 4096)).write(to: url)
        } catch {
            AppLogger.keychain.error("Failed to scrub temp private key: \(error.localizedDescription)")
        }
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            AppLogger.keychain.error("Failed to remove temp private key: \(error.localizedDescription)")
        }
    }
}
