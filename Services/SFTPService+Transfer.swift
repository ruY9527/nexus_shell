import Foundation
import Citadel
import NIOCore

/// 本地大文件分块读取器：用锁保护 FileHandle，避免把整个文件载入内存。
private final class LocalFileChunkReader: @unchecked Sendable {
    private let lock = NSLock()
    private let handle: FileHandle

    init(url: URL) throws { handle = try FileHandle(forReadingFrom: url) }

    var totalBytes: Int {
        lock.lock()
        defer { lock.unlock() }
        guard let original = try? handle.offset(),
              let end = try? handle.seekToEnd(),
              let _ = try? handle.seek(toOffset: original) else { return 0 }
        return Int(min(end, UInt64(Int.max)))
    }

    func readChunk(at offset: Int, length: Int) throws -> Data {
        lock.lock()
        defer { lock.unlock() }
        try handle.seek(toOffset: UInt64(offset))
        return try handle.read(upToCount: length) ?? Data()
    }

    func close() {
        lock.lock()
        defer { lock.unlock() }
        try? handle.close()
    }
}
extension SFTPService {
    // MARK: - 分块传输

    /// 分块下载并回调 0...1 进度；取消时抛出 `SFTPError.transferCancelled`。
    func download(
        at path: String,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> Data {
        let resolvedPath = try await resolveRemotePath(path)
        guard let sftp = sftpClient else { throw SFTPError.notConnected }

        do {
            return try await sftp.withFile(filePath: resolvedPath, flags: .read) { file in
                let attributes = try await file.readAttributes()
                let total = attributes.size ?? 0
                var result = Data()
                var offset: UInt64 = 0
                while true {
                    try Task.checkCancellation()
                    let buffer = try await file.read(from: offset, length: UInt32(Self.chunkSize))
                    if buffer.readableBytes == 0 { break }
                    result.append(contentsOf: buffer.readableBytesView)
                    offset += UInt64(buffer.readableBytes)
                    if total > 0 {
                        progress?(min(1, Double(offset) / Double(total)))
                    }
                }
                progress?(1)
                return result
            }
        } catch {
            throw Self.mapTransferError(error)
        }
    }

    /// 兼容原有整块 Data 上传入口，内部仍按块写入。
    func upload(
        _ data: Data,
        to path: String,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws {
        try await uploadChunks(totalBytes: data.count, to: path, progress: progress) { offset, length in
            data.subdata(in: offset..<min(offset + length, data.count))
        }
    }

    /// 从本地 URL 分块流式上传，避免大文件整体进入内存。
    func upload(
        from localURL: URL,
        to path: String,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws {
        let accessing = localURL.startAccessingSecurityScopedResource()
        defer { if accessing { localURL.stopAccessingSecurityScopedResource() } }

        let reader = try LocalFileChunkReader(url: localURL)
        defer { reader.close() }
        let total = reader.totalBytes
        try await uploadChunks(totalBytes: total, to: path, progress: progress) { offset, length in
            try reader.readChunk(at: offset, length: length)
        }
    }

    private func uploadChunks(
        totalBytes: Int,
        to path: String,
        progress: (@Sendable (Double) -> Void)?,
        chunkProvider: @Sendable (Int, Int) throws -> Data
    ) async throws {
        let resolvedPath = try await resolveRemotePath(path)
        guard let sftp = sftpClient else { throw SFTPError.notConnected }

        do {
            try await sftp.withFile(filePath: resolvedPath, flags: [.write, .create, .truncate]) { file in
                var offset = 0
                while offset < totalBytes {
                    try Task.checkCancellation()
                    let chunk = try chunkProvider(offset, Self.chunkSize)
                    if chunk.isEmpty { break }
                    var buffer = ByteBufferAllocator().buffer(capacity: chunk.count)
                    buffer.writeBytes(chunk)
                    try await file.write(buffer, at: UInt64(offset))
                    offset += chunk.count
                    progress?(min(1, Double(offset) / Double(max(totalBytes, 1))))
                }
                progress?(1)
            }
        } catch {
            throw Self.mapTransferError(error)
        }
    }

    private static func mapTransferError(_ error: Error) -> Error {
        if error is CancellationError { return SFTPError.transferCancelled }
        if error is SFTPError { return error }
        return SFTPError.operationFailed(error.localizedDescription)
    }
}
