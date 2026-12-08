import XCTest
@testable import nexus_shell

final class TemporaryPrivateKeyFileTests: XCTestCase {
    /// 正常路径：闭包拿到可用路径，内容为写入的数据，权限为 0600。
    func testWithKeyDataSets0600AndReturns() async throws {
        let payload = Data("ssh-private-key".utf8)
        var observedPath = ""
        let result = try await TemporaryPrivateKeyFile.withKeyData(payload, prefix: "unit_ok") { path in
            observedPath = path
            let attrs = try FileManager.default.attributesOfItem(atPath: path)
            XCTAssertEqual(attrs[.posixPermissions] as? NSNumber, NSNumber(value: 0o600))
            let readBack = try Data(contentsOf: URL(fileURLWithPath: path))
            XCTAssertEqual(readBack, payload)
            return 42
        }
        XCTAssertEqual(result, 42)
        XCTAssertFalse(FileManager.default.fileExists(atPath: observedPath), "闭包返回后临时文件应被删除")
    }

    /// 抛错路径：闭包抛错后文件依然被删除。
    func testWithKeyDataRemovesFileOnThrow() async {
        enum Boom: Error { case expected }
        var observedPath = ""
        XCTAssertThrowsError(
            try await TemporaryPrivateKeyFile.withKeyData(Data("key".utf8), prefix: "unit_err") { path in
                observedPath = path
                XCTAssertTrue(FileManager.default.fileExists(atPath: path))
                throw Boom.expected
            }
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: observedPath), "抛错退出后临时文件应被删除")
    }

    /// 手动 create + cleanup 组合同样保证 0600 与清理。
    func testCreateAndCleanup() throws {
        let path = try TemporaryPrivateKeyFile.create(Data("manual".utf8), prefix: "unit_manual")
        defer { TemporaryPrivateKeyFile.cleanup(path: path) }
        let attrs = try FileManager.default.attributesOfItem(atPath: path)
        XCTAssertEqual(attrs[.posixPermissions] as? NSNumber, NSNumber(value: 0o600))
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: path)), Data("manual".utf8))
        TemporaryPrivateKeyFile.cleanup(path: path)
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
    }
}
