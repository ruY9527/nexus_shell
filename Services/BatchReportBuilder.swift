import Foundation

/// 批量命令执行报告的生成与脱敏。
///
/// 脱敏目标：报告可能被分享或归档，绝不能带出密钥、口令类内容，
/// 也不写入服务器地址（用服务器名代替，避免泄露内网拓扑）。
enum BatchReportBuilder {

    /// 报告里被替换的敏感片段统一用该占位符。
    static let redactionPlaceholder = "[redacted]"

    // MARK: - 报告

    static func markdown(
        command: String,
        runAt: Date,
        results: [BatchCommandResult],
        dateFormatter: ISO8601DateFormatter = BatchReportBuilder.defaultDateFormatter
    ) -> String {
        let succeeded = results.filter(\.succeeded).count
        let failed = results.count - succeeded

        var lines: [String] = []
        lines.append("# \(String(localized: "Batch Command Report", comment: "Batch report title"))")
        lines.append("")
        lines.append("- \(String(localized: "Command", comment: "Batch report field")): `\(sanitize(command))`")
        lines.append("- \(String(localized: "Executed at", comment: "Batch report field")): \(dateFormatter.string(from: runAt))")
        lines.append("- \(String(localized: "Targets", comment: "Batch report field")): \(results.count) "
                     + "(\(succeeded) ok, \(failed) failed)")
        lines.append("- \(String(localized: "Host addresses are omitted; sensitive tokens are redacted.", comment: "Batch report redaction note"))")
        lines.append("")

        lines.append("## \(String(localized: "Summary", comment: "Batch report section"))")
        lines.append("")
        lines.append("| \(String(localized: "Server", comment: "Batch report column")) | \(String(localized: "Status", comment: "Batch report column")) | \(String(localized: "Duration", comment: "Batch report column")) |")
        lines.append("| --- | --- | --- |")
        for result in results {
            let status = result.succeeded
                ? String(localized: "OK", comment: "Batch report status")
                : String(localized: "Failed", comment: "Batch report status")
            lines.append("| \(escapeTableCell(result.serverName)) | \(status) | \(durationText(result.duration)) |")
        }
        lines.append("")

        lines.append("## \(String(localized: "Details", comment: "Batch report section"))")
        lines.append("")
        for result in results {
            let status = result.succeeded
                ? String(localized: "OK", comment: "Batch report status")
                : String(localized: "Failed", comment: "Batch report status")
            lines.append("### \(result.serverName) · \(status) · \(durationText(result.duration))")
            lines.append("")
            if let error = result.error, !error.isEmpty {
                lines.append("```")
                lines.append(sanitize(error))
                lines.append("```")
            } else {
                let output = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
                lines.append("```")
                lines.append(sanitize(output.isEmpty ? String(localized: "No output", comment: "Batch result empty output") : output))
                lines.append("```")
            }
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }

    static func durationText(_ duration: TimeInterval) -> String {
        String(format: "%.2fs", duration)
    }

    // MARK: - 脱敏

    private static let redactionRules: [(pattern: String, replacement: String)] = [
        // PEM 私钥 / 证书块整体抹除
        (#"-----BEGIN [A-Z ]+-----[\s\S]*?-----END [A-Z ]+-----"#, "[redacted private key]"),
        // Authorization: Bearer xxx —— 吞到行尾，避免残留 token 主体
        (#"(?i)(authorization\s*:\s*)[^\n]+"#, "$1[redacted]"),
        // --password=xxx / --token xxx / -p secret
        (#"(?i)(--?(?:password|passphrase|token|secret|api-key)\s*[= ]\s*)\S+"#, "$1[redacted]"),
        // password=xxx / PASSWORD: xxx
        (#"(?i)(\b(?:password|passwd|passphrase|secret|token)\b\s*[=:]\s*)\S+"#, "$1[redacted]")
    ]

    /// 对任意文本做敏感信息脱敏（幂等：已替换内容不会被再次匹配）。
    static func sanitize(_ text: String) -> String {
        var output = text
        for rule in redactionRules {
            guard let regex = try? NSRegularExpression(pattern: rule.pattern, options: [.dotMatchesLineSeparators]) else { continue }
            let range = NSRange(output.startIndex..<output.endIndex, in: output)
            output = regex.stringByReplacingMatches(
                in: output,
                options: [],
                range: range,
                withTemplate: rule.replacement
            )
        }
        return output
    }

    /// Markdown 表格单元格转义：竖线与换行会破坏表格结构。
    private static func escapeTableCell(_ text: String) -> String {
        text
            .replacingOccurrences(of: "|", with: "\\|")
            .replacingOccurrences(of: "\n", with: " ")
    }

    static let defaultDateFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()
}
