import XCTest
@testable import nexus_shell

/// 跳板机链路解析、环路检测与旧数据兼容性测试。
final class SSHJumpHostTests: XCTestCase {

    private func node(_ name: String, jump: UUID? = nil) -> JumpHostResolver.JumpHostNode {
        JumpHostResolver.JumpHostNode(id: UUID(), name: name, jumpHostId: jump)
    }

    func testDirectConnectionHasEmptyChain() throws {
        let a = node("A")
        let chain = try JumpHostResolver.chain(for: a.id, nodes: [a])
        XCTAssertTrue(chain.isEmpty)
    }

    func testChainIsOrderedOutermostFirst() throws {
        // C ← B ← A，即 A 经 B、B 经 C 连出，最外层是 C
        let c = node("C")
        let b = node("B", jump: c.id)
        let a = node("A", jump: b.id)

        let chain = try JumpHostResolver.chain(for: a.id, nodes: [a, b, c])
        XCTAssertEqual(chain, [c.id, b.id])
    }

    func testSelfReferenceIsRejected() {
        let a = node("A")
        XCTAssertThrowsError(
            try JumpHostResolver.validateAssignment(serverID: a.id, candidateJumpID: a.id, nodes: [a])
        ) { error in
            XCTAssertEqual(error as? JumpHostResolver.ValidationError, .selfReference)
        }
    }

    func testCycleIsDetected() {
        // A → B → A
        let bID = UUID()
        let a = JumpHostResolver.JumpHostNode(id: UUID(), name: "A", jumpHostId: bID)
        let b = JumpHostResolver.JumpHostNode(id: bID, name: "B", jumpHostId: a.id)

        XCTAssertThrowsError(try JumpHostResolver.chain(for: a.id, nodes: [a, b])) { error in
            guard case .cycle(let names)? = error as? JumpHostResolver.ValidationError else {
                return XCTFail("expected cycle, got \(error)")
            }
            XCTAssertTrue(names.contains("A"))
            XCTAssertTrue(names.contains("B"))
        }
    }

    func testAssigningCycleIsRejected() {
        // 给 A 指定 B 作为跳板机，而 B 已把 A 当跳板机 → 成环，保存前必须拦截
        let bID = UUID()
        let a = JumpHostResolver.JumpHostNode(id: UUID(), name: "A", jumpHostId: nil)
        let b = JumpHostResolver.JumpHostNode(id: bID, name: "B", jumpHostId: a.id)

        XCTAssertThrowsError(
            try JumpHostResolver.validateAssignment(serverID: a.id, candidateJumpID: bID, nodes: [a, b])
        ) { error in
            guard case .cycle? = error as? JumpHostResolver.ValidationError else {
                return XCTFail("expected cycle, got \(error)")
            }
        }
    }

    func testMissingJumpHostIsRejected() {
        let ghost = UUID()
        let a = JumpHostResolver.JumpHostNode(id: UUID(), name: "A", jumpHostId: ghost)

        XCTAssertThrowsError(try JumpHostResolver.chain(for: a.id, nodes: [a])) { error in
            guard case .missingJumpHost? = error as? JumpHostResolver.ValidationError else {
                return XCTFail("expected missingJumpHost, got \(error)")
            }
        }
        XCTAssertThrowsError(
            try JumpHostResolver.validateAssignment(serverID: UUID(), candidateJumpID: ghost, nodes: [a])
        )
    }

    func testChainDeeperThanLimitIsRejected() throws {
        // A→B→C→D→E 共 4 跳，超过 maximumHops(3)
        let e = node("E")
        let d = node("D", jump: e.id)
        let c = node("C", jump: d.id)
        let b = node("B", jump: c.id)
        let a = node("A", jump: b.id)
        let nodes = [a, b, c, d, e]

        XCTAssertThrowsError(try JumpHostResolver.chain(for: a.id, nodes: nodes)) { error in
            XCTAssertEqual(error as? JumpHostResolver.ValidationError, .tooDeep)
        }
        // 合法的 3 跳链路不应报错
        XCTAssertEqual(try JumpHostResolver.chain(for: b.id, nodes: nodes), [e.id, d.id, c.id])
    }

    func testDependentsGuardDeletion() {
        let b = node("B")
        let c = node("C", jump: b.id)
        let a = node("A", jump: b.id)
        let plain = node("Plain")
        let nodes = [a, b, c, plain]

        XCTAssertTrue(JumpHostResolver.isReferenced(serverID: b.id, nodes: nodes))
        XCTAssertEqual(Set(JumpHostResolver.dependents(of: b.id, nodes: nodes).map(\.id)), [a.id, c.id])
        XCTAssertFalse(JumpHostResolver.isReferenced(serverID: plain.id, nodes: nodes))
        XCTAssertTrue(JumpHostResolver.dependents(of: plain.id, nodes: nodes).isEmpty)
    }

    func testServerMapsToJumpNode() {
        let jumpID = UUID()
        let server = Server(name: "Target", host: "t.local", username: "u", jumpHostId: jumpID)
        XCTAssertEqual(server.jumpNode.id, server.id)
        XCTAssertEqual(server.jumpNode.name, "Target")
        XCTAssertEqual(server.jumpNode.jumpHostId, jumpID)
    }

    // MARK: - 旧数据兼容

    func testServerDecodesLegacyJSONWithoutJumpHost() throws {
        let json = """
        {"id":"11111111-1111-1111-1111-111111111111","name":"Legacy","host":"h.local","port":22,
         "username":"root","authMethod":"password","tags":["a"],
         "createdAt":"2026-01-01T00:00:00Z","notes":"","color":"#007AFF"}
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let server = try decoder.decode(Server.self, from: Data(json.utf8))
        XCTAssertNil(server.jumpHostId)
        XCTAssertEqual(server.name, "Legacy")
    }

    func testServerJumpHostRoundTripsThroughJSON() throws {
        let jumpID = UUID()
        let server = Server(name: "Target", host: "t.local", port: 2222, username: "u",
                            authMethod: .privateKey, jumpHostId: jumpID, tags: ["b"])
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(server)

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(Server.self, from: data)
        XCTAssertEqual(decoded.jumpHostId, jumpID)
        XCTAssertEqual(decoded.id, server.id)
        XCTAssertEqual(decoded.authMethod, .privateKey)
    }
}
