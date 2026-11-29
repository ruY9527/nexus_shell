import Foundation
import Citadel
import NIOCore
import NIOSSH

struct RemoteFileItem: Identifiable, Equatable, Sendable {
    let name: String
    let path: String
    let isDirectory: Bool
    let size: Int64
    let modificationDate: Date?

    var id: String { path }

    static func normalized(path: String) -> String {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "/" else { return "/" }
        let isHome = trimmed == "~" || trimmed.hasPrefix("~/")
        let isAbsolute = trimmed.hasPrefix("/")
        var components: [String] = []
        for component in trimmed.split(separator: "/").map(String.init) {
            switch component {
            case "", ".", "~": continue
            case "..":
                if !components.isEmpty && components.last != ".." {
                    components.removeLast()
                } else if !isAbsolute && !isHome {
                    components.append(component)
                }
            default: components.append(component)
            }
        }
        let suffix = components.joined(separator: "/")
        if isHome { return suffix.isEmpty ? "~" : "~/\(suffix)" }
        if isAbsolute { return "/\(suffix)" }
        return suffix.isEmpty ? "." : suffix
    }

    static func join(directory: String, name: String) -> String {
        normalized(path: NSString(string: normalized(path: directory)).appendingPathComponent(name))
    }

    static func parent(of path: String) -> String {
        let normalized = normalized(path: path)
        guard normalized != "/", normalized != "~" else { return normalized }
        let parent = NSString(string: normalized).deletingLastPathComponent
        return parent.isEmpty ? "/" : parent
    }

    static func sortedForDisplay(_ items: [RemoteFileItem]) -> [RemoteFileItem] {
        items.sorted {
            ($0.isDirectory && !$1.isDirectory) ||
            ($0.isDirectory == $1.isDirectory && $0.name.localizedStandardCompare($1.name) == .orderedAscending)
        }
    }
}

enum SFTPError: LocalizedError {
    case connectionFailed(String)
    case authenticationFailed
    case notConnected
    case hostKeyPending
    case operationFailed(String)

    var errorDescription: String? {
        let prefix: String
        let detail: String
        switch self {
        case .connectionFailed(let value):
            prefix = String(localized: "SFTP connection failed")
            detail = value
        case .authenticationFailed:
            return String(localized: "SFTP authentication failed")
        case .notConnected:
            return String(localized: "SFTP is not connected")
        case .hostKeyPending:
            return String(localized: "Waiting for host key confirmation")
        case .operationFailed(let value):
            prefix = String(localized: "File operation failed")
            detail = value
        }
        return "\(prefix): \(detail)"
    }
}

private struct SFTPConnectionParams: Sendable {
    let host: String
    let port: Int
    let username: String
    let password: String?
    let privateKeyPath: String?
    let passphrase: String?
}

/// 独立 SFTP 通道。Citadel SSHClient/SFTPClient 的创建、认证和读写全部在 SFTPService 内部管理。
final class SFTPService: NSObject, @unchecked Sendable {
    private let metadataLock = NSLock()
    private var sshClient: SSHClient?
    private var sftpClient: SFTPClient?
    private var _params: SFTPConnectionParams?
    private var _knownFingerprints: [String: String] = [:]
    private var _pendingHostKey: HostKeyDecision?
    private let validator = TOFUHostKeyValidator()

    var onHostKeyDecision: ((HostKeyDecision) -> Void)?

    private var params: SFTPConnectionParams? {
        get { metadataLock.lock(); defer { metadataLock.unlock() }; return _params }
        set { metadataLock.lock(); _params = newValue; metadataLock.unlock() }
    }
    private var pendingHostKey: HostKeyDecision? {
        get { metadataLock.lock(); defer { metadataLock.unlock() }; return _pendingHostKey }
        set { metadataLock.lock(); _pendingHostKey = newValue; metadataLock.unlock() }
    }

    // 缓存的 home 目录，用于展开 ~ 路径
    private var cachedHomeDirectory: String?

    func configureKnownHosts(_ entries: [(host: String, port: Int, fingerprint: String)]) {
        let mapped = Dictionary(uniqueKeysWithValues: entries.map { ("\($0.host):\($0.port)", $0.fingerprint) })
        metadataLock.lock()
        _knownFingerprints = mapped
        metadataLock.unlock()
        validator.updateKnownFingerprints(mapped)
    }

    func rememberFingerprint(host: String, port: Int, fingerprint: String) {
        metadataLock.lock()
        _knownFingerprints["\(host):\(port)"] = fingerprint
        _pendingHostKey = nil
        metadataLock.unlock()
        // 通过公开 API 更新 validator 的基线，避免访问私有属性。
        validator.remember(host: host, port: port, fingerprint: fingerprint)
    }

