import XCTest
@testable import nexus_shell

final class RemoteFileItemTests: XCTestCase {
    func testPathNormalizationAndParent() {
        XCTAssertEqual(RemoteFileItem.normalized(path: "/var/www/../log/"), "/var/log")
        XCTAssertEqual(RemoteFileItem.normalized(path: ""), "/")
        XCTAssertEqual(RemoteFileItem.normalized(path: "~/logs/../tmp"), "~/tmp")
        XCTAssertEqual(RemoteFileItem.parent(of: "/var/log"), "/var")
        XCTAssertEqual(RemoteFileItem.parent(of: "/"), "/")
    }

    func testJoinHandlesRootAndTrailingSlash() {
        XCTAssertEqual(RemoteFileItem.join(directory: "/", name: "tmp"), "/tmp")
        XCTAssertEqual(RemoteFileItem.join(directory: "/home/user/", name: "notes.txt"), "/home/user/notes.txt")
    }

    func testNormalizedRejectsEmptySegmentsAndResolvesHome() {
        XCTAssertEqual(RemoteFileItem.normalized(path: "~/a/./b/../c"), "~/a/c")
        XCTAssertEqual(RemoteFileItem.normalized(path: "/../etc"), "/etc")
        XCTAssertEqual(RemoteFileItem.normalized(path: "relative/../item"), "item")
        XCTAssertEqual(RemoteFileItem.parent(of: "~/docs/readme.txt"), "~/docs")
    }

    func testPermissionFormattingAndOctalParsing() {
        let permissions = RemoteFilePermissions(rawValue: 0o755)
        XCTAssertEqual(permissions.octal, "0755")
        XCTAssertEqual(permissions.symbolic, "rwxr-xr-x")
        XCTAssertEqual(RemoteFilePermissions.parse("0644"), 0o644)
        XCTAssertEqual(RemoteFilePermissions.parse("755"), 0o755)
        XCTAssertNil(RemoteFilePermissions.parse("0999"))
        XCTAssertNil(RemoteFilePermissions.parse("rwx"))
    }

    func testSymbolicPermissionParsing() {
        XCTAssertEqual(RemoteFilePermissions.parse("rw-r--r--"), 0o644)
        XCTAssertEqual(RemoteFilePermissions.parse("-rwxr-xr-x"), 0o755)
        XCTAssertEqual(RemoteFilePermissions.parse("---------"), 0)
        XCTAssertNil(RemoteFilePermissions.parse("rwxrwxrw?"))
    }

    func testFileItemCarriesPermissions() {
        let item = RemoteFileItem(name: "a", path: "/a", isDirectory: false, size: 1, modificationDate: nil)
        XCTAssertNil(item.permissions)
        let updated = item.with(permissions: 0o640)
        XCTAssertEqual(updated.permissions, 0o640)
        XCTAssertTrue(updated.permissionsDescription.contains("0640"))
        XCTAssertTrue(updated.permissionsDescription.contains("rw-r-----"))
    }

    func testBuiltInTextSizeLimitIsOneMegabyte() {
        XCTAssertEqual(SFTPService.maximumTextSize, 1_048_576)
    }

    func testDirectoriesSortBeforeFilesWithNameOrdering() {
        let items = [
            RemoteFileItem(name: "z.txt", path: "/z.txt", isDirectory: false, size: 1, modificationDate: nil),
            RemoteFileItem(name: "Beta", path: "/Beta", isDirectory: true, size: 0, modificationDate: nil),
            RemoteFileItem(name: "a.txt", path: "/a.txt", isDirectory: false, size: 2, modificationDate: nil),
            RemoteFileItem(name: "Alpha", path: "/Alpha", isDirectory: true, size: 0, modificationDate: nil)
        ]
        XCTAssertEqual(RemoteFileItem.sortedForDisplay(items).map(\.name), ["Alpha", "Beta", "a.txt", "z.txt"])
    }
}
