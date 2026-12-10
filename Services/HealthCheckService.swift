import Foundation

enum HealthCheckError: LocalizedError, Equatable {
    case timeout

    var errorDescription: String? {
        switch self {
        case .timeout:
            return String(localized: "Health check timed out", comment: "Health check timeout error")
        }
    }
}

/// 服务器健康巡检服务：固定并发工作池 + 单次 `execute`，绝不把 `@Model` 传入并发任务。
///
/// 安全约束：与正式终端一致，连接必须经过完整 TOFU 校验；私钥临时文件统一由
/// `TemporaryPrivateKeyFile` 创建与清理（在 ViewModel 侧完成，服务只接收路径）。
enum HealthCheckService {
    /// 与批量命令相同的并发上限，避免同时建立过多 SSH 连接。
    static let maximumConcurrency = 5
    static let exitMarker = "@@NX_EXIT:"

    struct Target: Sendable, Identifiable {
        /// 服务器 UUID
        let id: UUID
        let name: String
        let connection: SSHConnectionTarget
        let password: String?
        let privateKeyPath: String?
        let passphrase: String?
        let knownFingerprints: [String: String]
        let rules: [HealthCheckRule.Snapshot]
        /// 跳板机链路（若有），每一跳均执行完整 TOFU 校验。
        let jumps: [SSHJumpTarget]
    }

    struct RuleVerdict: Sendable, Equatable {
        let passed: Bool
        let detail: String
    }

    struct ExitSplit: Sendable, Equatable {
        let exitCode: Int?
        let output: String
    }

    // MARK: - 巡检

    static func run(targets: [Target]) async -> [HealthCheckResult] {
        let limit = min(maximumConcurrency, BatchCommandService.maximumConcurrency)
        return await BatchCommandService.mapConcurrently(values: targets, maximum: limit) { target in
            await inspect(target)
        }
    }

    static func inspect(_ target: Target) async -> HealthCheckResult {
        guard !Task.isCancelled else {
            return .unreachable(
                id: target.id,
                serverName: target.name,
                message: String(localized: "Cancelled", comment: "Health check cancelled")
            )
        }

        let service = SSHService()
        // 与 BatchCommandService 相同的 "host:port" 指纹键格式
        let entries = target.knownFingerprints.compactMap { key, fingerprint -> (host: String, port: Int, fingerprint: String)? in
            let separator = key.lastIndex(of: ":")
            guard let separator, let port = Int(key[key.index(after: separator)...]) else { return nil }
            return (String(key[..<separator]), port, fingerprint)
        }
        service.configureKnownHosts(entries)

        let started = Date()
        do {
            try await service.connect(
                to: target.connection,
                jumps: target.jumps,
                password: target.password,
                privateKeyPath: target.privateKeyPath,
                passphrase: target.passphrase
            )
        } catch {
            let decision = service.lastHostKeyDecision
            service.disconnect()
            AppLogger.health.error("Health check connect failed for \(target.name, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return .unreachable(
                id: target.id,
                serverName: target.name,
                message: error.localizedDescription,
                pendingHostKey: decision
            )
        }

        do {
            let output = try await service.execute(HealthCheckMetrics.snapshotCommand)
            let latency = max(Int(Date().timeIntervalSince(started) * 1000), 0)
            let snapshot = HealthCheckMetrics.parseSnapshot(output)

            var outcomes: [HealthCheckRuleOutcome] = []
            for rule in target.rules {
                if Task.isCancelled { break }
                outcomes.append(await evaluate(rule, using: service))
            }
            service.disconnect()

            return HealthCheckResult(
                id: target.id,
                serverName: target.name,
                checkedAt: Date(),
                latencyMilliseconds: latency,
                metrics: HealthCheckMetrics.buildMetrics(snapshot: snapshot, latencyMilliseconds: latency),
                ruleOutcomes: outcomes,
                errorMessage: nil,
                pendingHostKey: nil
            )
        } catch {
            service.disconnect()
            AppLogger.health.error("Health check metrics failed for \(target.name, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return .unreachable(
                id: target.id,
                serverName: target.name,
                message: error.localizedDescription
            )
        }
    }

    // MARK: - 自定义规则