    func connect(
        host: String,
        port: Int,
        username: String,
        password: String?,
        privateKeyPath: String?,
        passphrase: String?
    ) async throws {
        let connection = SFTPConnectionParams(
            host: host, port: port, username: username,
            password: password, privateKeyPath: privateKeyPath, passphrase: passphrase
        )
        params = connection
        pendingHostKey = nil
        cachedHomeDirectory = nil

        try await cleanup()

        // TOFU 配置：鉴权回调拿不到目标地址，连接前注入。
        validator.setConnectionHost(host, port: port)
        // SFTP 走正式连接，不跳过 TOFU。
        validator.updateTrustAllHostKeys(false)
        validator.setOnHostKeyDecision(onHostKeyDecision)

        let authMethod: SSHAuthenticationMethod
        if let privateKeyPath = connection.privateKeyPath {
            authMethod = try SSHPrivateKeyLoader.loadPrivateKey(
                from: privateKeyPath,
                passphrase: connection.passphrase,
                username: connection.username
            )
        } else if let password = connection.password {
            authMethod = .passwordBased(username: connection.username, password: password)
        } else {
            throw SFTPError.authenticationFailed
        }

        // Citadel 0.12.1: init 只有四个标签；connectTimeout 是初始化后可写属性。
        var settings = SSHClientSettings(
            host: connection.host,
            port: connection.port,
            authenticationMethod: { authMethod },
            hostKeyValidator: .custom(validator)
        )
        settings.connectTimeout = TimeAmount.seconds(10)

        do {
            let sshClient = try await SSHClient.connect(to: settings)
            let sftpClient = try await sshClient.openSFTP()
            metadataLock.lock()
            self.sshClient = sshClient
            self.sftpClient = sftpClient
            metadataLock.unlock()
        } catch {
            if validator.takePendingDecision() != nil || error is TOFUValidationError {
                throw SFTPError.hostKeyPending
            }
            let lowered = error.localizedDescription.lowercased()
            if lowered.contains("auth") || lowered.contains("password") || lowered.contains("permission denied") {
                throw SFTPError.authenticationFailed
            }
            throw SFTPError.connectionFailed(error.localizedDescription)
        }
    }

    /// 清理已有连接
    private func cleanup() async {
        metadataLock.lock()
        let sftp = sftpClient
        let ssh = sshClient
        sftpClient = nil
        sshClient = nil
        metadataLock.unlock()

        if let sftp = sftp {
            try? await sftp.close()
        }
        if let ssh = ssh {
            try? await ssh.close()
        }
        cachedHomeDirectory = nil
    }

    /// 解析远程路径，展开 ~ 为绝对路径
    private func resolveRemotePath(_ path: String) async throws -> String {
        let normalized = RemoteFileItem.normalized(path: path)

        if normalized == "~" || normalized.hasPrefix("~/") {
            metadataLock.lock()
            let cached = cachedHomeDirectory
            metadataLock.unlock()

            let home: String
            if let cached = cached {
                home = cached
            } else {
                guard let sftp = sftpClient else { throw SFTPError.notConnected }
                let resolved = try await sftp.getRealPath(atPath: ".")
                metadataLock.lock()
                cachedHomeDirectory = resolved
                metadataLock.unlock()
                home = resolved
            }
            if normalized == "~" { return home }
            let suffix = String(normalized.dropFirst(2))
            return "\(home)/\(suffix)"
        }
        return normalized
    }

    func listFiles(at path: String) async throws -> [RemoteFileItem] {
        let resolvedPath = try await resolveRemotePath(path)
        guard let sftp = sftpClient else { throw SFTPError.notConnected }

        let entries = try await sftp.listDirectory(atPath: resolvedPath)
        var items: [RemoteFileItem] = []
        for entry in entries {
            // Citadel 0.12.1: SFTPMessage.Name 只公开 components；条目字段在 SFTPPathComponent 上。
            for component in entry.components {
                let filename = component.filename
                guard filename != ".", filename != ".." else { continue }

                // 通过 POSIX 文件类型位判断目录，longname 以 d 开头作为兜底。
                let isDirectory: Bool
                if let permissions = component.attributes.permissions {
                    isDirectory = (permissions & 0o170000) == 0o040000
                } else {
                    isDirectory = component.longname.hasPrefix("d")
                }

                let size = Int64(component.attributes.size ?? 0)
                // AccessModificationTime.modificationTime 本身就是 Date。
                let modDate = component.attributes.accessModificationTime?.modificationTime

                items.append(RemoteFileItem(
                    name: filename,
                    path: RemoteFileItem.join(directory: resolvedPath, name: filename),
                    isDirectory: isDirectory,
                    size: size,
                    modificationDate: modDate
                ))
            }
        }
        return RemoteFileItem.sortedForDisplay(items)
    }

    func download(at path: String) async throws -> Data {
        let resolvedPath = try await resolveRemotePath(path)
        guard let sftp = sftpClient else { throw SFTPError.notConnected }

        return try await sftp.withFile(filePath: resolvedPath, flags: .read) { file in
            let buffer = try await file.readAll()
            return Data(buffer.readableBytesView)
        }
    }

    func upload(_ data: Data, to path: String) async throws {
        let resolvedPath = try await resolveRemotePath(path)
        guard let sftp = sftpClient else { throw SFTPError.notConnected }

        try await sftp.withFile(filePath: resolvedPath, flags: [.write, .create, .truncate]) { file in
            var buffer = ByteBufferAllocator().buffer(capacity: data.count)
            buffer.writeBytes(data)
            try await file.write(buffer)
        }
    }

    func createDirectory(at path: String) async throws {
        let resolvedPath = try await resolveRemotePath(path)
        guard let sftp = sftpClient else { throw SFTPError.notConnected }
        try await sftp.createDirectory(atPath: resolvedPath)
    }

    func disconnect() async {
        await cleanup()
    }
}
