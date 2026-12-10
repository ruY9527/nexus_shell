import Foundation

/// 片段（Snippet）参数模板解析器。
///
/// 语法：`{{name}}` 或 `{{name:default}}`，例如
/// `tail -n 50 {{path:/var/log/syslog}}` → 参数 `path`，默认值 `/var/log/syslog`。
///
/// 全部为纯函数，便于单元测试；解析失败（未闭合、空名称、名称含非法字符）时
/// 该段退化为普通文本，绝不抛出、绝不吞字符。
enum SnippetTemplateParser {
    static let openToken = "{{"
    static let closeToken = "}}"

    /// 一个可填参数。同名参数只保留首次出现的默认值（后续默认值忽略，避免歧义）。
    struct Parameter: Identifiable, Equatable, Sendable {
        let name: String
        let defaultValue: String?
        var id: String { name }
        /// 是否可以留空执行：有默认值即视为可留空。
        var isOptional: Bool {
            if let defaultValue { return !defaultValue.isEmpty }
            return false
        }
    }

    /// 模板片段：文本或占位符，按原顺序拼接即为渲染结果。
    enum Segment: Equatable, Sendable {
        case literal(String)
        case placeholder(Parameter)
    }

    // MARK: - 解析

    /// 把模板拆成片段。未闭合的 `{{` 与非法占位符都当作普通文本。
    static func parse(_ template: String) -> [Segment] {
        guard template.contains(openToken) else {
            return template.isEmpty ? [] : [.literal(template)]
        }

        var segments: [Segment] = []
        var literal = ""
        var index = template.startIndex

        while index < template.endIndex {
            if template[index...].hasPrefix(openToken),
               let closeRange = template.range(of: closeToken, range: index..<template.endIndex) {
                let innerStart = template.index(index, offsetBy: openToken.count)
                if let parameter = makeParameter(from: String(template[innerStart..<closeRange.lowerBound])) {
                    if !literal.isEmpty {
                        segments.append(.literal(literal))
                        literal = ""
                    }
                    segments.append(.placeholder(parameter))
                    index = closeRange.upperBound
                    continue
                }
            }
            literal.append(template[index])
            index = template.index(after: index)
        }

        if !literal.isEmpty { segments.append(.literal(literal)) }
        return segments
    }

    /// 去重后的参数列表，顺序以首次出现为准（UI 按此顺序排布输入框）。
    static func parameters(in template: String) -> [Parameter] {
        var seen: Set<String> = []
        var result: [Parameter] = []
        for case .placeholder(let parameter) in parse(template) where !seen.contains(parameter.name) {
            seen.insert(parameter.name)
            result.append(parameter)
        }
        return result
    }

    /// 模板是否含有至少一个有效占位符（含占位符才需要弹参数面板）。
    static func isTemplate(_ template: String) -> Bool {
        !parameters(in: template).isEmpty
    }

    // MARK: - 渲染

    /// 渲染模板。取值优先级：用户输入（非空）> 默认值 > 空字符串。
    static func render(_ template: String, values: [String: String]) -> String {
        parse(template).reduce(into: "") { output, segment in
            switch segment {
            case .literal(let text):
                output += text
            case .placeholder(let parameter):
                if let value = values[parameter.name], !value.isEmpty {
                    output += value
                } else {
                    output += parameter.defaultValue ?? ""
                }
            }
        }
    }

    /// 仍需用户填写（既无输入也无可用默认值）的参数。
    static func missingParameters(in template: String, values: [String: String]) -> [Parameter] {
        parameters(in: template).filter { parameter in
            let value = values[parameter.name] ?? ""
            if !value.isEmpty { return false }
            return !parameter.isOptional
        }
    }

    // MARK: - 内部

    /// `{{ name : default }}` → Parameter。名称仅允许字母、数字、`_`、`-`、`.`。
    private static func makeParameter(from inner: String) -> Parameter? {
        let trimmed = inner.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let parts = trimmed.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        let name = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.allSatisfy(isAllowedNameCharacter) else { return nil }

        let defaultValue = parts.count > 1
            ? parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
            : nil
        return Parameter(name: name, defaultValue: defaultValue)
    }

    private static func isAllowedNameCharacter(_ character: Character) -> Bool {
        character.isLetter || character.isNumber || character == "_" || character == "-" || character == "."
    }
}
