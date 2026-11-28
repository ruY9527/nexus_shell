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
