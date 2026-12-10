import XCTest
@testable import nexus_shell

/// 片段参数模板解析测试：解析、去重、渲染与错误容忍。
final class SnippetTemplateParserTests: XCTestCase {

    func testPlainTextIsSingleLiteral() {
        let segments = SnippetTemplateParser.parse("uname -a")
        XCTAssertEqual(segments, [.literal("uname -a")])
        XCTAssertFalse(SnippetTemplateParser.isTemplate("uname -a"))
        XCTAssertTrue(SnippetTemplateParser.parameters(in: "uname -a").isEmpty)
    }

    func testPlaceholderWithDefault() {
        let template = "tail -n 50 {{path:/var/log/syslog}}"
        XCTAssertTrue(SnippetTemplateParser.isTemplate(template))
        let parameters = SnippetTemplateParser.parameters(in: template)
        XCTAssertEqual(parameters, [
            SnippetTemplateParser.Parameter(name: "path", defaultValue: "/var/log/syslog")
        ])
        XCTAssertEqual(segments(template), [
            .literal("tail -n 50 "),
            .placeholder(SnippetTemplateParser.Parameter(name: "path", defaultValue: "/var/log/syslog"))
        ])
    }

    func testPlaceholderWithoutDefault() {
        let parameters = SnippetTemplateParser.parameters(in: "kill -9 {{pid}}")
        XCTAssertEqual(parameters, [SnippetTemplateParser.Parameter(name: "pid", defaultValue: nil)])
        XCTAssertFalse(parameters[0].isOptional)
    }

    func testDuplicateParametersKeepFirstDefault() {
        let template = "{{host:localhost}} and {{host:other}}"
        let parameters = SnippetTemplateParser.parameters(in: template)
        XCTAssertEqual(parameters.count, 1)
        XCTAssertEqual(parameters[0].defaultValue, "localhost")
    }

    func testMultipleParametersKeepOrder() {
        let template = "scp {{file:/tmp/a}} {{user:root}}@{{host}}"
        XCTAssertEqual(SnippetTemplateParser.parameters(in: template).map(\.name), ["file", "user", "host"])
    }

    func testWhitespaceInsideBracesIsTrimmed() {
        let parameters = SnippetTemplateParser.parameters(in: "echo {{  name  :  value  }}")
        XCTAssertEqual(parameters, [SnippetTemplateParser.Parameter(name: "name", defaultValue: "value")])
    }

    func testDefaultValueKeepsColons() {
        let parameters = SnippetTemplateParser.parameters(in: "date {{at:12:30}}")
        XCTAssertEqual(parameters.first?.defaultValue, "12:30")
    }

    func testEmptyDefaultMeansRequired() throws {
        let parameters = SnippetTemplateParser.parameters(in: "echo {{name:}}")
        XCTAssertEqual(parameters.first?.defaultValue, "")
        XCTAssertFalse(try XCTUnwrap(parameters.first).isOptional)
    }

    func testMalformedPlaceholdersStayLiteral() {
        // 未闭合
        XCTAssertEqual(segments("echo {{name"), [.literal("echo {{name")])
        // 空名称
        XCTAssertEqual(segments("echo {{}}"), [.literal("echo {{}}")])
        // 名称含非法字符（空格分隔的两个词）
        XCTAssertEqual(segments("echo {{a b}}"), [.literal("echo {{a b}}")])
        // 单个花括号不受影响
        XCTAssertEqual(segments("awk '{print $1}'"), [.literal("awk '{print $1}'")])
    }

    func testRenderPrefersUserValueThenDefault() {
        let template = "tail -n 50 {{path:/var/log/syslog}}"
        XCTAssertEqual(
            SnippetTemplateParser.render(template, values: [:]),
            "tail -n 50 /var/log/syslog"
        )
        XCTAssertEqual(
            SnippetTemplateParser.render(template, values: ["path": "/var/log/nginx/error.log"]),
            "tail -n 50 /var/log/nginx/error.log"
        )
        // 空输入回退到默认值
        XCTAssertEqual(
            SnippetTemplateParser.render(template, values: ["path": ""]),
            "tail -n 50 /var/log/syslog"
        )
    }

    func testRenderWithoutDefaultDropsEmptyValue() {
        XCTAssertEqual(SnippetTemplateParser.render("kill {{pid}}", values: [:]), "kill ")
    }

    func testMissingParameters() {
        let template = "scp {{file:/tmp/a}} {{user}}@{{host}}"
        XCTAssertEqual(
            SnippetTemplateParser.missingParameters(in: template, values: [:]).map(\.name),
            ["user", "host"]
        )
        XCTAssertTrue(
            SnippetTemplateParser.missingParameters(in: template, values: ["user": "root", "host": "db"]).isEmpty
        )
        XCTAssertEqual(
            SnippetTemplateParser.missingParameters(in: template, values: ["user": "   "]).map(\.name),
            ["user", "host"]
        )
    }

    func testUnicodeAndPunctuationInLiteral() {
        let template = "echo '部署完成' && uptime"
        XCTAssertEqual(SnippetTemplateParser.render(template, values: [:]), template)
    }

    // MARK: - 辅助

    private func segments(_ template: String) -> [SnippetTemplateParser.Segment] {
        SnippetTemplateParser.parse(template)
    }
}
