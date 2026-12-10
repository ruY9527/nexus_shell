import Foundation
import Citadel
import NIOCore
import NIOSSH

enum SFTPError: LocalizedError {
    case connectionFailed(String)
    case authenticationFailed
    case notConnected
    case hostKeyPending
    case operationFailed(String)
    case fileTooLarge(limit: Int, actual: Int)
    case transferCancelled
    case invalidTextContent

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
        case .fileTooLarge(let limit, let actual):
            prefix = String(localized: "File is too large for the built-in editor")
            detail = String(localized: "\(ByteCountFormatter.string(fromByteCount: Int64(actual), countStyle: .file)) / limit \(ByteCountFormatter.string(fromByteCount: Int64(limit), countStyle: .file))")
        case .transferCancelled:
            return String(localized: "Transfer cancelled")
        case .invalidTextContent:
            return String(localized: "The remote file is not valid UTF-8 text")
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
    static let maximumTextSize = 1_048_576
    static let chunkSize = 64 * 1024

    let metadataLock = NSLock()
    var sshClient: SSHClient?
    /// 跳板机链路的中间客户端（最外层→最近），必须与 sftpClient 一起关闭。
    var jumpClients: [SSHClient] = []
    var sftpClient: SFTPClient?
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
    var cachedHomeDirectory: String?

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
        passphrase: String?,
        jumps: [SSHJumpTarget] = []
    ) async throws {
        let connection = SFTPConnectionParams(
            host: host, port: port, username: username,
            password: password, privateKeyPath: privateKeyPath, passphrase: passphrase
        )
        params = connection
        pendingHostKey = nil
        cachedHomeDirectory = nil

        await cleanup()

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

        var hopValidators: [TOFUHostKeyValidator] = []
        var openedJumps: [SSHClient] = []
        do {
            let sshClient: SSHClient
            if jumps.isEmpty {
                sshClient = try await SSHClient.connect(to: settings)
            } else {
                var current: SSHClient?
                for hop in jumps {
                    let hopValidator = TOFUHostKeyValidator()
                    hopValidator.updateKnownFingerprints(validator.fingerprintsSnapshot())
                    hopValidator.setConnectionHost(hop.connection.host, port: hop.connection.port)
                    hopValidator.updateTrustAllHostKeys(false)
                    hopValidator.setOnHostKeyDecision(onHostKeyDecision)
                    hopValidators.append(hopValidator)

                    let hopAuth: SSHAuthenticationMethod
                    if let hopKeyPath = hop.privateKeyPath {
                        hopAuth = try SSHPrivateKeyLoader.loadPrivateKey(
                            from: hopKeyPath,
                            passphrase: hop.passphrase,
                            username: hop.connection.username
                        )
                    } else if let hopPassword = hop.password {
                        hopAuth = .passwordBased(username: hop.connection.username, password: hopPassword)
                    } else {
                        throw SFTPError.authenticationFailed
                    }

                    var hopSettings = SSHClientSettings(
                        host: hop.connection.host,
                        port: hop.connection.port,
                        authenticationMethod: { hopAuth },
                        hostKeyValidator: .custom(hopValidator)
                    )
                    hopSettings.connectTimeout = TimeAmount.seconds(10)

                    let client: SSHClient
                    if let current {
                        client = try await current.jump(to: hopSettings)
                    } else {
                        client = try await SSHClient.connect(to: hopSettings)
                    }
                    openedJumps.append(client)
                    current = client
                }
                guard let nearest = current else { throw SFTPError.connectionFailed("empty jump chain") }
                // 最后一跳：经最近的跳板机连到目标，仍由 SFTPService 的 TOFU 校验器把关
                sshClient = try await nearest.jump(to: settings)
            }

            let sftpClient = try await sshClient.openSFTP()
            metadataLock.lock()
            self.sshClient = sshClient
            self.jumpClients = openedJumps
            self.sftpClient = sftpClient
            metadataLock.unlock()
        } catch {
            for hop in openedJumps { try? await hop.close() }
            let pending = validator.takePendingDecision()
                ?? hopValidators.compactMap { $0.takePendingDecision() }.first
            if pending != nil || error is TOFUValidationError {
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
        let hops = jumpClients
        sftpClient = nil
        sshClient = nil
        jumpClients = []
        metadataLock.unlock()

        if let sftp = sftp {
            try? await sftp.close()
        }
        if let ssh = ssh {
            try? await ssh.close()
        }
        for hop in hops {
            try? await hop.close()
        }
        cachedHomeDirectory = nil
    }

    /// 解析远程路径，展开 ~ 为绝对路径
    func resolveRemotePath(_ path: String) async throws -> String {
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
                    modificationDate: modDate,
                    permissions: component.attributes.permissions.map { $0 & 0o7777 }
                ))
            }
        }
        return RemoteFileItem.sortedForDisplay(items)
    }

    func createDirectory(at path: String) async throws {
        let resolvedPath = try await resolveRemotePath(path)
        guard let sftp = sftpClient else { throw SFTPError.notConnected }
        do { try await sftp.createDirectory(atPath: resolvedPath) }
        catch { throw SFTPError.operationFailed(error.localizedDescription) }
    }

    func disconnect() async {
        await cleanup()
    }
}