    static func evaluate(_ rule: HealthCheckRule.Snapshot, using service: SSHService) async -> HealthCheckRuleOutcome {
        let began = Date()
        do {
            let raw = try await withHealthCheckTimeout(rule.timeoutSeconds) {
                try await service.execute(wrap(rule.command))
            }
            let split = splitExit(raw)
            let verdict = judge(rule, exitCode: split.exitCode, output: split.output)
            return HealthCheckRuleOutcome(
                id: rule.id,
                name: rule.name,
                command: rule.command,
                passed: verdict.passed,
                detail: verdict.detail,
                duration: Date().timeIntervalSince(began),
                output: split.output
            )
        } catch {
            return HealthCheckRuleOutcome(
                id: rule.id,
                name: rule.name,
                command: rule.command,
                passed: false,
                detail: error.localizedDescription,
                duration: Date().timeIntervalSince(began),
                output: ""
            )
        }
    }

    /// 用花括号分组执行，随后原样回显真实退出码，避免依赖客户端对非零退出的处理差异。
    static func wrap(_ command: String) -> String {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        // 已以 ; & | 结尾时不再追加分号，避免生成 "&&;" 之类的非法语法
        let needsTerminator = !(trimmed.hasSuffix(";") || trimmed.hasSuffix("&") || trimmed.hasSuffix("|"))
        let body = needsTerminator ? "\(trimmed);" : trimmed
        return "{ \(body) } 2>&1; echo \"\(exitMarker)$?\""
    }

    static func splitExit(_ output: String) -> ExitSplit {
        var exitCode: Int?
        var kept: [String] = []
        for line in output.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix(exitMarker) {
                exitCode = Int(trimmed.dropFirst(exitMarker.count))
            } else {
                kept.append(line)
            }
        }
        return ExitSplit(exitCode: exitCode, output: kept.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// 纯判定函数：退出码 / 包含关键字 / 正则匹配。
    static func judge(_ rule: HealthCheckRule.Snapshot, exitCode: Int?, output: String) -> RuleVerdict {
        switch rule.kind {
        case .exitCode:
            let expected = Int(rule.expectedValue.trimmingCharacters(in: .whitespaces)) ?? 0
            guard let exitCode else {
                return RuleVerdict(passed: false, detail: String(localized: "Exit code unavailable", comment: "Health rule detail"))
            }
            let passed = exitCode == expected
            return RuleVerdict(
                passed: passed,
                detail: String(
                    localized: "Exit code \(exitCode) (expected \(expected))",
                    comment: "Health rule detail for exit code"
                )
            )
        case .outputContains:
            let needle = rule.expectedValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !needle.isEmpty else {
                return RuleVerdict(passed: false, detail: String(localized: "Missing keyword", comment: "Health rule detail"))
            }
            let passed = output.range(of: needle, options: .caseInsensitive) != nil
            return RuleVerdict(
                passed: passed,
                detail: passed
                    ? String(localized: "Output contains the expected keyword", comment: "Health rule detail")
                    : String(localized: "Output does not contain the expected keyword", comment: "Health rule detail")
            )
        case .outputMatchesRegex:
            let pattern = rule.expectedValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !pattern.isEmpty else {
                return RuleVerdict(passed: false, detail: String(localized: "Missing regular expression", comment: "Health rule detail"))
            }
            guard let regex = try? NSRegularExpression(pattern: pattern) else {
                return RuleVerdict(passed: false, detail: String(localized: "Invalid regular expression", comment: "Health rule detail"))
            }
            let range = NSRange(output.startIndex..<output.endIndex, in: output)
            let passed = regex.firstMatch(in: output, range: range) != nil
            return RuleVerdict(
                passed: passed,
                detail: passed
                    ? String(localized: "Output matches the pattern", comment: "Health rule detail")
                    : String(localized: "Output does not match the pattern", comment: "Health rule detail")
            )
        }
    }
}

/// 规则级软超时：命令超时后立即判失败，不再等待底层连接收尾。
private func withHealthCheckTimeout<T: Sendable>(
    _ seconds: Double,
    operation: @escaping @Sendable () async throws -> T
) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask { try await operation() }
        group.addTask {
            try await Task.sleep(nanoseconds: UInt64(max(seconds, 0.5) * 1_000_000_000))
            throw HealthCheckError.timeout
        }
        guard let result = try await group.next() else { throw HealthCheckError.timeout }
        group.cancelAll()
        return result
    }
}
