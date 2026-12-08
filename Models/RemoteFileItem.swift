import Foundation

struct RemoteFilePermissions: Equatable, Sendable {
    let rawValue: UInt32

    init(rawValue: UInt32) { self.rawValue = rawValue & 0o7777 }

    var octal: String { String(format: "%04o", rawValue) }

    var symbolic: String {
        let triples = [(rawValue >> 6) & 0o7, (rawValue >> 3) & 0o7, rawValue & 0o7]
        return triples.map { bits in
            [
                (bits & 0o4) != 0 ? "r" : "-",
                (bits & 0o2) != 0 ? "w" : "-",
                (bits & 0o1) != 0 ? "x" : "-"
            ].joined()
        }.joined()
    }

    /// 接受 `0644` / `755` 八进制，或 `rwxr-xr-x` / `-rwxr-xr-x` 符号形式。
    static func parse(_ value: String) -> UInt32? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, trimmed.count <= 4, trimmed.allSatisfy({ "01234567".contains($0) }),
           let octal = UInt32(trimmed, radix: 8) {
            return octal & 0o7777
        }

        let body = trimmed.count == 10 ? String(trimmed.dropFirst()) : trimmed
        guard body.count == 9 else { return nil }
        let bits: [UInt32] = [0o400, 0o200, 0o100, 0o040, 0o020, 0o010, 0o004, 0o002, 0o001]
        var result: UInt32 = 0
        for (index, character) in body.enumerated() {
            switch character {
            case "r": result |= bits[index]
            case "w": result |= bits[index]
            case "x", "s", "t": result |= bits[index]
            case "-": continue
            default: return nil
            }
        }
        return result
    }
}

struct RemoteFileItem: Identifiable, Equatable, Sendable {
    let name: String
    let path: String
    let isDirectory: Bool
    let size: Int64
    let modificationDate: Date?
    /// 可能在列表中未知，详情打开后再通过 `getPermissions` 补齐。
    let permissions: UInt32?

    init(
        name: String,
        path: String,
        isDirectory: Bool,
        size: Int64,
        modificationDate: Date?,
        permissions: UInt32? = nil
    ) {
        self.name = name
        self.path = path
        self.isDirectory = isDirectory
        self.size = size
        self.modificationDate = modificationDate
        self.permissions = permissions
    }

    var id: String { path }

    var permissionsDescription: String {
        guard let permissions else { return String(localized: "Unknown") }
        let value = RemoteFilePermissions(rawValue: permissions)
        return "\(value.octal) (\(value.symbolic))"
    }

    func with(permissions newPermissions: UInt32?) -> RemoteFileItem {
        RemoteFileItem(
            name: name, path: path, isDirectory: isDirectory,
            size: size, modificationDate: modificationDate, permissions: newPermissions
        )
    }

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
