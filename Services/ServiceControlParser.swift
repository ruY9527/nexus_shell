import Foundation

/// Docker 与 systemd 状态采集、解析与防注入命令构造（纯函数，100% 可单测）。
enum ServiceControlParser {
    static let markerDocker = "@@NX_DOCKER"
    static let markerDockerUnavailable = "@@NX_DOCKER_UNAVAILABLE"
    static let markerSystemd = "@@NX_SYSTEMD"
    static let markerSystemdUnavailable = "@@NX_SYSTEMD_UNAVAILABLE"

    static let minLogLines = 20
    static let maxLogLines = 500
    static let defaultLogLines = 120

    /// 单次只读探测命令：分别检测 docker / systemctl 是否可用并输出制表符/空白分隔列表。
    static let snapshotCommand: String = """
    echo "\(markerDocker)"
    if command -v docker >/dev/null 2>&1; then
      docker ps -a --format '{{.ID}}\t{{.Names}}\t{{.Image}}\t{{.State}}\t{{.Status}}\t{{.Ports}}' 2>/dev/null || echo "\(markerDockerUnavailable)"
    else
      echo "\(markerDockerUnavailable)"
    fi
    echo "\(markerSystemd)"
    if command -v systemctl >/dev/null 2>&1; then
      systemctl list-units --type=service --all --no-pager --no-legend 2>/dev/null | head -n 150 || echo "\(markerSystemdUnavailable)"
    else
      echo "\(markerSystemdUnavailable)"
    fi
    """

    // MARK: - 严格防注入标识符校验

    /// 允许 Docker 容器 ID/名称：仅限 ASCII 字母数字与 `._-`，禁止以 `-` 开头（防选项注入）。
    static func isValidDockerID(_ identifier: String) -> Bool {
        guard !identifier.isEmpty, identifier.count <= 128, !identifier.hasPrefix("-") else { return false }
        return identifier.unicodeScalars.allSatisfy { scalar in
            let v = scalar.value
            return (v >= 48 && v <= 57) || (v >= 65 && v <= 90) || (v >= 97 && v <= 122) || v == 46 || v == 95 || v == 45
        }
    }

    /// 允许 systemd unit 名称：仅限 ASCII 字母数字与 `@._:-`，禁止以 `-` 开头（防选项注入）。
    static func isValidSystemdUnit(_ name: String) -> Bool {
        guard !name.isEmpty, name.count <= 128, !name.hasPrefix("-") else { return false }
        return name.unicodeScalars.allSatisfy { scalar in
            let v = scalar.value
            return (v >= 48 && v <= 57) || (v >= 65 && v <= 90) || (v >= 97 && v <= 122)
                || v == 64 || v == 46 || v == 95 || v == 58 || v == 45
        }
    }

    // MARK: - 受控命令构造

    static func dockerActionCommand(id: String, action: ServiceControlAction) throws -> String {
        guard isValidDockerID(id) else { throw ServiceControlError.invalidTargetIdentifier(id) }
        return "docker \(action.rawValue) \(id)"
    }

    static func dockerLogsCommand(id: String, tail: Int = defaultLogLines) throws -> String {
        guard isValidDockerID(id) else { throw ServiceControlError.invalidTargetIdentifier(id) }
        let clamped = min(max(tail, minLogLines), maxLogLines)
        return "docker logs --tail \(clamped) \(id) 2>&1"
    }

    static func systemdActionCommand(unit: String, action: ServiceControlAction) throws -> String {
        guard isValidSystemdUnit(unit) else { throw ServiceControlError.invalidTargetIdentifier(unit) }
        return "systemctl \(action.rawValue) \(unit)"
    }

    static func systemdLogsCommand(unit: String, tail: Int = defaultLogLines) throws -> String {
        guard isValidSystemdUnit(unit) else { throw ServiceControlError.invalidTargetIdentifier(unit) }
        let clamped = min(max(tail, minLogLines), maxLogLines)
        return "journalctl -u \(unit) -n \(clamped) --no-pager 2>&1"
    }

    // MARK: - 输出解析

    static func parseSnapshot(_ output: String, capturedAt: Date = Date()) -> ServiceControlSnapshot {
        var dockerLines: [String] = []
        var systemdLines: [String] = []
        var section: ServiceControlTab?
        var dockerAvailable = true
        var systemdAvailable = true

        for raw in output.components(separatedBy: .newlines) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed == markerDocker { section = .docker; continue }
            if trimmed == markerSystemd { section = .systemd; continue }
            guard !trimmed.isEmpty, let current = section else { continue }
            switch current {
            case .docker:
                if trimmed == markerDockerUnavailable { dockerAvailable = false }
                else { dockerLines.append(raw) }
            case .systemd:
                if trimmed == markerSystemdUnavailable { systemdAvailable = false }
                else { systemdLines.append(trimmed) }
            }
        }

        return ServiceControlSnapshot(
            capturedAt: capturedAt,
            dockerAvailable: dockerAvailable,
            systemdAvailable: systemdAvailable,
            containers: dockerAvailable ? parseDockerContainers(lines: dockerLines) : [],
            units: systemdAvailable ? parseSystemdUnits(lines: systemdLines) : []
        )
    }

    static func parseDockerContainers(lines: [String]) -> [DockerContainerItem] {
        var items: [DockerContainerItem] = []
        for raw in lines {
            let cols = raw.components(separatedBy: "\t").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            guard cols.count >= 5, !cols[0].isEmpty, !cols[1].isEmpty else { continue }
            items.append(DockerContainerItem(
                id: cols[0],
                name: cols[1],
                image: cols[2],
                state: cols[3],
                status: cols[4],
                ports: cols.count >= 6 ? cols[5] : ""
            ))
        }
        return items.sorted {
            if $0.isRunning != $1.isRunning { return $0.isRunning }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    static func parseSystemdUnits(lines: [String]) -> [SystemdUnitItem] {
        var items: [SystemdUnitItem] = []
        for raw in lines {
            // systemctl 输出有时在异常行前带 bullet "●" 或 "*"
            let cleaned = raw.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "●*")))
            let fields = cleaned.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard fields.count >= 4 else { continue }
            let name = fields[0]
            guard name.hasSuffix(".service") else { continue }
            let description = fields.count > 4 ? fields.dropFirst(4).joined(separator: " ") : ""
            items.append(SystemdUnitItem(
                name: name,
                loadState: fields[1],
                activeState: fields[2],
                subState: fields[3],
                description: description
            ))
        }
        return items.sorted {
            if $0.isFailed != $1.isFailed { return $0.isFailed }
            if $0.isActive != $1.isActive { return $0.isActive }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }
}
