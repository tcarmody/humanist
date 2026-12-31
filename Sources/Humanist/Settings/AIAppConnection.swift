import AppKit
import SwiftUI

/// Connects the library to Claude and other AI apps. They start the
/// `humanist-cli` inside this app, which only reads.
enum AIAppConnection {

    struct Failure: LocalizedError {
        let errorDescription: String?
    }

    static var tool: URL? {
        guard let url = Bundle.main.url(forAuxiliaryExecutable: "humanist-cli"),
              FileManager.default.isExecutableFile(atPath: url.path) else { return nil }
        return url
    }

    /// For apps that take a command, such as Claude Code.
    static func command(for tool: URL) -> String {
        "claude mcp add --scope user humanist -- \(quoted(tool.path)) mcp"
    }

    /// Writes an extension that Claude's desktop app installs when it is
    /// opened. It holds no copy of the tool, only where this app keeps it,
    /// so updating Humanist updates both.
    static func writeExtension(for tool: URL, to folder: URL) throws -> URL {
        let contents = folder.appendingPathComponent("contents", isDirectory: true)
        let server = contents.appendingPathComponent("server", isDirectory: true)
        try FileManager.default.createDirectory(at: server, withIntermediateDirectories: true)
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
        try manifest(version: version ?? "0.1.0")
            .write(to: contents.appendingPathComponent("manifest.json"))
        try Data(script(for: tool).utf8).write(to: server.appendingPathComponent("start.sh"))

        let file = folder.appendingPathComponent("Humanist.mcpb")
        try? FileManager.default.removeItem(at: file)
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        zip.arguments = ["-c", "-k", "--norsrc", "--noextattr", contents.path, file.path]
        try zip.run()
        zip.waitUntilExit()
        guard zip.terminationStatus == 0 else {
            throw Failure(errorDescription: "The extension for Claude couldn\u{2019}t be written.")
        }
        return file
    }

    static func manifest(version: String) throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "manifest_version": "0.3",
            "name": "humanist",
            "display_name": "Humanist",
            "version": version,
            "description": "Search and quote the books in your Humanist library.",
            "author": ["name": "Humanist"],
            "server": [
                "type": "binary",
                "entry_point": "server/start.sh",
                "mcp_config": [
                    "command": "/bin/sh",
                    "args": ["${__dirname}/server/start.sh"],
                ] as [String: Any],
            ] as [String: Any],
            "tools_generated": true,
            "compatibility": ["platforms": ["darwin"]],
        ] as [String: Any], options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }

    static func script(for tool: URL) -> String {
        """
        #!/bin/sh
        tool=\(quoted(tool.path))
        if [ ! -x "$tool" ]; then
            echo "Humanist isn't at $tool any more. Add it to Claude again from Humanist's settings." >&2
            exit 1
        fi
        exec "$tool" mcp

        """
    }

    private static func quoted(_ path: String) -> String {
        "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Hands the extension to Claude, which shows what it is and asks before
    /// installing it.
    @MainActor
    static func addToClaude() async throws {
        guard let tool else {
            throw Failure(errorDescription: "This copy of Humanist was built without humanist-cli.")
        }
        guard let claude = NSWorkspace.shared.urlForApplication(
            withBundleIdentifier: "com.anthropic.claudefordesktop"
        ) else {
            throw Failure(errorDescription: "Claude\u{2019}s desktop app isn\u{2019}t installed on this Mac.")
        }
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("claude-extension-\(UUID().uuidString)", isDirectory: true)
        let file = try writeExtension(for: tool, to: folder)
        _ = try await NSWorkspace.shared.open(
            [file], withApplicationAt: claude, configuration: .init()
        )
    }
}

struct AIAppConnectionSection: View {
    @State private var problem: String?
    @State private var copied = false

    var body: some View {
        Section("Claude and other AI apps") {
            Text("""
                Let Claude look things up in your library and quote it, with links that open \
                the book. It can only read. The passages it finds are sent to the AI app you \
                connect.
                """)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Add to Claude\u{2026}") {
                    Task {
                        do {
                            try await AIAppConnection.addToClaude()
                            problem = nil
                        } catch {
                            problem = error.localizedDescription
                        }
                    }
                }
                Button(copied ? "Copied" : "Copy Command for Claude Code") {
                    guard let tool = AIAppConnection.tool else { return }
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(
                        AIAppConnection.command(for: tool), forType: .string
                    )
                    copied = true
                }
            }
            .disabled(AIAppConnection.tool == nil)
            if AIAppConnection.tool == nil {
                Text("This copy of Humanist was built without humanist-cli, which this needs.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let problem {
                Text(problem).font(.caption).foregroundStyle(.red)
            }
        }
    }
}
