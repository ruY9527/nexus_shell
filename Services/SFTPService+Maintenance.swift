import Foundation
import Citadel
import NIOCore

extension SFTPService {
    // MARK: - 文件维护

    func deleteFile(at path: String) async throws {
        let resolvedPath = try await resolveRemotePath(path)
        guard let sftp = sftpClient else { throw SFTPError.notConnected }
        do { try await sftp.remove(at: resolvedPath) }
        catch { throw SFTPError.operationFailed(error.localizedDescription) }
    }

    func deleteDirectory(at path: String) async throws {
        let resolvedPath = try await resolveRemotePath(path)
        guard let sftp = sftpClient else { throw SFTPError.notConnected }
        let entries = try await sftp.listDirectory(atPath: resolvedPath)
        let hasChildren = entries.contains { message in
            message.components.contains { $0.filename != "." && $0.filename != ".." }
        }
        guard !hasChildren else {
            throw SFTPError.operationFailed(String(localized: "Directory is not empty"))
        }
        do { try await sftp.rmdir(at: resolvedPath) }
        catch { throw SFTPError.operationFailed(error.localizedDescription) }
    }

    func rename(from oldPath: String, to newPath: String) async throws {
        let source = try await resolveRemotePath(oldPath)
        let destination = try await resolveRemotePath(newPath)
        guard source != destination else {
            throw SFTPError.operationFailed(String(localized: "Source and destination are the same"))
        }
        guard let sftp = sftpClient else { throw SFTPError.notConnected }
        do { try await sftp.rename(at: source, to: destination) }
        catch { throw SFTPError.operationFailed(error.localizedDescription) }
    }

    func getPermissions(at path: String) async throws -> UInt32? {
        let resolvedPath = try await resolveRemotePath(path)
        guard let sftp = sftpClient else { throw SFTPError.notConnected }
        do {
            return try await sftp.getAttributes(at: resolvedPath).permissions.map { $0 & 0o7777 }
        } catch {
            throw SFTPError.operationFailed(error.localizedDescription)
        }
    }

    func setPermissions(at path: String, permissions: UInt32) async throws {
        let resolvedPath = try await resolveRemotePath(path)
        guard let sftp = sftpClient else { throw SFTPError.notConnected }
        var attributes = SFTPFileAttributes()
        attributes.permissions = permissions & 0o7777
        do { try await sftp.setAttributes(at: resolvedPath, to: attributes) }
        catch { throw SFTPError.operationFailed(error.localizedDescription) }
    }

    // MARK: - 轻量文本读写

    func readTextFile(at path: String) async throws -> String {
        let resolvedPath = try await resolveRemotePath(path)
        guard let sftp = sftpClient else { throw SFTPError.notConnected }
        let attributes = try await sftp.getAttributes(at: resolvedPath)
        let size = attributes.size ?? 0
        guard size <= UInt64(Self.maximumTextSize) else {
            throw SFTPError.fileTooLarge(limit: Self.maximumTextSize, actual: Int(min(size, UInt64(Int.max))))
        }
        let data = try await download(at: resolvedPath)
        guard let text = String(data: data, encoding: .utf8) else {
            throw SFTPError.invalidTextContent
        }
        return text
    }

    func writeTextFile(_ text: String, at path: String) async throws {
        let data = Data(text.utf8)
        guard data.count <= Self.maximumTextSize else {
            throw SFTPError.fileTooLarge(limit: Self.maximumTextSize, actual: data.count)
        }
        try await upload(data, to: path)
    }
}
