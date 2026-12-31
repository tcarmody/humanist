import XCTest
@testable import Humanist

final class AIAppConnectionTests: XCTestCase {
    func test_theExtensionPointsAtThisCopyOfTheTool() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("mcpb-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        // Stands in for the tool: says how it was called.
        let tool = folder.appendingPathComponent("Tim's Apps/humanist-cli")
        try FileManager.default.createDirectory(
            at: tool.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try Data("#!/bin/sh\necho \"called $1\"\n".utf8).write(to: tool)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: tool.path
        )

        let file = try AIAppConnection.writeExtension(for: tool, to: folder)
        let unpacked = folder.appendingPathComponent("unpacked")
        _ = try run("/usr/bin/ditto", ["-x", "-k", file.path, unpacked.path])
        let manifest = try XCTUnwrap(JSONSerialization.jsonObject(
            with: Data(contentsOf: unpacked.appendingPathComponent("manifest.json"))
        ) as? [String: Any])
        let server = try XCTUnwrap(manifest["server"] as? [String: Any])
        let start = unpacked.appendingPathComponent(
            try XCTUnwrap(server["entry_point"] as? String)
        )
        XCTAssertEqual(try run("/bin/sh", [start.path]), "called mcp\n")
    }

    private func run(_ program: String, _ arguments: [String]) throws -> String {
        let process = Process(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: program)
        process.arguments = arguments
        process.standardOutput = output
        try process.run()
        let data = try output.fileHandleForReading.readToEnd() ?? Data()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }
}
