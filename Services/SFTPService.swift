import Foundation
@preconcurrency import NMSSH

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

/// 独立 SFTP 通道。NMSSHSession/NMSFTP 的创建、认证和读写全部限定在 sftpQueue。
final class SFTPService: NSObject, @unchecked Sendable {
    private let sftpQueue = DispatchQueue(label: "com.nexusshell.sftp", qos: .userInitiated)
    private let metadataLock = NSLock()
    private var session: NMSSHSession?
    private var sftp: NMSFTP?
    private var _params: SFTPConnectionParams?
    private var _knownFingerprints: [String: String] = [:]
    private var _pendingHostKey: HostKeyDecision?

    var onHostKeyDecision: ((HostKeyDecision) -> Void)?

    private var params: SFTPConnectionParams? {
        get { metadataLock.lock(); defer { metadataLock.unlock() }; return _params }
        set { metadataLock.lock(); _params = newValue; metadataLock.unlock() }
    }
    private var pendingHostKey: HostKeyDecision? {
        get { metadataLock.lock(); defer { metadataLock.unlock() }; return _pendingHostKey }
        set { metadataLock.lock(); _pendingHostKey = newValue; metadataLock.unlock() }
    }

    func configureKnownHosts(_ entries: [(host: String, port: Int, fingerprint: String)]) {
        let mapped = Dictionary(uniqueKeysWithValues: entries.map { ("\($0.host):\($0.port)", $0.fingerprint) })
        metadataLock.lock()
        _knownFingerprints = mapped
        metadataLock.unlock()
    }

    func rememberFingerprint(host: String, port: Int, fingerprint: String) {
        metadataLock.lock()
        _knownFingerprints["\(host):\(port)"] = fingerprint
        _pendingHostKey = nil
        metadataLock.unlock()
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

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            sftpQueue.async { [weak self] in
                guard let self else {
                    continuation.resume(throwing: SFTPError.notConnected)
                    return
                }
                self.sftp?.disconnect()
                self.session?.disconnect()
                self.sftp = nil
                self.session = nil

                let session = NMSSHSession(host: connection.host, port: connection.port, andUsername: connection.username)
                session.timeout = 10
                session.delegate = self
                session.connect()
                guard session.isConnected else {
                    if self.pendingHostKey != nil {
                        continuation.resume(throwing: SFTPError.hostKeyPending)
                    } else {
                        continuation.resume(throwing: SFTPError.connectionFailed("\(connection.host):\(connection.port)"))
                    }
                    return
                }

                if let keyPath = connection.privateKeyPath {
                    _ = session.authenticate(byPublicKey: nil, privateKey: keyPath, andPassword: connection.passphrase)
                } else if let password = connection.password {
                    _ = session.authenticate(byPassword: password)
                }
                guard session.isAuthorized else {
                    session.disconnect()
                    continuation.resume(throwing: SFTPError.authenticationFailed)
                    return
                }

                let sftp = NMSFTP(session: session)
                guard sftp.connect() else {
                    session.disconnect()
                    continuation.resume(throwing: SFTPError.connectionFailed(String(localized: "Could not open SFTP channel")))
                    return
                }
                self.session = session
                self.sftp = sftp
                continuation.resume()
            }
        }
    }

    func listFiles(at path: String) async throws -> [RemoteFileItem] {
        let directory = RemoteFileItem.normalized(path: path)
        return try await withCheckedThrowingContinuation { continuation in
            sftpQueue.async { [weak self] in
                guard let self, let sftp = self.sftp, sftp.isConnected else {
                    continuation.resume(throwing: SFTPError.notConnected)
                    return
                }
                guard let files = sftp.contentsOfDirectory(atPath: directory) else {
                    let detail = self.session?.lastError?.localizedDescription ?? directory
                    continuation.resume(throwing: SFTPError.operationFailed(detail))
                    return
                }
                let items = files.compactMap { file -> RemoteFileItem? in
                    guard file.filename != ".", file.filename != ".." else { return nil }
                    return RemoteFileItem(
                        name: file.filename,
                        path: RemoteFileItem.join(directory: directory, name: file.filename),
                        isDirectory: file.isDirectory,
                        size: file.fileSize?.int64Value ?? 0,
                        modificationDate: file.modificationDate
                    )
                }
                continuation.resume(returning: RemoteFileItem.sortedForDisplay(items))
            }
        }
    }

    func download(at path: String) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            sftpQueue.async { [weak self] in
                guard let self, let sftp = self.sftp, sftp.isConnected else {
                    continuation.resume(throwing: SFTPError.notConnected)
                    return
                }
                guard let data = sftp.contents(atPath: path) else {
                    let detail = self.session?.lastError?.localizedDescription ?? path
                    continuation.resume(throwing: SFTPError.operationFailed(detail))
                    return
                }
                continuation.resume(returning: data)
            }
        }
    }

    func upload(_ data: Data, to path: String) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            sftpQueue.async { [weak self] in
                guard let self, let sftp = self.sftp, sftp.isConnected else {
                    continuation.resume(throwing: SFTPError.notConnected)
                    return
                }
                guard sftp.writeContents(data, toFileAtPath: path) else {
                    let detail = self.session?.lastError?.localizedDescription ?? path
                    continuation.resume(throwing: SFTPError.operationFailed(detail))
                    return
                }
                continuation.resume()
            }
        }
    }

    func createDirectory(at path: String) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            sftpQueue.async { [weak self] in
                guard let self, let sftp = self.sftp, sftp.isConnected else {
                    continuation.resume(throwing: SFTPError.notConnected)
                    return
                }
                guard sftp.createDirectory(atPath: path) else {
                    let detail = self.session?.lastError?.localizedDescription ?? path
                    continuation.resume(throwing: SFTPError.operationFailed(detail))
                    return
                }
                continuation.resume()
            }
        }
    }

    func disconnect() async {
        await withCheckedContinuation { continuation in
            sftpQueue.async { [weak self] in
                self?.sftp?.disconnect()
                self?.session?.disconnect()
                self?.sftp = nil
                self?.session = nil
                continuation.resume()
            }
        }
    }
}

extension SFTPService: NMSSHSessionDelegate {
    func session(_ session: NMSSHSession, shouldConnectToHostWithFingerprint fingerprint: String) -> Bool {
        guard let params else { return false }
        let key = "\(params.host):\(params.port)"
        metadataLock.lock()
        let known = _knownFingerprints[key]
        metadataLock.unlock()

        if let known {
            if known == fingerprint { return true }
            let decision = HostKeyDecision.changed(host: params.host, port: params.port, previous: known, current: fingerprint)
            pendingHostKey = decision
            DispatchQueue.main.async { [weak self] in self?.onHostKeyDecision?(decision) }
            return false
        }

        let decision = HostKeyDecision.newHost(host: params.host, port: params.port, fingerprint: fingerprint)
        pendingHostKey = decision
        DispatchQueue.main.async { [weak self] in self?.onHostKeyDecision?(decision) }
        return false
    }
}
