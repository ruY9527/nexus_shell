import Foundation

struct BatchCommandTarget: Sendable, Identifiable {
    let id: UUID
    let name: String
    let connection: SSHConnectionTarget
    let authMethod: Server.AuthMethod
    let password: String?
    let privateKeyPath: String?
    let passphrase: String?
    let knownFingerprints: [String: String]
}

struct BatchCommandResult: Sendable, Identifiable {
    let id: UUID
    let serverName: String
    let output: String
    let error: String?
    let duration: TimeInterval
    var succeeded: Bool { error == nil }
}

enum BatchCommandService {
    static let maximumConcurrency = 5

    static func run(targets: [BatchCommandTarget], command: String) async -> [BatchCommandResult] {
        await mapConcurrently(values: targets, maximum: maximumConcurrency) { target in
            let started = Date()
            let service = SSHService()
            // Dictionary keys use the same host:port format as SSHService's TOFU baseline.
            let entries = target.knownFingerprints.compactMap { key, fingerprint -> (host: String, port: Int, fingerprint: String)? in
                let separator = key.lastIndex(of: ":")
                guard let separator, let port = Int(key[key.index(after: separator)...]) else { return nil }
                return (String(key[..<separator]), port, fingerprint)
            }
            service.configureKnownHosts(entries)
            do {
                try await service.connect(to: target.connection, password: target.password,
                                          privateKeyPath: target.privateKeyPath, passphrase: target.passphrase)
                let output = try await service.execute(command)
                service.disconnect()
                return BatchCommandResult(id: target.id, serverName: target.name, output: output,
                                          error: nil, duration: Date().timeIntervalSince(started))
            } catch {
                service.disconnect()
                AppLogger.ssh.error("Batch command failed for \(target.name, privacy: .public): \(error.localizedDescription, privacy: .public)")
                return BatchCommandResult(id: target.id, serverName: target.name, output: "",
                                          error: error.localizedDescription, duration: Date().timeIntervalSince(started))
            }
        }
    }

    /// 固定 worker 池：任意时刻最多 maximum 个 operation，结果保持输入顺序。
    static func mapConcurrently<T: Sendable, R: Sendable>(
        values: [T], maximum: Int = maximumConcurrency,
        operation: @escaping @Sendable (T) async -> R
    ) async -> [R] {
        guard !values.isEmpty else { return [] }
        let limit = max(1, min(maximum, maximumConcurrency))
        let indexed = Array(values.enumerated())
        return await withTaskGroup(of: (Int, R).self, returning: [R].self) { group in
            var nextIndex = 0
            while nextIndex < min(limit, indexed.count) {
                let item = indexed[nextIndex]
                group.addTask { (item.offset, await operation(item.element)) }
                nextIndex += 1
            }
            var results: [(Int, R)] = []
            while let result = await group.next() {
                results.append(result)
                if nextIndex < indexed.count {
                    let item = indexed[nextIndex]
                    group.addTask { (item.offset, await operation(item.element)) }
                    nextIndex += 1
                }
            }
            return results.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }
}
